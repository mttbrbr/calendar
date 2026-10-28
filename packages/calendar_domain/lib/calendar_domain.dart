library;

import 'dart:convert';
import 'dart:math';

enum TemporalKind { date, floating, utc, zoned }

/// Civil fields are carried in a UTC DateTime as a tuple, never as an instant.
/// Only [TemporalKind.utc] means that the tuple itself represents an instant.
final class CalendarTime {
  CalendarTime._(this.value, this.kind, this.tzid);

  factory CalendarTime.date(int year, int month, int day) {
    final value = DateTime.utc(year, month, day);
    if (value.year != year || value.month != month || value.day != day) {
      throw ArgumentError('Invalid civil date');
    }
    return CalendarTime._(value, TemporalKind.date, null);
  }

  factory CalendarTime.civil(DateTime fields, {String? tzid}) {
    if (tzid != null && tzid.trim().isEmpty) {
      throw ArgumentError.value(tzid, 'tzid');
    }
    return CalendarTime._(
      DateTime.utc(
        fields.year,
        fields.month,
        fields.day,
        fields.hour,
        fields.minute,
        fields.second,
      ),
      tzid == null ? TemporalKind.floating : TemporalKind.zoned,
      tzid,
    );
  }

  factory CalendarTime.utc(DateTime instant) =>
      CalendarTime._(instant.toUtc(), TemporalKind.utc, null);

  final DateTime value;
  final TemporalKind kind;
  final String? tzid;

  CalendarTime withFields(DateTime fields) => switch (kind) {
    TemporalKind.date => CalendarTime.date(
      fields.year,
      fields.month,
      fields.day,
    ),
    TemporalKind.utc => CalendarTime.utc(fields),
    _ => CalendarTime.civil(fields, tzid: tzid),
  };

  Map<String, Object?> toJson() => {
    'value': value.toIso8601String(),
    'kind': kind.name,
    'tzid': tzid,
  };

  factory CalendarTime.fromJson(Map<String, dynamic> json) {
    final value = DateTime.parse(json['value'] as String);
    return switch (TemporalKind.values.byName(json['kind'] as String)) {
      TemporalKind.date => CalendarTime.date(
        value.year,
        value.month,
        value.day,
      ),
      TemporalKind.utc => CalendarTime.utc(value),
      TemporalKind.floating => CalendarTime.civil(value),
      TemporalKind.zoned => CalendarTime.civil(
        value,
        tzid: json['tzid'] as String,
      ),
    };
  }

  @override
  bool operator ==(Object other) =>
      other is CalendarTime &&
      value == other.value &&
      kind == other.kind &&
      tzid == other.tzid;
  @override
  int get hashCode => Object.hash(value, kind, tzid);
}

enum ItemKind { event, task, block, completion }

enum RepeatBasis { calendarDays, elapsedHours }

enum SaveState { local, pending, syncing, synced, failed, conflict }

final class CompletionRepeat {
  CompletionRepeat({
    required this.interval,
    required this.basis,
    required this.tzid,
    required this.cycle,
  }) {
    if (interval < 1 || tzid.isEmpty || cycle.isEmpty) {
      throw ArgumentError('Repeat needs a positive interval, zone and cycle');
    }
  }
  final int interval;
  final RepeatBasis basis;
  final String tzid;
  final String cycle;
  Map<String, Object?> toJson() => {
    'interval': interval,
    'basis': basis.name,
    'tzid': tzid,
    'cycle': cycle,
  };
  factory CompletionRepeat.fromJson(Map<String, dynamic> j) => CompletionRepeat(
    interval: j['interval'] as int,
    basis: RepeatBasis.values.byName(j['basis'] as String),
    tzid: j['tzid'] as String,
    cycle: j['cycle'] as String,
  );
}

const _unchanged = Object();

/// Immutable user intent. A task's availability and deadline do not book time.
final class CalendarItem {
  CalendarItem({
    required this.id,
    required this.uid,
    required this.calendarId,
    required this.kind,
    required this.title,
    this.description = '',
    this.location = '',
    this.start,
    this.end,
    this.due,
    this.estimatedMinutes,
    this.priority = 0,
    this.completedAt,
    this.rrule,
    this.completionRepeat,
    this.parentUid,
    this.parentCalendarId,
    this.occurrenceKey,
    this.revision = 0,
    this.readOnly = false,
  }) {
    if (id.isEmpty ||
        uid.isEmpty ||
        calendarId.isEmpty ||
        title.trim().isEmpty) {
      throw ArgumentError('Item identity and title are required');
    }
    if (priority < 0 || priority > 9 || (estimatedMinutes ?? 1) < 1) {
      throw ArgumentError('Invalid priority or effort estimate');
    }
    if ((kind == ItemKind.event || kind == ItemKind.block) &&
        (start == null || end == null)) {
      throw ArgumentError('Events and blocks need a time range');
    }
    if (start != null && end != null) _validateRange(start!, end!);
    if (start != null && due != null) _validateRange(start!, due!);
    if (rrule != null && (start == null || completionRepeat != null)) {
      throw ArgumentError(
        'RRULE requires DTSTART and excludes completion-relative repeat',
      );
    }
    if (completionRepeat != null && (kind != ItemKind.task || due == null)) {
      throw ArgumentError('Completion-relative repeat needs a task deadline');
    }
    if (kind == ItemKind.block &&
        (parentUid == null || occurrenceKey == null)) {
      throw ArgumentError('Blocks need a task and cycle/occurrence identity');
    }
    if (kind == ItemKind.completion &&
        (parentUid == null ||
            occurrenceKey == null ||
            completedAt == null ||
            rrule != null)) {
      throw ArgumentError('History needs one completed task occurrence');
    }
    if (parentCalendarId != null &&
        (parentUid == null || parentCalendarId!.isEmpty)) {
      throw ArgumentError('A parent scope needs its UID');
    }
  }

  static void _validateRange(CalendarTime a, CalendarTime b) {
    if (a.kind != b.kind || a.tzid != b.tzid || !b.value.isAfter(a.value)) {
      throw ArgumentError(
        'Time range must have compatible values and a positive duration',
      );
    }
  }

  final String id, uid, calendarId, title, description, location;
  final ItemKind kind;
  final CalendarTime? start, end, due;
  final int? estimatedMinutes;
  final int priority, revision;
  final DateTime? completedAt;
  final String? rrule, parentUid, parentCalendarId, occurrenceKey;
  final CompletionRepeat? completionRepeat;
  final bool readOnly;
  bool get isTask => kind == ItemKind.task;
  bool get isAllDay => start?.kind == TemporalKind.date;
  bool get isCompleted => completedAt != null;

  CalendarItem copyWith({
    String? calendarId,
    String? title,
    String? description,
    String? location,
    Object? start = _unchanged,
    Object? end = _unchanged,
    Object? due = _unchanged,
    Object? completedAt = _unchanged,
    Object? completionRepeat = _unchanged,
    Object? rrule = _unchanged,
    int? estimatedMinutes,
    int? priority,
    int? revision,
  }) => CalendarItem(
    id: id,
    uid: uid,
    calendarId: calendarId ?? this.calendarId,
    kind: kind,
    title: title ?? this.title,
    description: description ?? this.description,
    location: location ?? this.location,
    start: identical(start, _unchanged) ? this.start : start as CalendarTime?,
    end: identical(end, _unchanged) ? this.end : end as CalendarTime?,
    due: identical(due, _unchanged) ? this.due : due as CalendarTime?,
    completedAt: identical(completedAt, _unchanged)
        ? this.completedAt
        : completedAt as DateTime?,
    completionRepeat: identical(completionRepeat, _unchanged)
        ? this.completionRepeat
        : completionRepeat as CompletionRepeat?,
    rrule: identical(rrule, _unchanged) ? this.rrule : rrule as String?,
    estimatedMinutes: estimatedMinutes ?? this.estimatedMinutes,
    priority: priority ?? this.priority,
    revision: revision ?? this.revision,
    parentUid: parentUid,
    parentCalendarId: parentCalendarId,
    occurrenceKey: occurrenceKey,
    readOnly: readOnly,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'uid': uid,
    'calendarId': calendarId,
    'kind': kind.name,
    'title': title,
    'description': description,
    'location': location,
    'start': start?.toJson(),
    'end': end?.toJson(),
    'due': due?.toJson(),
    'estimatedMinutes': estimatedMinutes,
    'priority': priority,
    'completedAt': completedAt?.toUtc().toIso8601String(),
    'rrule': rrule,
    'completionRepeat': completionRepeat?.toJson(),
    'parentUid': parentUid,
    'parentCalendarId': parentCalendarId,
    'occurrenceKey': occurrenceKey,
    'revision': revision,
    'readOnly': readOnly,
  };
  String encode() => jsonEncode(toJson());
  factory CalendarItem.decode(String value) =>
      CalendarItem.fromJson(jsonDecode(value) as Map<String, dynamic>);
  factory CalendarItem.fromJson(Map<String, dynamic> j) => CalendarItem(
    id: j['id'] as String,
    uid: j['uid'] as String,
    calendarId: j['calendarId'] as String,
    kind: ItemKind.values.byName(j['kind'] as String),
    title: j['title'] as String,
    description: j['description'] as String? ?? '',
    location: j['location'] as String? ?? '',
    start: j['start'] == null
        ? null
        : CalendarTime.fromJson(j['start'] as Map<String, dynamic>),
    end: j['end'] == null
        ? null
        : CalendarTime.fromJson(j['end'] as Map<String, dynamic>),
    due: j['due'] == null
        ? null
        : CalendarTime.fromJson(j['due'] as Map<String, dynamic>),
    estimatedMinutes: j['estimatedMinutes'] as int?,
    priority: j['priority'] as int? ?? 0,
    completedAt: j['completedAt'] == null
        ? null
        : DateTime.parse(j['completedAt'] as String),
    rrule: j['rrule'] as String?,
    parentUid: j['parentUid'] as String?,
    parentCalendarId: j['parentCalendarId'] as String?,
    occurrenceKey: j['occurrenceKey'] as String?,
    revision: j['revision'] as int? ?? 0,
    readOnly: j['readOnly'] as bool? ?? false,
    completionRepeat: j['completionRepeat'] == null
        ? null
        : CompletionRepeat.fromJson(
            j['completionRepeat'] as Map<String, dynamic>,
          ),
  );
}

/// RELATED-TO alone cannot disambiguate copied UIDs in different calendars.
/// Legacy unscoped links are usable only while exactly one matching task exists.
CalendarItem? resolveLinkedTask(
  CalendarItem record,
  Iterable<CalendarItem> items,
) {
  if (record.parentUid == null) return null;
  CalendarItem? result;
  for (final item in items) {
    if (!item.isTask ||
        item.uid != record.parentUid ||
        (record.parentCalendarId != null &&
            record.parentCalendarId != item.calendarId)) {
      continue;
    }
    if (result != null) return null;
    result = item;
  }
  return result;
}

bool refersToTask(
  CalendarItem record,
  CalendarItem task,
  Iterable<CalendarItem> items,
) =>
    record.parentUid == task.uid &&
    (record.parentCalendarId == null ||
        record.parentCalendarId == task.calendarId) &&
    resolveLinkedTask(record, items)?.id == task.id;

final class TaskReferenceIndex {
  TaskReferenceIndex(Iterable<CalendarItem> items) {
    for (final item in items.where((i) => i.isTask)) {
      _scoped.update(
        (item.calendarId, item.uid),
        (_) => null,
        ifAbsent: () => item,
      );
      _unique.update(item.uid, (_) => null, ifAbsent: () => item);
    }
  }
  final _scoped = <(String, String), CalendarItem?>{};
  final _unique = <String, CalendarItem?>{};
  CalendarItem? resolve(CalendarItem record) {
    final uid = record.parentUid;
    if (uid == null) return null;
    return record.parentCalendarId == null
        ? _unique[uid]
        : _scoped[(record.parentCalendarId!, uid)];
  }
}

abstract interface class Clock {
  DateTime now();
}

final class SystemClock implements Clock {
  const SystemClock();
  @override
  DateTime now() => DateTime.now().toUtc();
}

/// Random UUIDv4, independent of the wall clock.
String newId() {
  final random = Random.secure();
  final bytes = List.generate(16, (_) => random.nextInt(256));
  bytes[6] = (bytes[6] & 15) | 64;
  bytes[8] = (bytes[8] & 63) | 128;
  final h = bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-${h.substring(16, 20)}-${h.substring(20)}';
}

abstract interface class CalendarRepository {
  Stream<List<CalendarItem>> watchItems();
  Future<List<CalendarItem>> readItems();
  Future<void> save(CalendarItem item, {int? expectedRevision});
  Future<void> delete(String id, {required int expectedRevision});
}

final class RevisionConflict implements Exception {
  const RevisionConflict(this.itemId);
  final String itemId;
  @override
  String toString() => 'RevisionConflict($itemId)';
}
