import 'dart:convert';

import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_icalendar/calendar_icalendar.dart';

/// Writes user intent into a preserved resource, never into a reconstructed
/// subset. Zoned creation requires an explicit VTIMEZONE authority; callers may
/// not flatten a zoned recurrence to UTC or fabricate a fixed offset.
final class IcalendarWriter {
  const IcalendarWriter({this.timezoneDefinition = writeIanaTimeZone});
  final String Function(String tzid)? timezoneDefinition;

  String write(
    CalendarItem item, {
    required DateTime modifiedAt,
    String? baseBody,
  }) {
    if (item.readOnly) throw StateError('Calendar is read-only');
    final isEvent = item.kind == ItemKind.event || item.kind == ItemKind.block;
    final componentName = isEvent ? 'VEVENT' : 'VTODO';
    CalendarItem? previous;
    final zones = <String>{
      for (final value in [item.start, item.end, item.due]) ?value?.tzid,
    };
    late IcalendarDocument document;
    late String selectedUid;
    if (baseBody == null) {
      if (item.rrule != null && item.start == null) {
        throw ArgumentError('Recurrence needs a start');
      }
      final definitions = <String>[];
      for (final zone in zones) {
        final definition = timezoneDefinition?.call(zone);
        if (definition == null) {
          throw const UnsupportedCalendarData('zoned-export-needs-vtimezone');
        }
        // Validate component identity before including an authority's definition.
        final parsed = IcalendarDocument.parse(
          'BEGIN:VCALENDAR\r\n$definition'
          'END:VCALENDAR\r\n',
        ).calendar;
        if (parsed.properties.isNotEmpty ||
            parsed.children.length != 1 ||
            parsed.children.single.name != 'VTIMEZONE' ||
            unescapeText(parsed.children.single.one('TZID')?.value ?? '') !=
                zone) {
          throw const FormatException('Invalid timezone authority');
        }
        definitions.add(
          definition.endsWith('\n') ? definition : '$definition\r\n',
        );
      }
      selectedUid = escapeText(item.uid);
      document = IcalendarDocument.parse(
        'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Calendar//Calendar 1//EN\r\n'
        '${definitions.join()}BEGIN:$componentName\r\nUID:$selectedUid\r\nEND:$componentName\r\nEND:VCALENDAR\r\n',
      );
    } else {
      document = IcalendarDocument.parse(baseBody);
      final projection = const IcalendarReader().read(
        baseBody,
        id: item.id,
        calendarId: item.calendarId,
      );
      previous = projection.master;
      if (previous.uid != item.uid || previous.kind != item.kind) {
        throw ArgumentError('Wire identity cannot change');
      }
      final blocking = projection.issues;
      if (blocking.isNotEmpty) {
        throw const UnsupportedCalendarData('protected-resource');
      }
      final master = document.calendar.children.singleWhere(
        (c) =>
            (c.name == 'VEVENT' || c.name == 'VTODO') &&
            c.one('RECURRENCE-ID') == null,
      );
      if (master.name != componentName) {
        throw ArgumentError('Component kind cannot change');
      }
      selectedUid = master.one('UID')!.value;
      final oldZones = {
        for (final value in [previous.start, previous.end, previous.due])
          ?value?.tzid,
      };
      if (!zones.every(oldZones.contains)) {
        throw const UnsupportedCalendarData('timezone-change-needs-authority');
      }
      if ((projection.overrides.isNotEmpty ||
              projection.cancellations.isNotEmpty ||
              projection.rdates.isNotEmpty ||
              projection.exdates.isNotEmpty) &&
          item.rrule != previous.rrule) {
        throw const UnsupportedCalendarData(
          'recurrence-edit-needs-series-command',
        );
      }
      if (item.start != null &&
          (item.end ?? item.due) != null &&
          !projection.clock
              .instant(
                (item.end ?? item.due)!,
                displayZone: item.start!.tzid ?? 'UTC',
              )
              .isAfter(
                projection.clock.instant(
                  item.start!,
                  displayZone: item.start!.tzid ?? 'UTC',
                ),
              )) {
        throw ArgumentError('Non-positive resolved duration');
      }
    }
    var changed = previous == null;
    void value(
      String name,
      String? next, {
      Map<String, String?> parameters = const {},
    }) {
      document.updateProperty(
        uid: selectedUid,
        property: name,
        value: next,
        parameterChanges: parameters,
      );
      changed = true;
    }

    void text(String name, String next, String? old, {bool optional = false}) {
      if (previous == null || next != old) {
        value(name, optional && next.isEmpty ? null : escapeText(next));
      }
    }

    void time(String name, CalendarTime? next, CalendarTime? old) {
      if (previous == null || next != old) {
        final encoded = next == null ? null : encodeCalendarTime(next);
        value(
          name,
          encoded?.value,
          parameters: {
            'VALUE': encoded?.parameters['VALUE'],
            'TZID': encoded?.parameters['TZID'],
          },
        );
      }
    }

    text('SUMMARY', item.title, previous?.title);
    text(
      'DESCRIPTION',
      item.description,
      previous?.description,
      optional: true,
    );
    text('LOCATION', item.location, previous?.location, optional: true);
    time('DTSTART', item.start, previous?.start);
    if (previous == null ||
        item.end != previous.end ||
        item.due != previous.due) {
      value('DURATION', null);
    }
    time(
      isEvent ? 'DTEND' : 'DUE',
      isEvent ? item.end : item.due,
      isEvent ? previous?.end : previous?.due,
    );
    if (previous == null || item.rrule != previous.rrule) {
      value(
        'RRULE',
        item.rrule?.replaceFirst(RegExp(r'^RRULE:', caseSensitive: false), ''),
      );
    }
    if (!isEvent) {
      if (previous == null || item.priority != previous.priority) {
        value('PRIORITY', item.priority.toString());
      }
      if (previous == null || item.completedAt != previous.completedAt) {
        value(
          'STATUS',
          item.completedAt == null ? 'NEEDS-ACTION' : 'COMPLETED',
        );
        time(
          'COMPLETED',
          item.completedAt == null ? null : CalendarTime.utc(item.completedAt!),
          previous?.completedAt == null
              ? null
              : CalendarTime.utc(previous!.completedAt!),
        );
        value('PERCENT-COMPLETE', item.completedAt == null ? '0' : '100');
      }
    }
    final hasMetadata =
        item.estimatedMinutes != null ||
        item.completionRepeat != null ||
        item.kind == ItemKind.block ||
        item.kind == ItemKind.completion;
    if (hasMetadata && previous == null) value('X-CALENDAR-META-VERSION', '1');
    if (previous == null ||
        item.estimatedMinutes != previous.estimatedMinutes) {
      if (item.estimatedMinutes != null) value('X-CALENDAR-META-VERSION', '1');
      value(
        'X-CALENDAR-ESTIMATED-DURATION',
        item.estimatedMinutes == null ? null : 'PT${item.estimatedMinutes}M',
      );
    }
    if (jsonEncode(item.completionRepeat?.toJson()) !=
        jsonEncode(previous?.completionRepeat?.toJson())) {
      final repeat = item.completionRepeat;
      if (repeat != null) value('X-CALENDAR-META-VERSION', '1');
      value(
        'X-CALENDAR-REPEAT-MODE',
        repeat == null ? null : 'AFTER-COMPLETION',
      );
      value('X-CALENDAR-REPEAT-INTERVAL', repeat?.interval.toString());
      value(
        'X-CALENDAR-REPEAT-BASIS',
        repeat == null
            ? null
            : repeat.basis == RepeatBasis.calendarDays
            ? 'CALENDAR-DAYS'
            : 'ELAPSED-HOURS',
      );
      value(
        'X-CALENDAR-REPEAT-TZID',
        repeat == null ? null : escapeText(repeat.tzid),
      );
      value(
        'X-CALENDAR-CYCLE-ID',
        repeat == null ? null : escapeText(repeat.cycle),
      );
      value(
        'X-CALENDAR-LAST-COMPLETION-UID',
        repeat != null && RegExp(r'^[a-f0-9]{64}$').hasMatch(repeat.cycle)
            ? 'completion-${repeat.cycle}@calendar.invalid'
            : null,
      );
    }
    if (item.kind == ItemKind.block || item.kind == ItemKind.completion) {
      if (item.parentUid == null || item.occurrenceKey == null) {
        throw ArgumentError('Linked records need parent and occurrence');
      }
      if (previous == null) {
        value(
          'X-CALENDAR-RECORD-KIND',
          item.kind == ItemKind.block ? 'BLOCK' : 'COMPLETION',
        );
        value(
          'RELATED-TO',
          escapeText(item.parentUid!),
          parameters: {'RELTYPE': 'PARENT'},
        );
        if (item.parentCalendarId != null) {
          value(
            'X-CALENDAR-PARENT-CALENDAR-ID',
            escapeText(item.parentCalendarId!),
          );
        }
        if (item.kind == ItemKind.block && item.uid.startsWith('block2-')) {
          value('X-CALENDAR-BLOCK-IDENTITY-VERSION', '2');
        }
        value(
          item.kind == ItemKind.block
              ? 'X-CALENDAR-BLOCK-OCCURRENCE'
              : 'X-CALENDAR-CYCLE-ID',
          escapeText(item.occurrenceKey!),
        );
      } else if (item.parentUid != previous.parentUid ||
          item.parentCalendarId != previous.parentCalendarId ||
          item.occurrenceKey != previous.occurrenceKey) {
        throw ArgumentError(
          'A linked record cannot change its parent or cycle',
        );
      }
    }
    if (changed) {
      final stamp = encodeCalendarTime(CalendarTime.utc(modifiedAt)).value;
      value('DTSTAMP', stamp);
      value('LAST-MODIFIED', stamp);
    }
    final encoded = document.serialize();
    // Check the finished representation too: a timezone authority must supply
    // usable observances, not merely a matching identifier.
    const IcalendarReader().read(
      encoded,
      id: item.id,
      calendarId: item.calendarId,
    );
    return encoded;
  }
}

ContentProperty encodeCalendarTime(CalendarTime value) {
  final fields = value.value;
  if (fields.year < 1 || fields.year > 9999) {
    throw ArgumentError('iCalendar year range');
  }
  String n(int value, [int width = 2]) => value.toString().padLeft(width, '0');
  final date = '${n(fields.year, 4)}${n(fields.month)}${n(fields.day)}';
  if (value.kind == TemporalKind.date) {
    return ContentProperty('', {'VALUE': 'DATE'}, date);
  }
  final clock = '${n(fields.hour)}${n(fields.minute)}${n(fields.second)}';
  final zone = value.tzid
      ?.replaceAll('^', '^^')
      .replaceAll('\n', '^n')
      .replaceAll('"', "^'");
  final parameters = <String, String>{
    if (zone != null) 'TZID': RegExp('[,;:]').hasMatch(zone) ? '"$zone"' : zone,
  };
  return ContentProperty(
    '',
    parameters,
    '${date}T$clock${value.kind == TemporalKind.utc ? 'Z' : ''}',
  );
}
