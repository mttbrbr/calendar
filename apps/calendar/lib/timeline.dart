import 'dart:async';
import 'dart:math' as math;

import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_layout/calendar_layout.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart' show kTouchSlop;
import 'package:flutter/services.dart';

import 'palette.dart';
import 'civil_datetime.dart';
import 'timeline_index.dart';

typedef _DayProjection = ({
  Map<String, Occurrence> byId,
  List<EventPlacement> placements,
  List<CalendarWindowEntry> allDay,
  bool unsupported,
});

class TimelineView extends StatefulWidget {
  const TimelineView({
    required this.date,
    required this.days,
    required this.zone,
    required this.items,
    required this.allItems,
    required this.onDateChanged,
    required this.onCreate,
    required this.onEdit,
    required this.onDrop,
    required this.onResize,
    required this.onComplete,
    this.onCreateRange,
    this.scrollToNow = false,
    this.series = const {},
    super.key,
  });
  final Map<String, CalendarSeries> series;
  final DateTime date;
  final int days;
  final String zone;
  final List<CalendarItem> items, allItems;
  final ValueChanged<DateTime> onDateChanged;

  /// A long press without dragging creates at the pressed slot.
  final ValueChanged<DateTime> onCreate;

  /// A long press dragged over the grid selects a civil range on one day. The
  /// preview stays visible until the returned future completes.
  final Future<void> Function(DateTime start, DateTime end)? onCreateRange;

  /// Opens near the current time when today is visible, instead of 07:00.
  final bool scrollToNow;
  final ValueChanged<CalendarItem> onEdit, onComplete;
  final void Function(CalendarItem, DateTime) onDrop;
  final void Function(CalendarItem, CalendarTime) onResize;
  @override
  State<TimelineView> createState() => _TimelineViewState();
}

class _TimelineViewState extends State<TimelineView> {
  static final _epoch = DateTime.utc(2000);
  static const _dayCount = 36525;
  // Created on the first layout, when the viewport height is known, so the
  // initial offset is always within range and never animates into place.
  ScrollController? _verticalController;
  ScrollController get _vertical => _verticalController!;
  final _viewport = GlobalKey();
  final _horizontal = ScrollController();
  final _header = ScrollController();
  final _clock = CalendarClock();
  final _projections = <int, _DayProjection>{};
  TimelineIndex? _seriesIndex;
  late TaskReferenceIndex _links;
  final _planned = <(String, String)>{}, _completed = <(String, String)>{};
  double _hourHeight = 64, _pinchHeight = 64, _columnWidth = 0;
  // Scrollable keeps its first physics instance while the type is unchanged,
  // so the snap stride is read from shared state instead of being captured.
  final _stride = _Stride();
  String? _selected;
  final _hover = ValueNotifier<({DateTime day, int minute})?>(null);
  DateTime? get _hoverDay => _hover.value?.day;
  int? get _hoverMinute => _hover.value?.minute;
  bool _zooming = false;
  String? _resizing;
  final _resize = ValueNotifier<double>(0);
  double get _resizeDelta => _resize.value;
  Timer? _timer;
  int _lastIndex = -1;
  // Ticks the current-time line without rebuilding columns; a full rebuild
  // happens only when the civil day changes.
  final _now = ValueNotifier<DateTime>(DateTime.now());
  // Range being drawn with long press + drag, in minutes of one civil day.
  final _creation = ValueNotifier<({DateTime day, int start, int end})?>(null);
  BuildContext? _creationColumn;
  // Identifies one selection, so a closing editor never clears a newer one.
  int _creationGeneration = 0;
  int _creationAnchor = 0;
  double _creationPressY = 0;
  bool _creationMoved = false;
  Offset? _creationPointer;
  Timer? _autoScroll;
  double _autoScrollStep = 0;

  bool _hasRecurrence(CalendarItem item) {
    final source = widget.series[item.id];
    return item.rrule != null ||
        (source?.rdates.isNotEmpty ?? false) ||
        (source?.exdates.isNotEmpty ?? false) ||
        (source?.overrides.isNotEmpty ?? false);
  }

  int _index(DateTime date) => DateTime.utc(
    date.year,
    date.month,
    date.day,
  ).difference(_epoch).inDays.clamp(0, _dayCount - widget.days);
  DateTime _dateAt(int index) {
    final fields = _epoch.add(Duration(days: index));
    return DateTime.utc(fields.year, fields.month, fields.day);
  }

  @override
  void initState() {
    super.initState();
    _indexLinks();
    _horizontal.addListener(_scrolled);
    _timer = Timer.periodic(const Duration(minutes: 1), (_) {
      final now = DateTime.now();
      final changedDay = !DateUtils.isSameDay(
        _clock.display(CalendarTime.utc(now), widget.zone),
        _clock.display(CalendarTime.utc(_now.value), widget.zone),
      );
      _now.value = now;
      if (changedDay && mounted) setState(() {});
    });
  }

  void _scrolled() {
    if (_header.hasClients) _header.jumpTo(_horizontal.offset);
    if (_columnWidth <= 0) return;
    final index = (_horizontal.offset / _columnWidth + .001).floor();
    if (index != _lastIndex) {
      _lastIndex = index;
      widget.onDateChanged(_dateAt(index));
    }
  }

  @override
  void didUpdateWidget(TimelineView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.zone != widget.zone ||
        !identical(oldWidget.series, widget.series) ||
        !listEquals(oldWidget.items, widget.items)) {
      _projections.clear();
      _seriesIndex = null;
    }
    if (!listEquals(oldWidget.allItems, widget.allItems)) _indexLinks();
    if ((!DateUtils.isSameDay(oldWidget.date, widget.date) &&
            _index(widget.date) != _lastIndex) ||
        oldWidget.days != widget.days) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _jumpToDate());
    }
  }

  void _indexLinks() {
    _links = TaskReferenceIndex(widget.allItems);
    _planned.clear();
    _completed.clear();
    for (final item in widget.allItems) {
      final task = _links.resolve(item);
      final cycle = item.occurrenceKey;
      if (task == null || cycle == null) continue;
      if (item.kind == ItemKind.block) _planned.add((task.id, cycle));
      if (item.kind == ItemKind.completion) _completed.add((task.id, cycle));
    }
  }

  void _jumpToDate() {
    if (!mounted || !_horizontal.hasClients || _columnWidth <= 0) return;
    _lastIndex = _index(widget.date);
    _horizontal.jumpTo(
      (_lastIndex * _columnWidth).clamp(
        0,
        _horizontal.position.maxScrollExtent,
      ),
    );
    if (_header.hasClients) _header.jumpTo(_horizontal.offset);
  }

  @override
  void dispose() {
    _timer?.cancel();
    _autoScroll?.cancel();
    _creation.dispose();
    _now.dispose();
    _hover.dispose();
    _resize.dispose();
    _horizontal.removeListener(_scrolled);
    _verticalController?.dispose();
    _horizontal.dispose();
    _header.dispose();
    super.dispose();
  }

  void _zoom(double next, {double? focalY}) {
    final old = _hourHeight;
    next = next.clamp(40, 120);
    if ((next - old).abs() < .1) return;
    final anchor = focalY ?? 180;
    final offset = _vertical.hasClients
        ? (_vertical.offset + anchor) / old * next - anchor
        : 0.0;
    setState(() => _hourHeight = next);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _vertical.hasClients) {
        _vertical.jumpTo(offset.clamp(0, _vertical.position.maxScrollExtent));
      }
    });
  }

  static const _gutter = 48.0;

  double _initialOffset(double viewport) {
    // 07:00 with its hour label fully visible.
    var minute = 7 * 60 - 12 / 64 * 60;
    if (widget.scrollToNow) {
      final now = _clock.display(CalendarTime.utc(DateTime.now()), widget.zone);
      final first = civilDay(widget.date);
      final today = civilDay(now);
      if (!today.isBefore(first) &&
          today.isBefore(first.add(Duration(days: widget.days)))) {
        minute = math.max(0, now.hour * 60.0 + now.minute - 90);
      }
    }
    final max = math.max(0.0, 24 * _hourHeight - viewport);
    return (minute / 60 * _hourHeight).clamp(0.0, max);
  }

  void _startCreation(
    BuildContext column,
    DateTime day,
    TimelineScale scale,
    Offset global,
  ) {
    final box = column.findRenderObject()! as RenderBox;
    final local = box.globalToLocal(global);
    final anchor = scale.snap(scale.minute(local.dy)).clamp(0, 1425);
    _creationColumn = column;
    _creationGeneration++;
    _creationAnchor = anchor;
    _creationPressY = local.dy;
    _creationMoved = false;
    _creationPointer = global;
    _creation.value = (
      day: day,
      start: anchor,
      end: math.min(anchor + 30, 1440),
    );
    HapticFeedback.selectionClick();
  }

  void _moveCreation(Offset global) {
    if (_creation.value == null) return;
    _creationPointer = global;
    _applyCreationPointer();
    _updateAutoScroll(global);
  }

  void _applyCreationPointer() {
    final range = _creation.value, column = _creationColumn;
    final pointer = _creationPointer;
    if (range == null || column == null || pointer == null || !column.mounted) {
      return;
    }
    final box = column.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    final y = box.globalToLocal(pointer).dy;
    if (!_creationMoved && (y - _creationPressY).abs() < kTouchSlop) return;
    _creationMoved = true;
    final scale = TimelineScale(_hourHeight);
    final minute = scale.snap(scale.minute(y));
    final anchor = _creationAnchor;
    // The pressed slot is always included; the finger moves the other edge.
    final start = minute > anchor ? anchor : math.max(0, minute);
    final end = minute > anchor ? minute : math.min(anchor + 15, 1440);
    if (start != range.start || end != range.end) {
      HapticFeedback.selectionClick();
      _creation.value = (day: range.day, start: start, end: end);
    }
  }

  void _updateAutoScroll(Offset global) {
    final box = _viewport.currentContext?.findRenderObject();
    if (box is! RenderBox) return;
    const edge = 56.0;
    final y = box.globalToLocal(global).dy, height = box.size.height;
    final depth = y < edge
        ? y - edge
        : y > height - edge
        ? y - (height - edge)
        : 0.0;
    if (depth == 0) {
      _stopAutoScroll();
      return;
    }
    // Deeper into the edge scrolls faster, up to ~1 hour per second at 64 dp/h.
    _autoScrollStep = (depth.clamp(-edge, edge) / edge) * 18;
    _autoScroll ??= Timer.periodic(const Duration(milliseconds: 16), (_) {
      if (!mounted || _creation.value == null || !_vertical.hasClients) {
        _stopAutoScroll();
        return;
      }
      final position = _vertical.position;
      final next = (position.pixels + _autoScrollStep).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if (next == position.pixels) return;
      _vertical.jumpTo(next);
      _applyCreationPointer();
    });
  }

  void _stopAutoScroll() {
    _autoScroll?.cancel();
    _autoScroll = null;
  }

  void _cancelCreation() {
    _stopAutoScroll();
    _creationColumn = null;
    _creation.value = null;
  }

  void _finishCreation() {
    _stopAutoScroll();
    final range = _creation.value;
    _creationColumn = null;
    if (range == null) return;
    final day = range.day;
    DateTime at(int minute) =>
        DateTime.utc(day.year, day.month, day.day, minute ~/ 60, minute % 60);
    final onRange = widget.onCreateRange;
    if (!_creationMoved || onRange == null) {
      _creation.value = null;
      widget.onCreate(at(range.start));
      return;
    }
    final generation = _creationGeneration;
    unawaited(
      onRange(at(range.start), at(range.end)).whenComplete(() {
        if (mounted && generation == _creationGeneration) {
          _creation.value = null;
        }
      }),
    );
  }

  Widget _creationPreview(
    DateTime day,
    TimelineScale scale,
  ) => ValueListenableBuilder(
    valueListenable: _creation,
    builder: (context, range, _) {
      if (range == null || !DateUtils.isSameDay(range.day, day)) {
        return const SizedBox.shrink();
      }
      final scheme = Theme.of(context).colorScheme;
      String clock(int minute) =>
          '${(minute ~/ 60).toString().padLeft(2, '0')}:${(minute % 60).toString().padLeft(2, '0')}';
      final minutes = range.end - range.start;
      final length = minutes < 60
          ? '$minutes min'
          : minutes % 60 == 0
          ? '${minutes ~/ 60} h'
          : '${minutes ~/ 60} h ${minutes % 60} min';
      return Positioned(
        key: const ValueKey('create-preview'),
        top: scale.y(range.start.toDouble()) + 1,
        height: math.max(18, scale.y(minutes.toDouble()) - 2),
        left: 2,
        right: 2,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: .1),
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: scheme.primary, width: 1.5),
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 3, 4, 3),
              // Range on the first line, length below: neither wraps.
              child: Text.rich(
                TextSpan(
                  text: '${clock(range.start)} – ${clock(range.end)}',
                  children: [
                    TextSpan(
                      text: '\n$length',
                      style: TextStyle(
                        fontWeight: FontWeight.w500,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                key: const ValueKey('create-preview-label'),
                maxLines: 2,
                softWrap: false,
                overflow: TextOverflow.fade,
                style: TextStyle(
                  fontSize: 11,
                  height: 1.25,
                  fontWeight: FontWeight.w600,
                  color: scheme.onSurface,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ),
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final tasks = widget.items
        .where(
          (e) =>
              e.isTask &&
              !e.isCompleted &&
              !_planned.contains((e.id, e.completionRepeat?.cycle ?? 'single')),
        )
        .toList();
    final hasAllDay = widget.items.any(
      (e) =>
          (e.kind == ItemKind.event || e.kind == ItemKind.block) &&
          e.start?.kind == TemporalKind.date,
    );
    return Column(
      children: [
        if (tasks.isNotEmpty)
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              children: [
                Center(
                  child: Padding(
                    padding: const EdgeInsets.only(right: 10),
                    child: Text(
                      'Da pianificare',
                      style: TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
                for (final task in tasks)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: LongPressDraggable<CalendarItem>(
                      dragAnchorStrategy: pointerDragAnchorStrategy,
                      data: task,
                      maxSimultaneousDrags: task.readOnly ? 0 : 1,
                      onDragStarted: HapticFeedback.selectionClick,
                      feedback: _DragFeedback(
                        title: task.title,
                        color: itemColor(task),
                      ),
                      child: ActionChip(
                        visualDensity: VisualDensity.compact,
                        avatar: Container(
                          width: 8,
                          height: 8,
                          decoration: BoxDecoration(
                            color: itemColor(task),
                            shape: BoxShape.circle,
                          ),
                        ),
                        label: Text(
                          '${task.title} · ${task.estimatedMinutes ?? 30} min',
                        ),
                        onPressed: () => widget.onEdit(task),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        Expanded(
          child: LayoutBuilder(
            builder: (context, constraints) {
              // Binary-exact strides avoid accumulating floating point error
              // across the century-long virtual list (notably at widths whose
              // division by three/seven repeats). Quantization is <1/64 dp.
              final width = math.max(
                1.0,
                (((constraints.maxWidth - _gutter) / widget.days) * 64)
                        .floorToDouble() /
                    64,
              );
              _stride.value = width;
              _verticalController ??= ScrollController(
                initialScrollOffset: _initialOffset(
                  constraints.maxHeight - (hasAllDay ? 86 : 60) - 1,
                ),
              );
              if ((_columnWidth - width).abs() > .1) {
                _columnWidth = width;
                WidgetsBinding.instance.addPostFrameCallback(
                  (_) => _jumpToDate(),
                );
              }
              return Column(
                children: [
                  // Fixed-height calendar chrome scales text up to a bound so
                  // large accessibility sizes cannot overflow the day header.
                  MediaQuery.withClampedTextScaling(
                    maxScaleFactor: 1.3,
                    child: SizedBox(
                      height: hasAllDay ? 86 : 60,
                      child: Row(
                        children: [
                          SizedBox(
                            width: _gutter,
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                _ZoomButton(
                                  tooltip: 'Aumenta scala oraria',
                                  icon: Icons.add,
                                  onPressed: () => _zoom(_hourHeight + 12),
                                ),
                                _ZoomButton(
                                  tooltip: 'Riduci scala oraria',
                                  icon: Icons.remove,
                                  onPressed: () => _zoom(_hourHeight - 12),
                                ),
                              ],
                            ),
                          ),
                          Expanded(
                            child: ListView.builder(
                              controller: _header,
                              physics: const NeverScrollableScrollPhysics(),
                              scrollDirection: Axis.horizontal,
                              itemExtent: width,
                              itemCount: _dayCount,
                              itemBuilder: (context, index) =>
                                  _dayHeader(_dateAt(index)),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const Divider(),
                  Expanded(
                    child: GestureDetector(
                      onScaleStart: (_) {
                        _pinchHeight = _hourHeight;
                        _zooming = true;
                      },
                      onScaleEnd: (_) => _zooming = false,
                      onScaleUpdate: (details) {
                        if (details.pointerCount >= 2) {
                          _zoom(
                            _pinchHeight * details.scale,
                            focalY: details.localFocalPoint.dy,
                          );
                        }
                      },
                      child: SingleChildScrollView(
                        key: _viewport,
                        controller: _vertical,
                        child: SizedBox(
                          height: 24 * _hourHeight,
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              SizedBox(
                                width: _gutter,
                                height: 24 * _hourHeight,
                                child: MediaQuery.withClampedTextScaling(
                                  maxScaleFactor: 1.2,
                                  child: _hours(),
                                ),
                              ),
                              Expanded(
                                child: ListView.builder(
                                  controller: _horizontal,
                                  physics: _DaySnapPhysics(_stride),
                                  scrollDirection: Axis.horizontal,
                                  itemExtent: width,
                                  itemCount: _dayCount,
                                  itemBuilder: (context, index) =>
                                      _dayColumn(_dateAt(index)),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _dayHeader(DateTime day) {
    final today = DateUtils.isSameDay(
      day,
      _clock.display(CalendarTime.utc(DateTime.now()), widget.zone),
    );
    final scheme = Theme.of(context).colorScheme;
    const weekdays = ['lun', 'mar', 'mer', 'gio', 'ven', 'sab', 'dom'];
    final allDay = _projectDay(day).allDay;
    return Semantics(
      label: MaterialLocalizations.of(context).formatFullDate(day),
      child: Column(
        children: [
          const SizedBox(height: 4),
          Text(
            weekdays[day.weekday - 1],
            style: TextStyle(
              fontSize: 12,
              fontWeight: FontWeight.w500,
              color: today ? scheme.onSurface : scheme.onSurfaceVariant,
            ),
          ),
          const SizedBox(height: 2),
          Container(
            width: 32,
            height: 32,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: today ? scheme.primary : Colors.transparent,
              borderRadius: BorderRadius.circular(10),
            ),
            child: Text(
              '${day.day}',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: today ? scheme.onPrimary : scheme.onSurface,
              ),
            ),
          ),
          if (allDay.isNotEmpty)
            Expanded(
              child: GestureDetector(
                onTap: () => _openAllDay(allDay),
                child: Container(
                  margin: const EdgeInsets.fromLTRB(2, 4, 2, 2),
                  padding: const EdgeInsets.symmetric(horizontal: 5),
                  alignment: Alignment.centerLeft,
                  decoration: BoxDecoration(
                    color: itemColor(allDay.first.item),
                    borderRadius: BorderRadius.circular(5),
                  ),
                  child: Text(
                    allDay.length == 1
                        ? allDay.first.item.title
                        : '${allDay.length} tutto il giorno',
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.fade,
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _openAllDay(List<CalendarWindowEntry> entries) async {
    if (entries.length == 1) {
      widget.onEdit(entries.single.master);
      return;
    }
    final selected = await showModalBottomSheet<CalendarItem>(
      context: context,
      useSafeArea: true,
      builder: (context) => ListView(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 16),
        children: [
          const ListTile(
            title: Text(
              'Tutto il giorno',
              style: TextStyle(fontWeight: FontWeight.w700, fontSize: 18),
            ),
          ),
          for (final entry in entries)
            ListTile(
              leading: Container(
                width: 12,
                height: 12,
                decoration: BoxDecoration(
                  color: itemColor(entry.item),
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
              title: Text(entry.item.title),
              onTap: () => Navigator.pop(context, entry.master),
            ),
        ],
      ),
    );
    if (selected != null && mounted) widget.onEdit(selected);
  }

  Widget _hours() {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;
    return Stack(
      clipBehavior: Clip.none,
      children: [
        for (var hour = 1; hour < 24; hour++)
          Positioned(
            top: hour * _hourHeight - 7,
            right: 8,
            child: Text(
              '${hour.toString().padLeft(2, '0')}:00',
              style: TextStyle(
                fontSize: 11,
                color: color,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
      ],
    );
  }

  _DayProjection _projectDay(DateTime day) {
    final key = day.year * 10000 + day.month * 100 + day.day;
    final cached = _projections.remove(key);
    if (cached != null) {
      _projections[key] = cached;
      return cached;
    }
    final nextDay = DateTime.utc(day.year, day.month, day.day + 1);
    final from = _clock.instant(
      CalendarTime.civil(day, tzid: widget.zone),
      displayZone: widget.zone,
    );
    final until = _clock.instant(
      CalendarTime.civil(nextDay, tzid: widget.zone),
      displayZone: widget.zone,
    );
    final index = _seriesIndex ??= TimelineIndex([
      for (final item in widget.items.where(
        (item) => item.kind == ItemKind.event || item.kind == ItemKind.block,
      ))
        widget.series[item.id] ?? CalendarSeries(master: item, clock: _clock),
    ], displayZone: widget.zone);
    final window = projectCalendarWindow(
      series: index.around(from, until).toList(),
      from: from,
      until: until,
      displayZone: widget.zone,
    );
    final byId = <String, Occurrence>{};
    final intervals = <LayoutEvent>[];
    for (final entry in window.entries.where((entry) => !entry.allDay)) {
      final occurrence = Occurrence(
        item: entry.item,
        key: entry.key,
        start: entry.when,
        end: entry.end!,
      );
      final id = '${occurrence.item.id}/${occurrence.key}';
      byId[id] = occurrence;
      final clock = widget.series[entry.master.id]?.clock ?? _clock;
      final start = displayCalendarTime(occurrence.start, widget.zone, clock);
      final end = displayCalendarTime(occurrence.end, widget.zone, clock);
      final startMinute = DateUtils.isSameDay(start, day)
          ? start.hour * 60.0 + start.minute
          : 0.0;
      final endMinute = DateUtils.isSameDay(end, day)
          ? end.hour * 60.0 + end.minute
          : 1440.0;
      if (endMinute > startMinute) {
        intervals.add(LayoutEvent(id, startMinute, endMinute));
      }
    }
    final placements = arrangeEvents(intervals);
    final result = (
      byId: byId,
      placements: placements,
      unsupported: !window.complete,
      allDay: window.entries.where((entry) => entry.allDay).toList(),
    );
    _projections[key] = result;
    if (_projections.length > 60) _projections.remove(_projections.keys.first);
    return result;
  }

  Widget _dayColumn(DateTime day) {
    final projection = _projectDay(day);
    final byId = projection.byId, placements = projection.placements;
    final unsupported = projection.unsupported;
    final scale = TimelineScale(_hourHeight);
    return LayoutBuilder(
      builder: (context, constraints) => DragTarget<CalendarItem>(
        onWillAcceptWithDetails: (details) =>
            !details.data.readOnly &&
            !details.data.isAllDay &&
            !_hasRecurrence(details.data),
        onMove: (details) {
          final minute = _dropMinute(context, details.offset, scale);
          if (!DateUtils.isSameDay(_hoverDay, day) || _hoverMinute != minute) {
            if (_hoverMinute != null) HapticFeedback.selectionClick();
            _hover.value = (day: day, minute: minute);
          }
        },
        onLeave: (_) {
          if (DateUtils.isSameDay(_hoverDay, day)) _clearHover();
        },
        onAcceptWithDetails: (details) {
          final minute = _dropMinute(context, details.offset, scale);
          _clearHover();
          widget.onDrop(
            details.data,
            DateTime.utc(
              day.year,
              day.month,
              day.day,
              minute ~/ 60,
              minute % 60,
            ),
          );
        },
        builder: (context, candidates, rejected) => Listener(
          // A cancelled pointer (e.g. a system gesture) ends the selection.
          onPointerCancel: (_) {
            if (_creation.value != null) _cancelCreation();
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: _selected == null
                ? null
                : () => setState(() => _selected = null),
            onLongPressStart: (details) =>
                _startCreation(context, day, scale, details.globalPosition),
            onLongPressMoveUpdate: (details) =>
                _moveCreation(details.globalPosition),
            onLongPressEnd: (_) => _finishCreation(),
            child: Stack(
              clipBehavior: Clip.hardEdge,
              children: [
                Positioned.fill(
                  child: RepaintBoundary(
                    child: CustomPaint(
                      painter: _GridPainter(
                        _hourHeight,
                        Theme.of(context).dividerColor,
                        day.weekday > 5
                            ? Theme.of(context).colorScheme.surfaceContainer
                                  .withValues(alpha: .5)
                            : Colors.transparent,
                      ),
                    ),
                  ),
                ),
                ValueListenableBuilder(
                  valueListenable: _hover,
                  builder: (context, hover, _) {
                    if (candidates.isEmpty ||
                        !DateUtils.isSameDay(hover?.day, day)) {
                      return const SizedBox.shrink();
                    }
                    return AnimatedPositioned(
                      key: ValueKey('drop-preview-${day.toIso8601String()}'),
                      duration: _motionDuration(
                        context,
                        const Duration(milliseconds: 80),
                      ),
                      curve: Curves.easeOutCubic,
                      top: scale.y(_hoverMinute!.toDouble()),
                      height: math.max(
                        22,
                        scale.y(_dragDuration(candidates.first!)),
                      ),
                      left: 3,
                      right: 3,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.primary
                                .withValues(alpha: .12),
                            borderRadius: BorderRadius.circular(7),
                            border: Border.all(
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(4),
                            child: Text(
                              '${(_hoverMinute! ~/ 60).toString().padLeft(2, '0')}:${(_hoverMinute! % 60).toString().padLeft(2, '0')}',
                              key: const ValueKey('drop-preview-time'),
                              style: const TextStyle(
                                fontSize: 11,
                                fontWeight: FontWeight.w600,
                              ),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
                if (unsupported)
                  const Positioned(
                    top: 8,
                    left: 4,
                    right: 4,
                    child: Text(
                      'Ricorrenza da verificare',
                      style: TextStyle(fontSize: 10),
                    ),
                  ),
                for (final placement in placements)
                  ValueListenableBuilder<double>(
                    key: ValueKey(
                      'event-layout-${byId[placement.event.id]!.item.id}/${!_hasRecurrence(byId[placement.event.id]!.item) ? 'single' : byId[placement.event.id]!.key}',
                    ),
                    valueListenable: _resize,
                    child: RepaintBoundary(
                      child: _eventCard(
                        byId[placement.event.id]!,
                        placement,
                        scale,
                      ),
                    ),
                    builder: (context, delta, child) => AnimatedPositioned(
                      duration: _zooming || _resizing != null
                          ? Duration.zero
                          : _motionDuration(
                              context,
                              const Duration(milliseconds: 200),
                            ),
                      curve: Curves.easeOutCubic,
                      top: scale.y(placement.event.startMinute) + 1,
                      height: math.max(
                        12,
                        scale.y(
                              placement.event.endMinute -
                                  placement.event.startMinute,
                            ) -
                            2 +
                            (_resizing == byId[placement.event.id]!.item.id
                                ? _resizeDelta
                                : 0),
                      ),
                      left: placement.leftFraction * constraints.maxWidth + 2,
                      width: math.max(
                        8,
                        placement.widthFraction * constraints.maxWidth - 4,
                      ),
                      child: child!,
                    ),
                  ),
                _creationPreview(day, scale),
                if (DateUtils.isSameDay(
                  day,
                  _clock.display(CalendarTime.utc(DateTime.now()), widget.zone),
                ))
                  ValueListenableBuilder(
                    valueListenable: _now,
                    builder: (context, _, _) => Positioned(
                      top: scale.y(_nowMinute()) - 4,
                      left: 0,
                      right: 0,
                      child: IgnorePointer(
                        child: SizedBox(
                          height: 8,
                          child: Stack(
                            clipBehavior: Clip.none,
                            children: [
                              Positioned(
                                left: 0,
                                right: 0,
                                top: 3.25,
                                child: Container(
                                  height: 1.5,
                                  color: Theme.of(context).colorScheme.tertiary,
                                ),
                              ),
                              Positioned(
                                left: -4,
                                top: 0,
                                child: Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: Theme.of(context)
                                        .colorScheme
                                        .tertiary,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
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

  double _nowMinute() {
    final now = _clock.display(CalendarTime.utc(DateTime.now()), widget.zone);
    return now.hour * 60.0 + now.minute;
  }

  Duration _motionDuration(BuildContext context, Duration duration) =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : duration;

  int _dropMinute(BuildContext context, Offset offset, TimelineScale scale) {
    final box = context.findRenderObject()! as RenderBox;
    return scale
        .snap(scale.minute(box.globalToLocal(offset).dy))
        .clamp(0, 1425);
  }

  double _dragDuration(CalendarItem item) {
    if (item.isTask) return (item.estimatedMinutes ?? 30).toDouble();
    final clock = widget.series[item.id]?.clock ?? _clock;
    return clock
        .instant(item.end!, displayZone: widget.zone)
        .difference(clock.instant(item.start!, displayZone: widget.zone))
        .inMinutes
        .toDouble();
  }

  void _clearHover() {
    if (mounted && (_hoverDay != null || _hoverMinute != null)) {
      _hover.value = null;
    }
  }

  Widget _eventCard(
    Occurrence occurrence,
    EventPlacement placement,
    TimelineScale scale,
  ) {
    final item = occurrence.item;
    final selected = _selected == item.id;
    final color = itemColor(item);
    final task = item.kind == ItemKind.block ? _links.resolve(item) : null;
    final completed =
        task != null &&
        ((task.completionRepeat == null && task.isCompleted) ||
            _completed.contains((task.id, item.occurrenceKey)));
    final canComplete =
        task != null &&
        !task.readOnly &&
        !completed &&
        (task.completionRepeat?.cycle ?? 'single') == item.occurrenceKey;
    final resourceClock =
        widget.series[item.id.split('/exception/').first]?.clock ?? _clock;
    final time = displayCalendarTime(
      occurrence.start,
      widget.zone,
      resourceClock,
    );
    final label =
        '${time.hour.toString().padLeft(2, '0')}:${time.minute.toString().padLeft(2, '0')}';
    final duration = resourceClock
        .instant(occurrence.end, displayZone: widget.zone)
        .difference(
          resourceClock.instant(occurrence.start, displayZone: widget.zone),
        )
        .inMinutes;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ink = Theme.of(context).colorScheme.onSurface;
    const onColor = Colors.white;
    // Past occurrences recede to the tinted style; white text on a faded fill
    // would lose contrast.
    final past = resourceClock
        .instant(occurrence.end, displayZone: widget.zone)
        .isBefore(_now.value);
    final tinted = completed || past || item.kind == ItemKind.block;
    Widget card = Semantics(
      button: true,
      explicitChildNodes: true,
      label:
          '${item.title}, $label, $duration minuti${completed ? ', completata' : ''}${item.kind == ItemKind.block && task == null ? ', collegamento attività da verificare' : ''}',
      child: Material(
        color: tinted
            ? Color.alphaBlend(
                color.withValues(alpha: dark ? .35 : .18),
                Theme.of(context).colorScheme.surface,
              )
            : color,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(6),
          side: selected
              ? BorderSide(color: ink, width: 2)
              : item.kind == ItemKind.block
              ? BorderSide(color: color, width: 1.2)
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () {
            setState(() => _selected = item.id);
            widget.onEdit(item);
          },
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 3, 4, 3),
            child: LayoutBuilder(
              builder: (context, size) {
                final solid = !tinted;
                final textColor = solid ? onColor : ink;
                final narrow = size.maxWidth < 64;
                if (size.maxHeight < 21) {
                  return Text(
                    item.title,
                    maxLines: 1,
                    softWrap: false,
                    overflow: TextOverflow.fade,
                    style: TextStyle(
                      fontSize: 11,
                      height: 1.15,
                      color: textColor,
                      fontWeight: FontWeight.w600,
                    ),
                  );
                }
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Flexible(
                      child: Text(
                        item.title,
                        maxLines: narrow ? 1 : (size.maxHeight > 65 ? 3 : 2),
                        softWrap: !narrow,
                        overflow: narrow
                            ? TextOverflow.fade
                            : TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          height: 1.2,
                          color: textColor,
                          fontWeight: FontWeight.w600,
                          decoration: completed
                              ? TextDecoration.lineThrough
                              : null,
                        ),
                      ),
                    ),
                    if (size.maxHeight > 36)
                      Text(
                        narrow ? label : '$label · ${duration}m',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.fade,
                        style: TextStyle(
                          fontSize: 11,
                          color: textColor.withValues(alpha: .8),
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    if (size.maxHeight > 75 && item.kind == ItemKind.block)
                      SizedBox(
                        height: 26,
                        child: IconButton(
                          padding: EdgeInsets.zero,
                          alignment: Alignment.centerLeft,
                          color: color,
                          tooltip: completed
                              ? 'Attività completata'
                              : task == null
                              ? 'Collegamento attività da verificare'
                              : canComplete
                              ? 'Completa attività'
                              : 'Blocco di un ciclo precedente',
                          iconSize: 18,
                          icon: Icon(
                            completed
                                ? Icons.task_alt
                                : task == null
                                ? Icons.link_off
                                : Icons.radio_button_unchecked,
                          ),
                          onPressed: canComplete
                              ? () => widget.onComplete(task)
                              : null,
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
    if (!item.readOnly && !_hasRecurrence(item)) {
      card = LongPressDraggable<CalendarItem>(
        data: item,
        dragAnchorStrategy: childDragAnchorStrategy,
        onDragStarted: () {
          HapticFeedback.selectionClick();
          setState(() => _selected = item.id);
        },
        onDragEnd: (_) => _clearHover(),
        feedback: _DragFeedback(title: item.title, color: color),
        childWhenDragging: Opacity(opacity: .35, child: card),
        child: card,
      );
    }
    if (selected && !item.readOnly && !_hasRecurrence(item)) {
      card = Stack(
        children: [
          Positioned.fill(child: card),
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            height: 12,
            child: Semantics(
              key: ValueKey('resize-${item.id}'),
              container: true,
              label: 'Ridimensiona evento',
              onIncrease: () => widget.onResize(
                item,
                item.end!.withFields(
                  item.end!.value.add(const Duration(minutes: 15)),
                ),
              ),
              onDecrease: duration > 15
                  ? () => widget.onResize(
                      item,
                      item.end!.withFields(
                        item.end!.value.subtract(const Duration(minutes: 15)),
                      ),
                    )
                  : null,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onVerticalDragStart: (_) => setState(() {
                  _resizing = item.id;
                  _resize.value = 0;
                }),
                onVerticalDragUpdate: (details) {
                  _resize.value += details.delta.dy;
                },
                onVerticalDragCancel: () => setState(() {
                  _resizing = null;
                  _resize.value = 0;
                }),
                onVerticalDragEnd: (_) {
                  final minutes =
                      (_resizeDelta / scale.hourHeight * 60 / 15).round() * 15;
                  final end = item.end!.withFields(
                    item.end!.value.add(Duration(minutes: minutes)),
                  );
                  setState(() {
                    _resizing = null;
                    _resize.value = 0;
                  });
                  if (minutes != 0 && end.value.isAfter(item.start!.value)) {
                    widget.onResize(item, end);
                  }
                },
                child: Center(
                  child: Container(
                    width: 22,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white,
                      borderRadius: BorderRadius.circular(3),
                      border: Border.all(color: ink, width: .5),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }
    return card;
  }
}

class _GridPainter extends CustomPainter {
  const _GridPainter(this.hourHeight, this.lineColor, this.background);
  final double hourHeight;
  final Color lineColor, background;
  @override
  void paint(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = background);
    final paint = Paint()
      ..color = lineColor
      ..strokeWidth = .5;
    canvas.drawLine(const Offset(0, 0), Offset(0, size.height), paint);
    for (var i = 0; i <= 24; i++) {
      canvas.drawLine(
        Offset(0, i * hourHeight),
        Offset(size.width, i * hourHeight),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_GridPainter old) =>
      old.hourHeight != hourHeight ||
      old.lineColor != lineColor ||
      old.background != background;
}

class _ZoomButton extends StatelessWidget {
  const _ZoomButton({
    required this.tooltip,
    required this.icon,
    required this.onPressed,
  });
  final String tooltip;
  final IconData icon;
  final VoidCallback onPressed;
  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    style: IconButton.styleFrom(
      minimumSize: const Size(36, 28),
      fixedSize: const Size(36, 28),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    iconSize: 16,
    color: Theme.of(context).colorScheme.onSurfaceVariant,
    onPressed: onPressed,
    icon: Icon(icon),
  );
}

class _DragFeedback extends StatelessWidget {
  const _DragFeedback({required this.title, required this.color});
  final String title;
  final Color color;
  @override
  Widget build(BuildContext context) => Material(
    elevation: 6,
    color: color,
    borderRadius: BorderRadius.circular(8),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      child: Text(
        title,
        style: const TextStyle(
          color: Colors.white,
          fontWeight: FontWeight.w600,
          fontSize: 13,
        ),
      ),
    ),
  );
}

/// Lets a fling travel naturally, then settles on a whole day column so the
/// visible range never stops between two days.
class _Stride {
  double value = 0;
}

class _DaySnapPhysics extends ScrollPhysics {
  const _DaySnapPhysics(this.stride, {super.parent});
  final _Stride stride;
  @override
  _DaySnapPhysics applyTo(ScrollPhysics? ancestor) =>
      _DaySnapPhysics(stride, parent: buildParent(ancestor));

  @override
  Simulation? createBallisticSimulation(
    ScrollMetrics position,
    double velocity,
  ) {
    final extent = stride.value;
    if (extent <= 0 ||
        position.pixels < position.minScrollExtent ||
        position.pixels > position.maxScrollExtent) {
      return super.createBallisticSimulation(position, velocity);
    }
    final tolerance = toleranceFor(position);
    final natural = super.createBallisticSimulation(position, velocity);
    final landing = natural?.x(double.infinity) ?? position.pixels;
    final target = ((landing / extent).round() * extent).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if ((target - position.pixels).abs() < tolerance.distance) {
      return null;
    }
    return ScrollSpringSimulation(
      spring,
      position.pixels,
      target,
      velocity,
      tolerance: tolerance,
    );
  }

  @override
  bool get allowImplicitScrolling => false;
}
