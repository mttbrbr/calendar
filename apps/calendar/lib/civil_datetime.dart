import 'package:flutter/material.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_time/calendar_time.dart';

/// Calendar UI fields are civil tuples, not instants in the phone's zone.
/// UTC storage prevents Dart normalizing a device-zone gap before the selected
/// app/resource timezone can resolve it. Never call toLocal() on these tuples.
DateTime civilFields(DateTime value) => DateTime.utc(
  value.year,
  value.month,
  value.day,
  value.hour,
  value.minute,
  value.second,
  value.millisecond,
  value.microsecond,
);
DateTime civilDay(DateTime value) =>
    DateTime.utc(value.year, value.month, value.day);

/// Material's default Gregorian delegate constructs phone-local DateTimes.
/// In zones with midnight jumps that can even skip a selected calendar date.
final class CivilCalendarDelegate extends GregorianCalendarDelegate {
  const CivilCalendarDelegate({required this.today});
  final DateTime today;
  @override
  DateTime now() => civilFields(today);
  @override
  DateTime dateOnly(DateTime date) => civilDay(date);
  @override
  DateTime getMonth(int year, int month) => DateTime.utc(year, month);
  @override
  DateTime getDay(int year, int month, int day) =>
      DateTime.utc(year, month, day);
  @override
  DateTime addMonthsToMonthDate(DateTime monthDate, int monthsToAdd) =>
      DateTime.utc(monthDate.year, monthDate.month + monthsToAdd);
  @override
  DateTime addDaysToDate(DateTime date, int days) =>
      DateTime.utc(date.year, date.month, date.day + days);
  @override
  int firstDayOffset(
    int year,
    int month,
    MaterialLocalizations localizations,
  ) =>
      (DateTime.utc(year, month).weekday -
          1 -
          (localizations.firstDayOfWeekIndex - 1) % 7) %
      7;

  @override
  DateTime? parseCompactDate(
    String? inputString,
    MaterialLocalizations localizations,
  ) {
    if (inputString == null) return null;
    // The app's Italian/English Gregorian locales use ASCII decimal fields.
    // Infer their order from formatting, then validate in UTC instead of using
    // the framework's phone-local parser. Require the four-digit year shown in
    // the input hint; do not silently roll invalid dates into another month.
    final input = RegExp(
      r'^\s*(\d{1,4})\s*[./-]\s*(\d{1,4})\s*[./-]\s*(\d{1,4})\s*$',
    ).firstMatch(inputString);
    if (input == null) return null;
    final order = RegExp(r'\d+')
        .allMatches(localizations.formatCompactDate(DateTime.utc(2003, 11, 22)))
        .map((match) => int.parse(match.group(0)!))
        .toList();
    if (order.length != 3 ||
        order.toSet().difference({2003, 11, 22}).isNotEmpty) {
      return null;
    }
    final parts = <int, int>{
      for (var i = 0; i < 3; i++) order[i]: int.parse(input.group(i + 1)!),
    };
    final year = parts[2003]!, month = parts[11]!, day = parts[22]!;
    if (input.group(order.indexOf(2003) + 1)!.length != 4 ||
        year < 1 ||
        month < 1 ||
        month > 12 ||
        day < 1 ||
        day > 31) {
      return null;
    }
    final value = DateTime.utc(year, month, day);
    return value.year == year && value.month == month && value.day == day
        ? value
        : null;
  }
}

/// Resolve the source TZID with its resource authority, then render the instant
/// in the user's IANA display zone. An embedded zone with the same name must not
/// replace the user's display-zone rules.
DateTime displayCalendarTime(
  CalendarTime value,
  String zone,
  CalendarClock source,
) {
  if (value.kind == TemporalKind.date) return value.value;
  final display = CalendarClock();
  final instant = (value.kind == TemporalKind.zoned ? source : display).instant(
    value,
    displayZone: zone,
  );
  return display.display(CalendarTime.utc(instant), zone);
}
