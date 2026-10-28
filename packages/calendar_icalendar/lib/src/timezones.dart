import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_icalendar/calendar_icalendar.dart';
import 'package:calendar_time/calendar_time.dart';

final _ianaWireZones = <String, String>{};

/// Serialize the pinned authority, including exact historical onsets and future
/// policy. No IANA identifier is substituted with one fixed current offset.
String writeIanaTimeZone(String id) {
  final cached = _ianaWireZones.remove(id);
  if (cached != null) {
    _ianaWireZones[id] = cached;
    return cached;
  }
  final zone = CalendarClock.ianaDefinition(id);
  final lines = <String>[
    'BEGIN:VTIMEZONE',
    'TZID:${escapeText(id)}',
    'X-CALENDAR-TZDB-VERSION:${CalendarClock.ianaVersion}',
  ];
  for (final observance in zone.observances) {
    final type = observance.daylight ? 'DAYLIGHT' : 'STANDARD';
    String local(DateTime value) =>
        encodeCalendarTime(CalendarTime.civil(value)).value;
    lines.addAll([
      'BEGIN:$type',
      'DTSTART:${local(observance.start)}',
      'TZOFFSETFROM:${_offset(observance.offsetFrom)}',
      'TZOFFSETTO:${_offset(observance.offsetTo)}',
    ]);
    if (observance.name.isNotEmpty) {
      lines.add('TZNAME:${escapeText(observance.name)}');
    }
    if (observance.rrule != null) lines.add('RRULE:${observance.rrule}');
    for (var offset = 0; offset < observance.rdates.length; offset += 100) {
      final end = (offset + 100).clamp(0, observance.rdates.length);
      lines.add(
        'RDATE:${observance.rdates.sublist(offset, end).map(local).join(',')}',
      );
    }
    lines.add('END:$type');
  }
  lines.add('END:VTIMEZONE');
  final body = '${lines.map(foldLine).join('\r\n')}\r\n';
  _ianaWireZones[id] = body;
  if (_ianaWireZones.length > 8) {
    _ianaWireZones.remove(_ianaWireZones.keys.first);
  }
  return body;
}

String _offset(Duration value) {
  final seconds = value.inSeconds.abs();
  String n(int value) => value.toString().padLeft(2, '0');
  final rest = seconds % 60;
  return '${value.isNegative ? '-' : '+'}${n(seconds ~/ 3600)}${n(seconds ~/ 60 % 60)}${rest == 0 ? '' : n(rest)}';
}

List<EmbeddedTimeZone> readEmbeddedTimeZones(IcalendarComponent calendar) {
  final result = <EmbeddedTimeZone>[];
  final ids = <String>{};
  for (final component in calendar.children.where(
    (c) => c.name == 'VTIMEZONE',
  )) {
    final property = component.one('TZID');
    if (property == null || property.value.isEmpty) {
      throw const FormatException('Timezone needs TZID');
    }
    final id = unescapeText(property.value);
    if (!ids.add(id)) {
      throw const FormatException('Duplicate timezone definition');
    }
    final observances = <ZoneObservance>[];
    for (final child in component.children) {
      if (child.name != 'STANDARD' && child.name != 'DAYLIGHT') {
        throw const UnsupportedCalendarData('timezone-subcomponent');
      }
      if (child.children.isNotEmpty) {
        throw const UnsupportedCalendarData('nested-timezone-observance');
      }
      final start = child.one('DTSTART'),
          from = child.one('TZOFFSETFROM'),
          to = child.one('TZOFFSETTO');
      if (start == null || from == null || to == null) {
        throw const FormatException('Incomplete timezone observance');
      }
      final local = parseCalendarTime(start);
      if (local.kind != TemporalKind.floating) {
        throw const FormatException(
          'Timezone onset must be local without TZID',
        );
      }
      final rdates = <DateTime>[];
      for (final dates in child.all('RDATE')) {
        for (final value in dates.value.split(',')) {
          final parsed = parseCalendarTime(
            ContentProperty(dates.name, dates.parameters, value),
          );
          if (parsed.kind != TemporalKind.floating) {
            throw const FormatException('Timezone RDATE must be local');
          }
          rdates.add(parsed.value);
        }
      }
      if (child.all('EXDATE').isNotEmpty) {
        throw const UnsupportedCalendarData('timezone-exdate');
      }
      // TZNAME is repeatable by language; it is a display label, not identity.
      final name = child.all('TZNAME').firstOrNull?.value;
      observances.add(
        ZoneObservance(
          start: local.value,
          offsetFrom: parseUtcOffset(from.value),
          offsetTo: parseUtcOffset(to.value),
          daylight: child.name == 'DAYLIGHT',
          name: name == null ? id : unescapeText(name),
          rrule: child.one('RRULE')?.value,
          rdates: rdates,
        ),
      );
    }
    if (observances.isEmpty) throw const FormatException('Empty timezone');
    result.add(EmbeddedTimeZone(id: id, observances: observances));
  }
  return List.unmodifiable(result);
}

Duration parseUtcOffset(String value) {
  if (!RegExp(r'^[+-]\d{4}(?:\d{2})?$').hasMatch(value)) {
    throw const FormatException('Invalid UTC offset');
  }
  final hours = int.parse(value.substring(1, 3)),
      minutes = int.parse(value.substring(3, 5));
  final seconds = value.length == 7 ? int.parse(value.substring(5, 7)) : 0;
  if (hours > 23 || minutes > 59 || seconds > 59) {
    throw const FormatException('UTC offset range');
  }
  final total = hours * 3600 + minutes * 60 + seconds;
  if (total == 0 && value.startsWith('-')) {
    throw const FormatException('Negative zero UTC offset');
  }
  return Duration(seconds: value.startsWith('-') ? -total : total);
}
