import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import 'agenda.dart';
import 'civil_datetime.dart';
import 'palette.dart';

/// Month grid with per-day markers above the selected day's agenda. Markers use
/// the same bounded projection as the other views, so recurrences, exceptions
/// and resource clocks agree everywhere.
class MonthView extends StatefulWidget {
  const MonthView({
    required this.items,
    required this.date,
    required this.today,
    required this.zone,
    required this.onDateChanged,
    required this.onOpen,
    required this.onCreate,
    this.series = const {},
    super.key,
  });
  final List<CalendarItem> items;
  final Map<String, CalendarSeries> series;
  final DateTime date, today;
  final String zone;
  final ValueChanged<DateTime> onDateChanged, onCreate;
  final ValueChanged<CalendarItem> onOpen;
  @override
  State<MonthView> createState() => _MonthViewState();
}

class _MonthViewState extends State<MonthView> {
  static const _weekdays = ['L', 'M', 'M', 'G', 'V', 'S', 'D'];
  final _clock = CalendarClock();
  late DateTime _first;
  Map<DateTime, List<Color>> _markers = const {};

  DateTime get _gridStart =>
      DateTime.utc(_first.year, _first.month, 2 - _first.weekday);

  @override
  void initState() {
    super.initState();
    _first = DateTime.utc(widget.date.year, widget.date.month);
    _project();
  }

  @override
  void didUpdateWidget(MonthView oldWidget) {
    super.didUpdateWidget(oldWidget);
    final first = DateTime.utc(widget.date.year, widget.date.month);
    if (first != _first ||
        oldWidget.zone != widget.zone ||
        !identical(oldWidget.series, widget.series) ||
        !listEquals(oldWidget.items, widget.items)) {
      _first = first;
      _project();
    }
  }

  DateTime _civil(CalendarTime time, CalendarItem master) =>
      time.kind == TemporalKind.date
      ? time.value
      : displayCalendarTime(
          time,
          widget.zone,
          widget.series[master.id]?.clock ?? _clock,
        );

  void _project() {
    final start = _gridStart, end = start.add(const Duration(days: 42));
    final markers = <DateTime, List<Color>>{};
    final window = projectCalendarWindow(
      series: [
        for (final item in widget.items)
          widget.series[item.id] ?? CalendarSeries(master: item, clock: _clock),
      ],
      from: _clock.instant(
        CalendarTime.civil(start, tzid: widget.zone),
        displayZone: widget.zone,
      ),
      until: _clock.instant(
        CalendarTime.civil(end, tzid: widget.zone),
        displayZone: widget.zone,
      ),
      displayZone: widget.zone,
    );
    for (final entry in window.entries) {
      var day = civilDay(_civil(entry.when, entry.master));
      var last = day;
      if (entry.end case final end?) {
        final fields = _civil(end, entry.master);
        // DATE ends and midnight ends are exclusive boundaries.
        last = civilDay(fields.subtract(const Duration(microseconds: 1)));
        if (last.isBefore(day)) last = day;
      }
      if (day.isBefore(start)) day = start;
      for (var i = 0; i < 42 && !day.isAfter(last) && day.isBefore(end); i++) {
        final colors = markers.putIfAbsent(day, () => []);
        final color = itemColor(entry.item);
        if (colors.length < 3 && !colors.contains(color)) colors.add(color);
        day = DateTime.utc(day.year, day.month, day.day + 1);
      }
    }
    _markers = markers;
  }

  void _shiftMonth(int direction) {
    final month = DateTime.utc(_first.year, _first.month + direction);
    if (month.year < 2000 || month.year > 2099) return;
    final day = widget.date.day.clamp(
      1,
      DateUtils.getDaysInMonth(month.year, month.month),
    );
    widget.onDateChanged(DateTime.utc(month.year, month.month, day));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final localizations = MaterialLocalizations.of(context);
    final selected = civilDay(widget.date);
    return Column(
      children: [
        MediaQuery.withClampedTextScaling(
          maxScaleFactor: 1.3,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onHorizontalDragEnd: (details) {
              final velocity = details.primaryVelocity ?? 0;
              if (velocity.abs() > 200) _shiftMonth(velocity < 0 ? 1 : -1);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Column(
                children: [
                  Row(
                    children: [
                      for (final (index, label) in _weekdays.indexed)
                        Expanded(
                          child: Center(
                            child: Text(
                              label,
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.w600,
                                color: index > 4
                                    ? scheme.onSurfaceVariant.withValues(
                                        alpha: .7,
                                      )
                                    : scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 4),
                  for (var week = 0; week < 6; week++)
                    Row(
                      children: [
                        for (var weekday = 0; weekday < 7; weekday++)
                          Expanded(
                            child: _cell(
                              context,
                              DateTime.utc(
                                _gridStart.year,
                                _gridStart.month,
                                _gridStart.day + week * 7 + weekday,
                              ),
                              selected,
                              localizations,
                            ),
                          ),
                      ],
                    ),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 4),
        const Divider(),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 12, 2),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  localizations.formatFullDate(selected),
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Nuovo evento in questo giorno',
                visualDensity: VisualDensity.compact,
                onPressed: () => widget.onCreate(selected),
                icon: const Icon(Icons.add, size: 20),
              ),
            ],
          ),
        ),
        Expanded(
          child: CalendarAgenda(
            series: widget.series,
            items: widget.items,
            date: selected,
            zone: widget.zone,
            days: 1,
            showRange: false,
            onOpen: widget.onOpen,
          ),
        ),
      ],
    );
  }

  Widget _cell(
    BuildContext context,
    DateTime day,
    DateTime selected,
    MaterialLocalizations localizations,
  ) {
    final scheme = Theme.of(context).colorScheme;
    final inMonth = day.month == _first.month;
    final isToday = day == civilDay(widget.today);
    final isSelected = day == selected;
    final markers = _markers[day] ?? const <Color>[];
    return Semantics(
      button: true,
      selected: isSelected,
      label:
          '${localizations.formatFullDate(day)}${markers.isEmpty ? '' : ', con eventi'}',
      excludeSemantics: true,
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => widget.onDateChanged(day),
        child: SizedBox(
          height: 50,
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              AnimatedContainer(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 150),
                width: 34,
                height: 34,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: isToday
                      ? scheme.primary
                      : isSelected
                      ? scheme.surfaceContainer
                      : Colors.transparent,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Text(
                  '${day.day}',
                  style: TextStyle(
                    fontSize: 15,
                    fontWeight: isToday || isSelected
                        ? FontWeight.w700
                        : FontWeight.w500,
                    color: isToday
                        ? scheme.onPrimary
                        : inMonth
                        ? scheme.onSurface
                        : scheme.onSurfaceVariant.withValues(alpha: .45),
                  ),
                ),
              ),
              const SizedBox(height: 3),
              SizedBox(
                height: 5,
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    for (final color in markers)
                      Container(
                        width: 5,
                        height: 5,
                        margin: const EdgeInsets.symmetric(horizontal: 1.5),
                        decoration: BoxDecoration(
                          color: inMonth ? color : color.withValues(alpha: .4),
                          shape: BoxShape.circle,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
