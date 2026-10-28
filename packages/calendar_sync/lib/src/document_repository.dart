import 'dart:convert';
import 'dart:isolate';

import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_icalendar/calendar_icalendar.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:crypto/crypto.dart';

import '../calendar_sync.dart' show resourceNameForUid;

String _itemId(String calendar, String uid) =>
    'dav-item-${sha256.convert(utf8.encode(jsonEncode([calendar, uid])))}';

/// A disposable projection of the authoritative wire archive. No second copy of
/// domain state can commit independently of its document or outbox. A restart
/// rebuilds views from committed desired bodies, including offline edits.
final class DavDocumentRepository implements RemoteCalendarRepository {
  DavDocumentRepository(this.store, this.accounts, {this.onChanged});
  final DavResourceStore store;
  final DavAccountStore accounts;
  final void Function()? onChanged;
  final _cache = <String, _Decoded>{};
  Map<String, _Decoded> _byItem = {};
  Map<String, CalendarSeries> series = const {};
  Map<String, String> issues = const {};
  List<StoredCollection> collections = const [];
  List<CalendarItem> _items = const [];
  Future<void> _reading = Future.value();

  @override
  bool ownsId(String id) => id.startsWith('dav-item-');
  @override
  Future<bool> ownsCalendar(String id) async {
    for (final account in await accounts.accounts()) {
      if ((await store.collections(account.id)).any((c) => c.id == id)) {
        return true;
      }
    }
    return false;
  }

  /// Serialize refreshes without retaining a failed future. Parsing only changed
  /// resources in a worker keeps large VTIMEZONE documents off the UI isolate.
  @override
  Future<List<CalendarItem>> readItems() async {
    final next = _reading.then((_) => _refresh());
    _reading = next.then<void>((_) {}, onError: (Object _, StackTrace _) {});
    await next;
    return _items;
  }

  Future<void> _refresh() async {
    final parents = <StoredCollection>[];
    final resources = <StoredResource>[];
    for (final account in await accounts.accounts()) {
      final found = await store.collections(account.id);
      parents.addAll(found);
      for (final collection in found) {
        resources.addAll(await store.resources(collection.id));
      }
    }
    collections = List.unmodifiable(parents);
    final byCollection = {for (final c in parents) c.id: c};
    final changed = <(StoredResource, StoredCollection)>[];
    final live = <String>{};
    for (final resource in resources.where((r) => r.body != null)) {
      live.add(resource.id);
      final parent = byCollection[resource.collectionId]!;
      final old = _cache[resource.id];
      if (old == null ||
          old.resource.revision != resource.revision ||
          old.resource.body != resource.body ||
          old.writable != parent.permits(deleting: false, creating: false)) {
        changed.add((resource, parent));
      }
    }
    if (changed.isNotEmpty) {
      final decoded = await _decodeInBackground(changed);
      for (final value in decoded) {
        _cache[value.resource.id] = value;
      }
    }
    final removed = _cache.keys.where((id) => !live.contains(id)).toList();
    for (final id in removed) {
      _cache.remove(id);
    }
    if (changed.isEmpty && removed.isEmpty) return;
    final groups = <String, List<_Decoded>>{};
    final problems = <String, String>{};
    for (final value in _cache.values) {
      if (value.projection == null) {
        problems[value.resource.id] = value.issue!;
      } else {
        groups.putIfAbsent(value.projection!.master.id, () => []).add(value);
      }
    }
    final views = <String, CalendarSeries>{};
    final items = <CalendarItem>[];
    final bindings = <String, _Decoded>{};
    for (final group in groups.entries) {
      if (group.value.length != 1) {
        // Never choose arbitrarily between two hrefs claiming the same UID.
        for (final value in group.value) {
          problems[value.resource.id] = 'duplicate-uid';
        }
        continue;
      }
      final value = group.value.single, p = value.projection!;
      bindings[group.key] = value;
      if (p.canExpand) {
        items.add(p.master);
        views[group.key] = CalendarSeries(
          master: p.master,
          clock: p.clock,
          rdates: p.rdates,
          exdates: p.exdates,
          overrides: p.overrides,
          cancellations: p.cancellations,
        );
      } else {
        problems[value.resource.id] = 'unsupported-recurrence';
      }
    }
    _items = List.unmodifiable(items);
    _byItem = bindings;
    series = Map.unmodifiable(views);
    issues = Map.unmodifiable(problems);
  }

  @override
  Future<void> save(CalendarItem item, {int? expectedRevision}) async {
    await readItems();
    final previous = _byItem[item.id];
    if (ownsId(item.id) && previous == null) throw RevisionConflict(item.id);
    if (previous != null &&
        (previous.projection!.master.calendarId != item.calendarId ||
            previous.projection!.master.uid != item.uid ||
            previous.projection!.master.readOnly)) {
      throw StateError('Protected resource or cross-calendar move');
    }
    if (item.readOnly ||
        item.kind != ItemKind.event && item.kind != ItemKind.task ||
        item.completionRepeat != null ||
        (item.isTask && item.rrule != null)) {
      throw StateError('This remote operation needs its dedicated protocol');
    }
    final parent = collections
        .where((c) => c.id == item.calendarId)
        .firstOrNull;
    final component = item.isTask ? 'VTODO' : 'VEVENT';
    if (parent == null ||
        !(parent.unrestrictedComponents ||
            parent.components.contains(component))) {
      throw StateError('Collection does not support this component');
    }
    if (previous == null &&
        _items.any(
          (e) => e.calendarId == item.calendarId && e.uid == item.uid,
        )) {
      throw RevisionConflict(item.id);
    }
    if (previous?.projection?.master.revision != expectedRevision) {
      throw RevisionConflict(item.id);
    }
    final original = previous?.projection;
    if (original != null &&
        (original.master.rrule != null ||
            original.rdates.isNotEmpty ||
            original.exdates.isNotEmpty ||
            original.overrides.isNotEmpty) &&
        (item.start != original.master.start ||
            item.end != original.master.end ||
            item.due != original.master.due)) {
      throw StateError('Temporal series edits require an occurrence command');
    }
    final base = previous?.resource.body;
    final body = await _writeInBackground(item, base);
    final href =
        previous?.resource.href ??
        Uri.parse(parent.href).resolve(resourceNameForUid(item.uid)).toString();
    await store.stage(
      id: previous?.resource.id ?? newId(),
      collectionId: item.calendarId,
      href: href,
      body: body,
      expectedRevision: previous?.resource.revision,
    );
    await readItems();
    onChanged?.call();
  }

  @override
  Future<void> delete(String id, {required int expectedRevision}) async {
    await readItems();
    final value = _byItem[id];
    if (value == null ||
        value.projection!.master.revision != expectedRevision) {
      throw RevisionConflict(id);
    }
    if (value.projection!.master.readOnly) {
      throw StateError('Protected resource');
    }
    await store.stage(
      id: value.resource.id,
      collectionId: value.resource.collectionId,
      href: value.resource.href,
      body: null,
      expectedRevision: value.resource.revision,
    );
    await readItems();
    onChanged?.call();
  }
}

final class _Decoded {
  const _Decoded(this.resource, this.writable, this.projection, this.issue);
  final StoredResource resource;
  final bool writable;
  final IcalendarProjection? projection;
  final String? issue;
}

List<_Decoded> _decode(List<(StoredResource, StoredCollection)> entries) => [
  for (final (resource, parent) in entries) _decodeOne(resource, parent),
];
_Decoded _decodeOne(StoredResource resource, StoredCollection parent) {
  final writable = parent.permits(deleting: false, creating: false);
  try {
    final initial = const IcalendarReader().read(
      resource.body!,
      id: resource.id,
      calendarId: parent.id,
    );
    final id = _itemId(parent.id, initial.master.uid);
    final p = const IcalendarReader().read(
      resource.body!,
      id: id,
      calendarId: parent.id,
    );
    final advanced =
        p.master.completionRepeat != null ||
        p.master.kind == ItemKind.block ||
        p.master.kind == ItemKind.completion ||
        (p.master.isTask && p.master.rrule != null);
    // Include resource identity so an href replacement cannot reuse an old UI
    // revision even when both resources happen to have SQL revision one.
    final token = int.parse(
      sha256
          .convert(utf8.encode('${resource.id}:${resource.revision}'))
          .toString()
          .substring(0, 13),
      radix: 16,
    );
    final master = CalendarItem.fromJson(
      p.master.toJson()
        ..['revision'] = token
        ..['readOnly'] = !writable || advanced || p.issues.isNotEmpty,
    );
    return _Decoded(
      resource,
      writable,
      IcalendarProjection(
        master: master,
        clock: p.clock,
        rdates: p.rdates,
        exdates: p.exdates,
        overrides: {
          for (final e in p.overrides.entries)
            e.key: CalendarItem.fromJson(e.value.toJson()..['readOnly'] = true),
        },
        cancellations: p.cancellations,
        issues: p.issues,
      ),
      null,
    );
  } catch (_) {
    return _Decoded(resource, writable, null, 'unsupported-document');
  }
}

Future<List<_Decoded>> _decodeInBackground(
  List<(StoredResource, StoredCollection)> entries,
) => Isolate.run(() => _decode(entries));
Future<String> _writeInBackground(CalendarItem item, String? base) =>
    Isolate.run(
      () => const IcalendarWriter().write(
        item,
        modifiedAt: DateTime.now().toUtc(),
        baseBody: base,
      ),
    );
