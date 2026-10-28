import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import 'civil_datetime.dart';
import 'palette.dart';

class CalendarAgenda extends StatefulWidget {
  const CalendarAgenda({
    required this.items,
    required this.date,
    required this.zone,
    required this.onOpen,
    this.days = 31,
    this.showRange = true,
    this.series = const {},
    super.key,
  });
  final List<CalendarItem> items;
  final Map<String, CalendarSeries> series;
  final DateTime date;
  final String zone;
  final int days;
  final bool showRange;
  final ValueChanged<CalendarItem> onOpen;
  @override
  State<CalendarAgenda> createState() => _CalendarAgendaState();
}

class _CalendarAgendaState extends State<CalendarAgenda> {
  final _clock = CalendarClock();
  late CalendarWindow _window;
  @override
  void initState() {
    super.initState();
    _project();
  }

  @override
  void didUpdateWidget(CalendarAgenda oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.series, widget.series) ||
        !listEquals(oldWidget.items, widget.items) ||
        civilDay(oldWidget.date) != civilDay(widget.date) ||
        oldWidget.zone != widget.zone ||
        oldWidget.days != widget.days) {
      _project();
    }
  }

  void _project() {
    final start = civilDay(widget.date),
        end = start.add(Duration(days: widget.days));
    _window = projectCalendarWindow(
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
  }

  String _label(BuildContext context, CalendarWindowEntry row) {
    final clock = widget.series[row.master.id]?.clock ?? _clock;
    String time(CalendarTime value) {
      final fields = value.kind == TemporalKind.date
          ? value.value
          : displayCalendarTime(value, widget.zone, clock);
      final localizations = MaterialLocalizations.of(context);
      return '${localizations.formatCompactDate(fields)}${value.kind == TemporalKind.date ? '' : ' · ${localizations.formatTimeOfDay(TimeOfDay.fromDateTime(fields), alwaysUse24HourFormat: true)}'}';
    }

    final prefix = row.deadline
        ? 'Scadenza · '
        : row.allDay
        ? 'Tutto il giorno · '
        : '';
    var result = '$prefix${time(row.when)}';
    if (row.end case final end?) {
      final last = row.allDay
          ? end.withFields(end.value.subtract(const Duration(days: 1)))
          : end;
      final startDay = civilDay(
        row.when.kind == TemporalKind.date
            ? row.when.value
            : displayCalendarTime(row.when, widget.zone, clock),
      );
      final endDay = civilDay(
        last.kind == TemporalKind.date
            ? last.value
            : displayCalendarTime(last, widget.zone, clock),
      );
      if (endDay != startDay) result += ' → ${time(last)}';
    }
    return result;
  }

  DateTime _day(CalendarWindowEntry row) {
    final clock = widget.series[row.master.id]?.clock ?? _clock;
    return civilDay(
      row.when.kind == TemporalKind.date
          ? row.when.value
          : displayCalendarTime(row.when, widget.zone, clock),
    );
  }

  String _clockTime(
    BuildContext context,
    CalendarWindowEntry row,
    CalendarTime value,
  ) {
    final clock = widget.series[row.master.id]?.clock ?? _clock;
    return MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(displayCalendarTime(value, widget.zone, clock)),
      alwaysUse24HourFormat: true,
    );
  }

  Widget _row(BuildContext context, CalendarWindowEntry row) {
    final scheme = Theme.of(context).colorScheme;
    final color = itemColor(row.item);
    final muted = TextStyle(fontSize: 12, color: scheme.onSurfaceVariant);
    final String lead;
    String? trail;
    if (row.deadline) {
      lead = 'Scade';
      trail = row.allDay ? null : _clockTime(context, row, row.when);
    } else if (row.allDay) {
      lead = 'Giornata';
    } else {
      lead = _clockTime(context, row, row.when);
      if (row.end case final end?) trail = _clockTime(context, row, end);
    }
    final details = [
      if (row.item.location.isNotEmpty) row.item.location,
      if (row.end != null && _label(context, row).contains('→'))
        'fino a ${_label(context, row).split('→ ').last}',
    ];
    return Semantics(
      key: ValueKey('agenda-${row.master.id}/${row.key}'),
      button: true,
      label: '${row.item.title}, ${_label(context, row)}',
      excludeSemantics: true,
      child: InkWell(
        onTap: () => widget.onOpen(row.master),
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: IntrinsicHeight(
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(
                  width: 66,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        lead,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      if (trail != null) Text(trail, style: muted),
                    ],
                  ),
                ),
                Container(
                  width: 4,
                  decoration: BoxDecoration(
                    color: row.deadline ? Colors.transparent : color,
                    border: row.deadline
                        ? Border.all(color: color, width: 1.5)
                        : null,
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        row.item.title,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      if (details.isNotEmpty)
                        Text(
                          details.join(' · '),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: muted,
                        ),
                    ],
                  ),
                ),
                if (row.master.rrule != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: Tooltip(
                      message: 'Ricorrente · modifica serie',
                      child: Icon(
                        Icons.repeat,
                        size: 16,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final localizations = MaterialLocalizations.of(context);
    final scheme = Theme.of(context).colorScheme;
    final today = civilDay(
      _clock.display(CalendarTime.utc(DateTime.now()), widget.zone),
    );
    // Day headers and entries share one lazily built list.
    final rows = <Object>[];
    DateTime? current;
    for (final row in _window.entries) {
      final day = _day(row);
      if (widget.showRange && day != current) rows.add(current = day);
      rows.add(row);
    }
    Widget header(DateTime day, bool first) {
      final label = localizations.formatFullDate(day);
      return Padding(
        padding: EdgeInsets.fromLTRB(16, first ? 4 : 20, 16, 4),
        child: Text(
          day == today
              ? 'Oggi · $label'
              : day == today.add(const Duration(days: 1))
              ? 'Domani · $label'
              : label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: day == today ? scheme.onSurface : scheme.onSurfaceVariant,
          ),
        ),
      );
    }

    return Column(
      children: [
        if (!_window.complete)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Text(
              'Alcune ricorrenze non sono visualizzabili in questo intervallo.',
              key: const ValueKey('projection-warning'),
              style: TextStyle(fontSize: 12, color: scheme.error),
            ),
          ),
        Expanded(
          child: rows.isEmpty
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(
                      widget.showRange
                          ? 'Nessun evento nei prossimi ${widget.days} giorni.'
                          : 'Nessun evento.',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: scheme.onSurfaceVariant),
                    ),
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.fromLTRB(4, 0, 4, 112),
                  itemCount: rows.length,
                  itemBuilder: (context, index) => switch (rows[index]) {
                    final DateTime day => header(day, index == 0),
                    final CalendarWindowEntry row => _row(context, row),
                    _ => const SizedBox.shrink(),
                  },
                ),
        ),
      ],
    );
  }
}
