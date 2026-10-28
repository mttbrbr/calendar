library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:calendar_domain/calendar_domain.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';

export 'src/resource_store.dart';
export 'src/account_store.dart';

part 'src/sync_schema.dart';
part 'src/account_schema.dart';

final class CalendarDatabase extends GeneratedDatabase {
  CalendarDatabase(super.executor);
  factory CalendarDatabase.file(File file) =>
      CalendarDatabase(NativeDatabase.createInBackground(file));
  factory CalendarDatabase.memory() =>
      CalendarDatabase(NativeDatabase.memory());

  @override
  int get schemaVersion => 5;
  @override
  Iterable<TableInfo<Table, Object?>> get allTables => const [];
  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (_) async {
      for (final statement in _schema) {
        await customStatement(statement);
      }
    },
    onUpgrade: (_, from, to) async {
      if (from < 1 || from > 4 || to != 5) {
        throw StateError('Unsupported database migration');
      }
      await transaction(() async {
        if (from < 2) await customStatement(_preferencesSchema);
        if (from < 3) {
          for (final statement in _syncSchema) {
            await customStatement(statement);
          }
        }
        if (from < 4) {
          await customStatement('ALTER TABLE items ADD COLUMN parent_uid TEXT');
          await customStatement(
            'ALTER TABLE items ADD COLUMN parent_calendar_id TEXT',
          );
          await customStatement(
            'ALTER TABLE items ADD COLUMN occurrence_key TEXT',
          );
          await customStatement(
            "UPDATE items SET parent_uid=json_extract(payload,'\$.parentUid'),parent_calendar_id=json_extract(payload,'\$.parentCalendarId'),occurrence_key=json_extract(payload,'\$.occurrenceKey')",
          );
          await customStatement(_parentIndex);
        }
        await customStatement(_accountsTable);
        for (final column
            in from < 3 ? const <String>[] : _collectionMetadataColumns) {
          await customStatement(
            'ALTER TABLE dav_collections ADD COLUMN $column',
          );
        }
      });
    },
    beforeOpen: (_) async {
      await customStatement('PRAGMA foreign_keys = ON');
      await customStatement('PRAGMA journal_mode = WAL');
      await customStatement('PRAGMA busy_timeout = 5000');
    },
  );

  static const _schema = [
    '''CREATE TABLE items (
      id TEXT PRIMARY KEY, uid TEXT NOT NULL, calendar_id TEXT NOT NULL,
      kind TEXT NOT NULL, title TEXT NOT NULL, description TEXT NOT NULL,
      location TEXT NOT NULL, payload TEXT NOT NULL,
      revision INTEGER NOT NULL CHECK(revision > 0), deleted INTEGER NOT NULL DEFAULT 0,
      parent_uid TEXT,parent_calendar_id TEXT,occurrence_key TEXT,
      UNIQUE(calendar_id, uid))''',
    'CREATE INDEX items_calendar_kind ON items(calendar_id, kind, deleted)',
    _parentIndex,
    '''CREATE VIRTUAL TABLE item_search USING fts5(
      id UNINDEXED, title, description, location, tokenize='unicode61 remove_diacritics 2')''',
    '''CREATE TABLE remote_bindings (
      item_id TEXT PRIMARY KEY REFERENCES items(id), href TEXT NOT NULL,
      etag TEXT, base_body TEXT, account_id TEXT NOT NULL)''',
    '''CREATE TABLE outbox (
      id TEXT PRIMARY KEY, item_id TEXT NOT NULL REFERENCES items(id),
      operation TEXT NOT NULL, revision INTEGER NOT NULL,
      body TEXT, base_etag TEXT, base_body TEXT, href TEXT NOT NULL,
      state TEXT NOT NULL DEFAULT 'pending', attempts INTEGER NOT NULL DEFAULT 0,
      UNIQUE(item_id, revision))''',
    '''CREATE TABLE conflicts (
      item_id TEXT PRIMARY KEY REFERENCES items(id), local_body TEXT,
      remote_body TEXT, remote_etag TEXT, reason TEXT NOT NULL)''',
    'CREATE TABLE sync_state (key TEXT PRIMARY KEY, value TEXT NOT NULL)',
    _preferencesSchema,
    ..._syncSchema,
    _accountsTable,
  ];
  static const _preferencesSchema =
      'CREATE TABLE preferences (key TEXT PRIMARY KEY, value TEXT NOT NULL)';
  static const _parentIndex =
      'CREATE INDEX items_parent ON items(parent_uid,parent_calendar_id,kind,deleted)';
}

/// All SQL is parameterized. The schema is explicit and versioned; no generator
/// is needed for this first schema. Transactions still run through Drift.
/// Remote documents remain authoritative in the durable wire store. This port
/// derives disposable views and stages an entire document + job atomically.
abstract interface class RemoteCalendarRepository {
  Future<List<CalendarItem>> readItems();
  Future<void> save(CalendarItem item, {int? expectedRevision});
  Future<void> delete(String id, {required int expectedRevision});
  bool ownsId(String id);
  Future<bool> ownsCalendar(String id);
}

final class LocalCalendarRepository implements CalendarRepository {
  static const _maxBackupBytes = 64 * 1024 * 1024;
  static const _maxBackupItems = 100000;
  LocalCalendarRepository(this.database, {this.remote});
  final RemoteCalendarRepository? remote;
  void refresh() {
    if (!_closed) _changes.add(null);
  }

  final CalendarDatabase database;
  final _changes = StreamController<void>.broadcast();
  bool _closed = false;

  final _decodedItems = <String, ({String payload, CalendarItem item})>{};
  @override
  Future<List<CalendarItem>> readItems() async {
    final rows = await database
        .customSelect(
          'SELECT id,payload FROM items WHERE deleted=0 ORDER BY title COLLATE NOCASE,id',
        )
        .get();
    final live = <String>{};
    final result = <CalendarItem>[];
    for (final row in rows) {
      final id = row.read<String>('id'), payload = row.read<String>('payload');
      live.add(id);
      var cached = _decodedItems[id];
      if (cached == null || cached.payload != payload) {
        cached = (payload: payload, item: CalendarItem.decode(payload));
        _decodedItems[id] = cached;
      }
      result.add(cached.item);
    }
    _decodedItems.removeWhere((id, _) => !live.contains(id));
    result.addAll(await remote?.readItems() ?? const []);
    return result;
  }

  Future<CalendarItem?> find(String id) async {
    if (remote?.ownsId(id) ?? false) {
      return (await remote!.readItems())
          .where((item) => item.id == id)
          .firstOrNull;
    }
    final row = await database
        .customSelect(
          'SELECT payload FROM items WHERE id = ? AND deleted = 0',
          variables: [Variable(id)],
        )
        .getSingleOrNull();
    return row == null
        ? null
        : CalendarItem.decode(row.read<String>('payload'));
  }

  @override
  Stream<List<CalendarItem>> watchItems() => Stream.multi((sink) {
    var cancelled = false;
    var chain = Future<void>.value();
    void refresh() {
      chain = chain.then((_) async {
        try {
          final items = await readItems();
          if (!cancelled) sink.add(items);
        } catch (e, s) {
          if (!cancelled) sink.addError(e, s);
        }
      });
    }

    final subscription = _changes.stream.listen((_) => refresh());
    refresh();
    sink.onCancel = () {
      cancelled = true;
      return subscription.cancel();
    };
  });

  @override
  Future<void> save(CalendarItem item, {int? expectedRevision}) async {
    if (remote != null &&
        (remote!.ownsId(item.id) ||
            await remote!.ownsCalendar(item.calendarId))) {
      if (!remote!.ownsId(item.id) && await find(item.id) != null) {
        throw StateError(
          'Moving a local item to DAV requires an explicit transfer',
        );
      }
      await remote!.save(item, expectedRevision: expectedRevision);
      refresh();
      return;
    }
    if (item.readOnly) throw StateError('Calendar is read-only');
    if (item.kind == ItemKind.completion) {
      throw StateError('History uses the completion protocol');
    }
    await database.transaction(() => _save(item, expectedRevision));
    _changes.add(null);
  }

  Future<void> _save(
    CalendarItem item,
    int? expectedRevision, {
    bool allowLinkScopeChange = false,
    bool reviveDeletedBlock = false,
  }) async {
    final row = await database
        .customSelect(
          'SELECT revision, deleted, payload FROM items WHERE id = ?',
          variables: [Variable(item.id)],
        )
        .getSingleOrNull();
    final current = row?.read<int>('revision');
    final deleted = (row?.read<int>('deleted') ?? 0) != 0;
    if (current != expectedRevision || (deleted && !reviveDeletedBlock)) {
      throw RevisionConflict(item.id);
    }
    var movedLinks = <CalendarItem>[];
    if (row != null) {
      final original = CalendarItem.decode(row.read<String>('payload'));
      if (original.readOnly) throw StateError('Calendar is read-only');
      if (original.uid != item.uid || original.kind != item.kind) {
        throw ArgumentError(
          'An existing item cannot change its semantic identity',
        );
      }
      if (reviveDeletedBlock && (!deleted || original.kind != ItemKind.block)) {
        throw RevisionConflict(item.id);
      }
      if ((original.kind == ItemKind.block ||
              original.kind == ItemKind.completion) &&
          (original.parentUid != item.parentUid ||
              original.occurrenceKey != item.occurrenceKey)) {
        throw ArgumentError('Linked identity cannot change');
      }
      if (original.parentCalendarId != item.parentCalendarId &&
          !allowLinkScopeChange) {
        final upgrade =
            original.parentCalendarId == null &&
            resolveLinkedTask(original, await readItems())?.calendarId ==
                item.parentCalendarId;
        if (!upgrade) {
          throw ArgumentError('A link scope needs a dedicated operation');
        }
      }
      if (original.calendarId != item.calendarId) {
        final bound = await database
            .customSelect(
              'SELECT item_id FROM remote_bindings WHERE item_id = ?',
              variables: [Variable(item.id)],
            )
            .getSingleOrNull();
        if (bound != null) {
          throw StateError('Remote moves require a dedicated operation');
        }
        if (original.isTask) movedLinks = await _linksForMove(original);
      }
    }
    final stored = item.copyWith(revision: (current ?? 0) + 1);
    await database.customStatement(
      '''INSERT INTO items
      (id, uid, calendar_id, kind, title, description, location, payload, revision,parent_uid,parent_calendar_id,occurrence_key)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
      ON CONFLICT(id) DO UPDATE SET calendar_id=excluded.calendar_id,
      title=excluded.title, description=excluded.description, location=excluded.location,
      payload=excluded.payload, revision=excluded.revision,parent_uid=excluded.parent_uid,
      parent_calendar_id=excluded.parent_calendar_id,occurrence_key=excluded.occurrence_key,deleted=0''',
      [
        stored.id,
        stored.uid,
        stored.calendarId,
        stored.kind.name,
        stored.title,
        stored.description,
        stored.location,
        stored.encode(),
        stored.revision,
        stored.parentUid,
        stored.parentCalendarId,
        stored.occurrenceKey,
      ],
    );
    await database.customStatement('DELETE FROM item_search WHERE id = ?', [
      stored.id,
    ]);
    await database.customStatement(
      'INSERT INTO item_search(id,title,description,location) VALUES(?,?,?,?)',
      [stored.id, stored.title, stored.description, stored.location],
    );
    await _enqueue(stored, 'put');
    for (final linked in movedLinks) {
      final next = linked.toJson()..['parentCalendarId'] = stored.calendarId;
      if (linked.kind == ItemKind.completion) {
        next['calendarId'] = stored.calendarId;
      }
      await _save(
        CalendarItem.fromJson(next),
        linked.revision,
        allowLinkScopeChange: true,
      );
    }
  }

  Future<List<CalendarItem>> _linksForMove(CalendarItem task) async {
    final rows = await database
        .customSelect(
          'SELECT payload FROM items WHERE deleted=0 AND parent_uid=? AND (parent_calendar_id=? OR parent_calendar_id IS NULL)',
          variables: [Variable(task.uid), Variable(task.calendarId)],
        )
        .get();
    final result = <CalendarItem>[];
    List<CalendarItem>? parents;
    for (final row in rows) {
      final linked = CalendarItem.decode(row.read('payload'));
      if (linked.readOnly) throw StateError('A linked record is read-only');
      if (linked.parentCalendarId == null) {
        parents ??=
            (await database
                    .customSelect(
                      "SELECT payload FROM items WHERE deleted=0 AND kind='task' AND uid=? LIMIT 2",
                      variables: [Variable(task.uid)],
                    )
                    .get())
                .map((r) => CalendarItem.decode(r.read('payload')))
                .toList();
        if (resolveLinkedTask(linked, parents)?.id != task.id) {
          throw StateError('Resolve ambiguous links before moving this task');
        }
      }
      final remote = await database
          .customSelect(
            'SELECT item_id FROM remote_bindings WHERE item_id=?',
            variables: [Variable(linked.id)],
          )
          .getSingleOrNull();
      if (remote != null) {
        throw StateError('Moving remote links requires a dedicated protocol');
      }
      result.add(linked);
    }
    return result;
  }

  /// One active block per task cycle, with optimistic checks on both identities.
  /// Deleting a block keeps its tombstone; explicit replanning can revive that
  /// same identity without deleting history or creating another booking.
  Future<CalendarItem> scheduleBlock({
    required String taskId,
    required int expectedTaskRevision,
    required CalendarItem intent,
    required int? expectedBlockRevision,
  }) async {
    if ((remote?.ownsId(taskId) ?? false) ||
        (remote?.ownsId(intent.id) ?? false) ||
        (await remote?.ownsCalendar(intent.calendarId) ?? false)) {
      throw StateError(
        'Remote time blocking requires its relationship protocol',
      );
    }
    var changed = false;
    final result = await database.transaction(() async {
      final task = await find(taskId);
      if (task == null ||
          !task.isTask ||
          task.readOnly ||
          task.isCompleted ||
          task.rrule != null ||
          task.revision != expectedTaskRevision ||
          intent.kind != ItemKind.block ||
          intent.readOnly ||
          intent.parentUid != task.uid ||
          intent.parentCalendarId != task.calendarId ||
          intent.occurrenceKey != (task.completionRepeat?.cycle ?? 'single')) {
        throw RevisionConflict(taskId);
      }
      final rows = await database
          .customSelect(
            "SELECT payload FROM items WHERE deleted=0 AND kind='block' AND parent_uid=? AND occurrence_key=? AND (parent_calendar_id=? OR parent_calendar_id IS NULL)",
            variables: [
              Variable(task.uid),
              Variable(intent.occurrenceKey!),
              Variable(task.calendarId),
            ],
          )
          .get();
      if (rows.length > 1) {
        throw StateError('Resolve multiple planned blocks first');
      }
      CalendarItem wanted = intent;
      if (rows.isNotEmpty) {
        final original = CalendarItem.decode(rows.single.read('payload'));
        if (original.readOnly) throw StateError('Block is read-only');
        if (original.parentCalendarId == null) {
          final parents =
              (await database
                      .customSelect(
                        "SELECT payload FROM items WHERE deleted=0 AND kind='task' AND uid=? LIMIT 2",
                        variables: [Variable(task.uid)],
                      )
                      .get())
                  .map((r) => CalendarItem.decode(r.read('payload')))
                  .toList();
          if (resolveLinkedTask(original, parents)?.id != task.id) {
            throw StateError('Resolve the ambiguous block link first');
          }
        }
        wanted = CalendarItem.fromJson(
          intent.toJson()
            ..['id'] = original.id
            ..['uid'] = original.uid,
        );
        if (original.copyWith(revision: 0).encode() ==
            wanted.copyWith(revision: 0).encode()) {
          return original;
        }
        if (original.revision != expectedBlockRevision) {
          throw RevisionConflict(original.id);
        }
        await _save(wanted, original.revision);
      } else {
        if (expectedBlockRevision != null) throw RevisionConflict(intent.id);
        final tombstone = await database
            .customSelect(
              'SELECT payload,revision,deleted FROM items WHERE id=?',
              variables: [Variable(intent.id)],
            )
            .getSingleOrNull();
        if (tombstone != null) {
          final original = CalendarItem.decode(tombstone.read('payload'));
          if (tombstone.read<int>('deleted') != 1 ||
              original.kind != ItemKind.block ||
              original.uid != intent.uid ||
              original.parentUid != intent.parentUid ||
              original.parentCalendarId != intent.parentCalendarId ||
              original.occurrenceKey != intent.occurrenceKey) {
            throw RevisionConflict(intent.id);
          }
          await _save(
            intent,
            tombstone.read('revision'),
            reviveDeletedBlock: true,
          );
        } else {
          await _save(intent, null);
        }
      }
      changed = true;
      return (await find(wanted.id))!;
    });
    if (changed) _changes.add(null);
    return result;
  }

  @override
  Future<void> delete(String id, {required int expectedRevision}) async {
    if (remote?.ownsId(id) ?? false) {
      await remote!.delete(id, expectedRevision: expectedRevision);
      refresh();
      return;
    }
    await database.transaction(() async {
      final item = await find(id);
      if (item == null || item.revision != expectedRevision) {
        throw RevisionConflict(id);
      }
      if (item.readOnly) throw StateError('Calendar is read-only');
      if (item.kind == ItemKind.completion) {
        throw StateError('History uses the completion protocol');
      }
      // Linked blocks must be explicitly removed first, never left as hidden data.
      final linkedBlock = item.isTask
          ? await database
                .customSelect(
                  "SELECT id FROM items WHERE deleted=0 AND kind='block' AND parent_uid=? AND (parent_calendar_id IS NULL OR parent_calendar_id=?) LIMIT 1",
                  variables: [Variable(item.uid), Variable(item.calendarId)],
                )
                .getSingleOrNull()
          : null;
      if (linkedBlock != null) {
        throw StateError('Remove the task’s planned block before deleting it');
      }
      await database.customStatement(
        'UPDATE items SET deleted = 1, revision = revision + 1 WHERE id = ?',
        [id],
      );
      await database.customStatement('DELETE FROM item_search WHERE id = ?', [
        id,
      ]);
      await _enqueue(item.copyWith(revision: expectedRevision + 1), 'delete');
    });
    _changes.add(null);
  }

  Future<void> applyCompletion({
    required String taskId,
    required String expectedCycle,
    required CalendarItem history,
    required CalendarItem next,
  }) async {
    if (remote?.ownsId(taskId) ?? false) {
      throw StateError(
        'Remote completion cycles require their convergence protocol',
      );
    }
    await database.transaction(() async {
      final duplicate = await database
          .customSelect(
            'SELECT payload FROM items WHERE calendar_id=? AND uid=? AND deleted=0',
            variables: [Variable(history.calendarId), Variable(history.uid)],
          )
          .getSingleOrNull();
      final existing = duplicate == null
          ? null
          : CalendarItem.decode(duplicate.read('payload'));
      if (existing != null) {
        final expected = history.copyWith(revision: 0).toJson()
          ..['id'] = existing.id;
        if (existing.parentCalendarId == null &&
            history.parentCalendarId == history.calendarId) {
          expected['parentCalendarId'] = null;
        }
        if (existing.copyWith(revision: 0).encode() != jsonEncode(expected)) {
          throw RevisionConflict(history.id);
        }
        return; // The same command retried after a crash is a no-op.
      }
      final current = await find(taskId);
      if (current == null ||
          current.readOnly ||
          current.completionRepeat?.cycle != expectedCycle ||
          current.revision != next.revision ||
          next.id != taskId ||
          history.parentUid != current.uid ||
          history.parentCalendarId != current.calendarId ||
          history.kind != ItemKind.completion ||
          !history.isCompleted ||
          history.calendarId != current.calendarId ||
          history.occurrenceKey != expectedCycle ||
          next.completionRepeat == null ||
          next.completionRepeat?.cycle == expectedCycle) {
        throw RevisionConflict(taskId);
      }
      await _save(history, null);
      await _save(next, current.revision);
    });
    _changes.add(null);
  }

  Future<List<CalendarItem>> search(String text) async {
    final words = text.trim().split(RegExp(r'\s+')).where((s) => s.isNotEmpty);
    if (words.isEmpty) return readItems();
    final expression = words
        .map((w) => '"${w.replaceAll('"', '""')}"*')
        .join(' AND ');
    final rows = await database
        .customSelect(
          '''SELECT items.payload FROM item_search
      JOIN items ON items.id = item_search.id
      WHERE item_search MATCH ? AND items.deleted = 0 ORDER BY rank LIMIT 100''',
          variables: [Variable(expression)],
        )
        .get();
    final remoteMatches = (await remote?.readItems() ?? <CalendarItem>[]).where(
      (item) {
        final haystack = '${item.title} ${item.description} ${item.location}'
            .toLowerCase();
        return words.every((word) => haystack.contains(word.toLowerCase()));
      },
    );
    return [
      ...rows.map((r) => CalendarItem.decode(r.read<String>('payload'))),
      ...remoteMatches.take(100),
    ];
  }

  Future<void> bindRemote(
    String itemId, {
    required String href,
    required String accountId,
    String? etag,
    String? baseBody,
  }) async {
    await database.customStatement(
      '''INSERT INTO remote_bindings(item_id,href,account_id,etag,base_body)
      VALUES(?,?,?,?,?) ON CONFLICT(item_id) DO UPDATE SET href=excluded.href,
      account_id=excluded.account_id, etag=excluded.etag, base_body=excluded.base_body''',
      [itemId, href, accountId, etag, baseBody],
    );
  }

  Future<void> _enqueue(CalendarItem item, String operation) async {
    final binding = await database
        .customSelect(
          'SELECT * FROM remote_bindings WHERE item_id = ?',
          variables: [Variable(item.id)],
        )
        .getSingleOrNull();
    if (binding == null) return; // Fully local items do not pretend to sync.
    await database.customStatement(
      '''INSERT INTO outbox
      (id,item_id,operation,revision,body,base_etag,base_body,href)
      VALUES(?,?,?,?,?,?,?,?)''',
      [
        newId(),
        item.id,
        operation,
        item.revision,
        operation == 'delete' ? null : item.encode(),
        binding.readNullable<String>('etag'),
        binding.readNullable<String>('base_body'),
        binding.read<String>('href'),
      ],
    );
  }

  Future<Map<String, String>> readPreferences() async => {
    for (final row
        in await database
            .customSelect('SELECT key, value FROM preferences ORDER BY key')
            .get())
      row.read<String>('key'): row.read<String>('value'),
  };

  Future<void> writePreference(String key, String value) async {
    _validatePreference(key, value);
    await database.customStatement(
      '''INSERT INTO preferences(key,value) VALUES(?,?)
      ON CONFLICT(key) DO UPDATE SET value=excluded.value''',
      [key, value],
    );
  }

  static void _validatePreference(String key, String value) {
    if (!RegExp(r'^[a-z][a-z0-9_.-]{0,63}$').hasMatch(key) ||
        utf8.encode(value).length > 16384) {
      throw const FormatException('Invalid preference entry');
    }
  }

  /// A self-contained local archive, including history, task links and preferences.
  /// Remote-backed archives need a separate protocol and are rejected explicitly.
  Future<String> exportLocalBackup() async {
    final snapshot = await database.transaction(() async {
      final remote = await database
          .customSelect(
            'SELECT (SELECT COUNT(*) FROM remote_bindings) + (SELECT COUNT(*) FROM dav_resources) AS count',
          )
          .getSingle();
      if (remote.read<int>('count') != 0) {
        throw StateError(
          'Remote-backed archives are not supported by local backup',
        );
      }
      final size = await database.customSelect(
        '''SELECT COUNT(*) AS count,
      COALESCE(SUM(LENGTH(CAST(payload AS BLOB))),0) AS bytes FROM items WHERE deleted=0''',
      ).getSingle();
      final preferenceSize = await database
          .customSelect(
            'SELECT COALESCE(SUM(LENGTH(CAST(key AS BLOB))+LENGTH(CAST(value AS BLOB))),0) AS bytes FROM preferences',
          )
          .getSingle();
      if (size.read<int>('count') > _maxBackupItems ||
          size.read<int>('bytes') + preferenceSize.read<int>('bytes') >
              _maxBackupBytes) {
        throw StateError('Local backup exceeds the archive limit');
      }
      final rows = await database
          .customSelect(
            'SELECT payload FROM items WHERE deleted=0 ORDER BY title COLLATE NOCASE,id',
          )
          .get();
      return (
        items: rows.map((r) => r.read<String>('payload')).toList(),
        preferences: await readPreferences(),
      );
    });
    return _encodeBackupInBackground(snapshot.items, snapshot.preferences);
  }

  static Future<String> _encodeBackupInBackground(
    List<String> items,
    Map<String, String> preferences,
  ) {
    if (items.length <= 100 &&
        preferences.length <= 100 &&
        items.fold<int>(0, (sum, value) => sum + value.length) +
                preferences.values.fold<int>(
                  0,
                  (sum, value) => sum + value.length,
                ) <
            16384) {
      return Future.value(_encodeBackup(items, preferences));
    }
    return Isolate.run(() => _encodeBackup(items, preferences));
  }

  static String _encodeBackup(
    List<String> items,
    Map<String, String> preferences,
  ) {
    final encoded = jsonEncode({
      'format': 'calendar-local-backup',
      'version': 2,
      'items': items.map((e) => CalendarItem.decode(e).toJson()).toList(),
      'preferences': preferences,
    });
    if (utf8.encode(encoded).length > _maxBackupBytes) {
      throw StateError('Local backup exceeds the size limit');
    }
    return encoded;
  }

  /// Restore only into a fresh archive. Validate before touching persisted state,
  /// then restore all records, links and the FTS index in one transaction.
  static ({List<CalendarItem> items, Map<String, String> preferences})
  _decodeBackup(String source) {
    if (utf8.encode(source).length > _maxBackupBytes) {
      throw const FormatException('Local backup exceeds the size limit');
    }
    final decoded = jsonDecode(source);
    if (decoded is! Map<String, dynamic> ||
        decoded['format'] != 'calendar-local-backup' ||
        !(decoded['version'] == 1 || decoded['version'] == 2) ||
        decoded['items'] is! List ||
        decoded['preferences'] is! Map<String, dynamic>) {
      throw const FormatException('Unsupported local backup format');
    }
    final rows = decoded['items'] as List;
    if (rows.length > _maxBackupItems) {
      throw const FormatException('Local backup exceeds the item limit');
    }
    final restored = <CalendarItem>[];
    final ids = <String>{};
    final uids = <(String, String)>{};
    final preferences = <String, String>{};
    try {
      for (final row in rows) {
        final item = CalendarItem.fromJson(row as Map<String, dynamic>);
        if (!ids.add(item.id) || !uids.add((item.calendarId, item.uid))) {
          throw const FormatException('Duplicate identity in local backup');
        }
        restored.add(item);
      }
      for (final entry
          in (decoded['preferences'] as Map<String, dynamic>).entries) {
        final value = entry.value as String;
        _validatePreference(entry.key, value);
        preferences[entry.key] = value;
      }
    } on ArgumentError {
      throw const FormatException('Invalid item in local backup');
    } on TypeError {
      throw const FormatException('Invalid item in local backup');
    }
    return (items: restored, preferences: preferences);
  }

  static LocalBackupSummary inspectLocalBackup(String source) {
    final parsed = _decodeBackup(source);
    int count(ItemKind kind) =>
        parsed.items.where((item) => item.kind == kind).length;
    return LocalBackupSummary(
      events: count(ItemKind.event),
      tasks: count(ItemKind.task),
      blocks: count(ItemKind.block),
      completions: count(ItemKind.completion),
    );
  }

  static Future<({List<CalendarItem> items, Map<String, String> preferences})>
  _decodeBackupInBackground(String source) =>
      Isolate.run(() => _decodeBackup(source));

  Future<bool> canRestoreLocalBackup() async {
    final row = await database
        .customSelect(
          'SELECT (SELECT COUNT(*) FROM items)+(SELECT COUNT(*) FROM dav_resources)+(SELECT COUNT(*) FROM dav_accounts) AS count',
        )
        .getSingle();
    return row.read<int>('count') == 0;
  }

  Future<int> restoreLocalBackup(String source) async {
    final parsed = source.length < 16384
        ? _decodeBackup(source)
        : await _decodeBackupInBackground(source);
    await database.transaction(() async {
      if (!await canRestoreLocalBackup()) {
        throw StateError('Restore requires a fresh local archive');
      }
      for (final item in parsed.items) {
        await _save(item, null);
      }
      for (final entry in parsed.preferences.entries) {
        await writePreference(entry.key, entry.value);
      }
    });
    _changes.add(null);
    return parsed.items.length;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _changes.close();
    await database.close();
  }
}

final class LocalBackupSummary {
  const LocalBackupSummary({
    required this.events,
    required this.tasks,
    required this.blocks,
    required this.completions,
  });
  final int events, tasks, blocks, completions;
  int get total => events + tasks + blocks + completions;
}
