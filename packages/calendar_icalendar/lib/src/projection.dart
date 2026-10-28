import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_icalendar/calendar_icalendar.dart';
import 'package:calendar_time/calendar_time.dart';

/// A projection never replaces the original wire document. Issues block editing
/// or expansion instead of discarding an exception or changing its meaning.
final class IcalendarProjection {
  IcalendarProjection({
    required this.master,
    required this.clock,
    required Iterable<CalendarTime> rdates,
    required Iterable<CalendarTime> exdates,
    required Map<CalendarTime, CalendarItem> overrides,
    required Iterable<CalendarTime> cancellations,
    required Iterable<String> issues,
  }) : rdates = List.unmodifiable(rdates),
       exdates = Set.unmodifiable(exdates),
       overrides = Map.unmodifiable(overrides),
       cancellations = Set.unmodifiable(cancellations),
       issues = Set.unmodifiable(issues);
  final CalendarItem master;
  final CalendarClock clock;
  final List<CalendarTime> rdates;
  final Set<CalendarTime> exdates, cancellations;
  final Map<CalendarTime, CalendarItem> overrides;
  final Set<String> issues;
  bool get canExpand =>
      issues.every((issue) => issue == 'scheduling-protected');
}

final class UnsupportedCalendarData implements Exception {
  const UnsupportedCalendarData(this.code);
  final String code;
  @override
  String toString() => 'Unsupported iCalendar data ($code)';
}

/// Standards-to-domain adapter. It deliberately refuses representations the
/// current domain cannot model; the resource store still retains their bodies.
final class IcalendarReader {
  const IcalendarReader();
  IcalendarProjection read(
    String source, {
    required String id,
    required String calendarId,
    bool readOnly = false,
  }) {
    final calendar = IcalendarDocument.parse(source).calendar;
    if (calendar.one('VERSION')?.value != '2.0') {
      throw const UnsupportedCalendarData('calendar-version');
    }
    final components = calendar.children
        .where((c) => c.name == 'VEVENT' || c.name == 'VTODO')
        .toList();
    if (components.isEmpty) {
      throw const UnsupportedCalendarData('no-event-or-task');
    }
    final masters = components
        .where((c) => c.one('RECURRENCE-ID') == null)
        .toList();
    if (masters.length != 1) {
      throw const UnsupportedCalendarData('ambiguous-master');
    }
    final component = masters.single;
    final uid = _text(component, 'UID');
    if (uid == null || uid.isEmpty) {
      throw const FormatException('Missing component UID');
    }
    final issues = <String>{};
    for (final child in calendar.children) {
      if (child.name != 'VEVENT' &&
          child.name != 'VTODO' &&
          child.name != 'VTIMEZONE') {
        issues.add('unknown-calendar-component');
      }
      if ((child.name == 'VEVENT' || child.name == 'VTODO') &&
          (_text(child, 'UID') != uid || child.name != component.name)) {
        throw const UnsupportedCalendarData('multiple-resource-identities');
      }
    }
    final clock = CalendarClock(embeddedZones: readEmbeddedTimeZones(calendar));
    if (calendar.one('METHOD') != null) issues.add('scheduling-message');
    if (components.any(
      (c) => c.one('ORGANIZER') != null || c.all('ATTENDEE').isNotEmpty,
    )) {
      issues.add('scheduling-protected');
    }
    final rdates = _dateList(component, 'RDATE');
    final exdates = _dateList(component, 'EXDATE');
    final parsed = _item(component, id, calendarId, issues, clock);
    for (final value in [...rdates, ...exdates]) {
      if (parsed.start == null ||
          value.kind != parsed.start!.kind ||
          value.tzid != parsed.start!.tzid) {
        throw const UnsupportedCalendarData('recurrence-value-type');
      }
    }
    final overrides = <CalendarTime, CalendarItem>{};
    final cancellations = <CalendarTime>{};
    for (final exception in components.where((c) => c != component)) {
      final property = exception.one('RECURRENCE-ID')!;
      final identity = parseCalendarTime(property);
      if (identity.kind != parsed.start?.kind ||
          identity.tzid != parsed.start?.tzid) {
        throw const UnsupportedCalendarData('recurrence-id-type');
      }
      if (property.parameters.containsKey('RANGE')) {
        issues.add('recurrence-range');
      }
      if (overrides.containsKey(identity) || cancellations.contains(identity)) {
        throw const FormatException('Duplicate recurrence identity');
      }
      if (exception.one('STATUS')?.value == 'CANCELLED') {
        cancellations.add(identity);
        continue;
      }
      overrides[identity] = _item(
        exception,
        '$id/exception/${property.value}',
        calendarId,
        issues,
        clock,
      );
    }
    if (parsed.rrule == null && components.length > 1 && rdates.isEmpty) {
      issues.add('detached-without-series');
    }
    CalendarItem protect(CalendarItem item) => CalendarItem.fromJson(
      item.toJson()..['readOnly'] = readOnly || issues.isNotEmpty,
    );
    return IcalendarProjection(
      master: protect(parsed),
      clock: clock,
      rdates: rdates,
      exdates: exdates,
      overrides: overrides.map((key, value) => MapEntry(key, protect(value))),
      cancellations: cancellations,
      issues: issues,
    );
  }

  CalendarItem _item(
    IcalendarComponent component,
    String id,
    String calendarId,
    Set<String> issues,
    CalendarClock clock,
  ) {
    final isEvent = component.name == 'VEVENT';
    final start = _time(component, 'DTSTART');
    var end = _time(component, isEvent ? 'DTEND' : 'DUE');
    final duration = component.one('DURATION');
    if (duration != null) {
      if (start == null || end != null) {
        throw const FormatException(
          'DURATION requires DTSTART and excludes an explicit end',
        );
      }
      final value = parsePositiveDuration(duration.value);
      if (start.kind == TemporalKind.date && duration.value.contains('T')) {
        throw const FormatException('DATE duration must use days or weeks');
      }
      if (start.kind == TemporalKind.zoned) {
        final daysMatch = RegExp(r'^\+?P(?:(\d+)W|(\d+)D)')
            .firstMatch(duration.value);
        final days = daysMatch == null
            ? 0
            : int.parse(daysMatch[1] ?? daysMatch[2]!) *
                  (daysMatch[1] == null ? 1 : 7);
        if (days != 0 && component.one('RRULE') != null) {
          throw const UnsupportedCalendarData(
            'recurring-nominal-zoned-duration',
          );
        }
        final afterDays = clock.instant(
          start.withFields(start.value.add(Duration(days: days))),
          displayZone: start.tzid!,
        );
        end = clock.fromInstant(
          afterDays.add(value - Duration(days: days)),
          start,
          start.tzid!,
        );
      } else {
        end = start.withFields(start.value.add(value));
      }
    }
    if (isEvent && start == null) {
      throw const UnsupportedCalendarData('event-without-start');
    }
    if (isEvent && end == null) {
      if (start!.kind != TemporalKind.date) {
        throw const UnsupportedCalendarData('instantaneous-event');
      }
      end = start.withFields(start.value.add(const Duration(days: 1)));
    }
    final status = component.one('STATUS')?.value;
    if (status == 'CANCELLED') issues.add('cancelled-master');
    final completed = _time(component, 'COMPLETED');
    if (completed != null && completed.kind != TemporalKind.utc) {
      throw const FormatException('COMPLETED must be UTC');
    }
    if (!isEvent && status == 'COMPLETED' && completed == null) {
      throw const UnsupportedCalendarData('completion-without-timestamp');
    }
    if (!isEvent && status == 'IN-PROCESS') issues.add('task-in-process');
    final version = component.one('X-CALENDAR-META-VERSION')?.value;
    if (version != null && version != '1') {
      issues.add('unknown-metadata-version');
    }
    final mode = component.one('X-CALENDAR-REPEAT-MODE')?.value;
    CompletionRepeat? repeat;
    if (mode != null && version == '1') {
      if (mode != 'AFTER-COMPLETION') {
        issues.add('unknown-repeat-mode');
      } else {
        final interval = int.tryParse(
          component.one('X-CALENDAR-REPEAT-INTERVAL')?.value ?? '',
        );
        final basis = component.one('X-CALENDAR-REPEAT-BASIS')?.value;
        final zone = _text(component, 'X-CALENDAR-REPEAT-TZID');
        final cycle = _text(component, 'X-CALENDAR-CYCLE-ID');
        if (interval == null ||
            interval < 1 ||
            zone == null ||
            cycle == null ||
            !(basis == 'CALENDAR-DAYS' || basis == 'ELAPSED-HOURS')) {
          throw const UnsupportedCalendarData('invalid-repeat-metadata');
        }
        repeat = CompletionRepeat(
          interval: interval,
          basis: basis == 'CALENDAR-DAYS'
              ? RepeatBasis.calendarDays
              : RepeatBasis.elapsedHours,
          tzid: zone,
          cycle: cycle,
        );
      }
    } else if (mode != null) {
      issues.add('unversioned-repeat');
    }
    final estimate = component.one('X-CALENDAR-ESTIMATED-DURATION');
    int? estimatedMinutes;
    if (estimate != null && version == '1') {
      final seconds = parsePositiveDuration(estimate.value).inSeconds;
      if (seconds % 60 != 0) {
        throw const UnsupportedCalendarData('sub-minute-estimate');
      }
      estimatedMinutes = seconds ~/ 60;
    }
    final record = component.one('X-CALENDAR-RECORD-KIND')?.value;
    if (record != null && version == null) issues.add('unversioned-record');
    final blockIdentity = component
        .one('X-CALENDAR-BLOCK-IDENTITY-VERSION')
        ?.value;
    if (blockIdentity != null && blockIdentity != '2') {
      issues.add('unknown-block-identity-version');
    }
    final relation = component
        .all('RELATED-TO')
        .where((p) => (p.parameters['RELTYPE'] ?? 'PARENT') == 'PARENT')
        .toList();
    final parent = relation.length == 1
        ? unescapeText(relation.single.value)
        : null;
    final occurrence = _text(
      component,
      isEvent ? 'X-CALENDAR-BLOCK-OCCURRENCE' : 'X-CALENDAR-CYCLE-ID',
    );
    var kind = isEvent ? ItemKind.event : ItemKind.task;
    if (version == '1' && record != null) {
      if (record == 'BLOCK' &&
          isEvent &&
          parent != null &&
          occurrence != null) {
        kind = ItemKind.block;
      } else if (record == 'COMPLETION' &&
          !isEvent &&
          parent != null &&
          occurrence != null &&
          completed != null) {
        kind = ItemKind.completion;
      } else {
        throw const UnsupportedCalendarData('invalid-record-metadata');
      }
    }
    final priority = int.tryParse(component.one('PRIORITY')?.value ?? '0');
    if (priority == null) throw const FormatException('Invalid PRIORITY');
    try {
      for (final time in [start, end]) {
        if (time?.kind == TemporalKind.zoned) {
          clock.instant(time!, displayZone: time.tzid!);
        }
      }
    } on Exception {
      throw const UnsupportedCalendarData('unresolved-timezone');
    }
    try {
      return CalendarItem(
        id: id,
        uid: _text(component, 'UID')!,
        calendarId: calendarId,
        kind: kind,
        title: _text(component, 'SUMMARY')?.trim().isNotEmpty == true
            ? _text(component, 'SUMMARY')!
            : 'Senza titolo',
        description: _text(component, 'DESCRIPTION') ?? '',
        location: _text(component, 'LOCATION') ?? '',
        start: start,
        end: isEvent ? end : null,
        due: isEvent ? null : end,
        priority: priority,
        completedAt: completed?.value,
        estimatedMinutes: estimatedMinutes,
        rrule: component.one('RRULE')?.value,
        completionRepeat: repeat,
        parentUid: parent,
        parentCalendarId: version == '1'
            ? _text(component, 'X-CALENDAR-PARENT-CALENDAR-ID')
            : null,
        occurrenceKey: occurrence,
      );
    } on ArgumentError {
      throw const UnsupportedCalendarData('unrepresentable-domain-values');
    }
  }

  static String? _text(IcalendarComponent c, String name) {
    final property = c.one(name);
    return property == null ? null : unescapeText(property.value);
  }

  static CalendarTime? _time(IcalendarComponent c, String name) {
    final property = c.one(name);
    return property == null ? null : parseCalendarTime(property);
  }

  static List<CalendarTime> _dateList(IcalendarComponent c, String name) => [
    for (final property in c.all(name))
      for (final value in property.value.split(','))
        parseCalendarTime(
          ContentProperty(property.name, property.parameters, value),
        ),
  ];
}

CalendarTime parseCalendarTime(ContentProperty property) {
  final value = property.value;
  final type = (property.parameters['VALUE'] ?? 'DATE-TIME').toUpperCase();
  if (type != 'DATE' && type != 'DATE-TIME') {
    throw const UnsupportedCalendarData('temporal-value-type');
  }
  final dateOnly = type == 'DATE';
  if (!RegExp(dateOnly ? r'^\d{8}$' : r'^\d{8}T\d{6}Z?$').hasMatch(value)) {
    throw const FormatException('Invalid calendar time');
  }
  final year = int.parse(value.substring(0, 4)),
      month = int.parse(value.substring(4, 6)),
      day = int.parse(value.substring(6, 8));
  final hour = dateOnly ? 0 : int.parse(value.substring(9, 11)),
      minute = dateOnly ? 0 : int.parse(value.substring(11, 13)),
      second = dateOnly ? 0 : int.parse(value.substring(13, 15));
  if (second == 60) throw const UnsupportedCalendarData('leap-second');
  final fields = DateTime.utc(year, month, day, hour, minute, second);
  if (year < 1 ||
      fields.year != year ||
      fields.month != month ||
      fields.day != day ||
      fields.hour != hour ||
      fields.minute != minute ||
      fields.second != second) {
    throw const FormatException('Out-of-range calendar time');
  }
  final parameter = property.parameters['TZID'];
  final zone = parameter == null ? null : _parameterText(parameter);
  if ((dateOnly || value.endsWith('Z')) && zone != null) {
    throw const FormatException('TZID is not allowed on DATE or UTC');
  }
  if (dateOnly) return CalendarTime.date(year, month, day);
  if (value.endsWith('Z')) return CalendarTime.utc(fields);
  return CalendarTime.civil(fields, tzid: zone);
}

String _parameterText(String source) {
  final value = source.startsWith('"') && source.endsWith('"')
      ? source.substring(1, source.length - 1)
      : source;
  // RFC 6868 caret escaping in parameter values.
  return value.replaceAllMapped(
    RegExp(r'\^(\^|n|N|\x27)'),
    (m) => switch (m[1]) {
      '^' => '^',
      'n' || 'N' => '\n',
      _ => '"',
    },
  );
}

Duration parsePositiveDuration(String source) {
  final match = RegExp(
    r'^\+?P(?:(\d+)W|(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+)S)?)?)$',
  ).firstMatch(source);
  if (match == null ||
      !RegExp(r'\d').hasMatch(source) ||
      source.endsWith('T')) {
    throw const FormatException('Invalid positive duration');
  }
  int number(int n) =>
      int.tryParse(match[n] ?? '0') ??
      (throw const FormatException('Duration overflow'));
  final seconds =
      (number(1) * 7 + number(2)) * 86400 +
      number(3) * 3600 +
      number(4) * 60 +
      number(5);
  if (seconds < 1 || seconds > 315576000000) {
    throw const UnsupportedCalendarData('duration-range');
  }
  return Duration(seconds: seconds);
}
