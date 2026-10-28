part of '../calendar_time.dart';

enum SimpleRecurrenceFrequency { daily, weekly, weekdays, monthly, yearly }

/// A small authoring vocabulary, not a replacement parser for arbitrary RRULE.
/// Unrecognized rules must retain their exact original representation.
final class SimpleEventRecurrence {
  SimpleEventRecurrence({
    required this.frequency,
    this.interval = 1,
    this.count,
  }) {
    if (interval < 1 ||
        interval > 999 ||
        (count != null && (count! < 1 || count! > 1000))) {
      throw ArgumentError('Invalid recurrence interval or count');
    }
  }
  final SimpleRecurrenceFrequency frequency;
  final int interval;
  final int? count;
  String toRRule() => [
    'FREQ=${frequency == SimpleRecurrenceFrequency.weekdays ? 'WEEKLY' : frequency.name.toUpperCase()}',
    if (interval != 1) 'INTERVAL=$interval',
    if (frequency == SimpleRecurrenceFrequency.weekdays) 'BYDAY=MO,TU,WE,TH,FR',
    if (count != null) 'COUNT=$count',
  ].join(';');

  static SimpleEventRecurrence? tryParse(String source) {
    final fields = <String, String>{};
    for (final part
        in source
            .replaceFirst(RegExp(r'^RRULE:', caseSensitive: false), '')
            .toUpperCase()
            .split(';')) {
      final pieces = part.split('=');
      if (pieces.length != 2 ||
          fields.containsKey(pieces[0]) ||
          !const {'FREQ', 'INTERVAL', 'BYDAY', 'COUNT'}.contains(pieces[0])) {
        return null;
      }
      fields[pieces[0]] = pieces[1];
    }
    final frequency = switch (fields['FREQ']) {
      'DAILY' => SimpleRecurrenceFrequency.daily,
      'WEEKLY' when fields['BYDAY'] == 'MO,TU,WE,TH,FR' =>
        SimpleRecurrenceFrequency.weekdays,
      'WEEKLY' => SimpleRecurrenceFrequency.weekly,
      'MONTHLY' => SimpleRecurrenceFrequency.monthly,
      'YEARLY' => SimpleRecurrenceFrequency.yearly,
      _ => null,
    };
    if (frequency == null ||
        (fields.containsKey('BYDAY') &&
            frequency != SimpleRecurrenceFrequency.weekdays)) {
      return null;
    }
    final interval = int.tryParse(fields['INTERVAL'] ?? '1'),
        count = fields.containsKey('COUNT')
            ? int.tryParse(fields['COUNT']!)
            : null;
    if (interval == null || (fields.containsKey('COUNT') && count == null)) {
      return null;
    }
    try {
      return SimpleEventRecurrence(
        frequency: frequency,
        interval: interval,
        count: count,
      );
    } on ArgumentError {
      return null;
    }
  }
}
