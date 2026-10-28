import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'palette.dart';
import 'civil_datetime.dart';

class ItemEditor extends StatefulWidget {
  const ItemEditor({
    required this.start,
    required this.task,
    required this.zone,
    required this.onSave,
    this.onDelete,
    this.item,
    this.calendars = calendarNames,
    this.initialCalendarId,
    this.clock,
    this.lockSeriesTime = false,
    this.remoteCalendars = const {},
    this.end,
    this.alternateCalendars,
    super.key,
  });
  final CalendarItem? item;
  final Map<String, String> calendars;
  final String? initialCalendarId;
  final CalendarClock? clock;
  final bool lockSeriesTime;
  final Set<String> remoteCalendars;
  final DateTime start;

  /// Prefilled end of a new event, e.g. from a range drawn on the timeline.
  final DateTime? end;
  final bool task;

  /// Calendars for the other kind. When set for a new item, the editor offers
  /// an event/task switch.
  final Map<String, String>? alternateCalendars;
  final String zone;
  final Future<void> Function(CalendarItem) onSave;
  final Future<void> Function()? onDelete;
  @override
  State<ItemEditor> createState() => _ItemEditorState();
}

class _ItemEditorState extends State<ItemEditor> {
  final _form = GlobalKey<FormState>();
  late final TextEditingController _title,
      _description,
      _location,
      _estimate,
      _interval,
      _eventInterval,
      _eventCount;
  late DateTime _start, _end, _due;
  late String _calendar;
  late bool _allDay, _hasDue, _hasStart;
  late String _repeat;
  late String _eventFrequency;
  late bool _eventHasCount;
  bool _eventRecurrenceChanged = false;
  bool _busy = false;
  String? _error;
  late final _clock = widget.clock ?? CalendarClock();
  late bool _task = widget.task;
  Map<String, String> get _calendars =>
      _task == widget.task ? widget.calendars : widget.alternateCalendars!;
  bool get _canSwitchKind =>
      widget.item == null && widget.alternateCalendars != null;

  void _setKind(bool task) => setState(() {
    _task = task;
    final calendars = _calendars;
    if (!calendars.containsKey(_calendar)) {
      _calendar =
          calendars.keys
              .where((id) => !calendarNames.containsKey(id))
              .firstOrNull ??
          (task ? 'tasks' : 'personal');
      if (!calendars.containsKey(_calendar)) _calendar = calendars.keys.first;
    }
    if (widget.remoteCalendars.contains(_calendar)) _repeat = 'none';
  });

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    DateTime display(CalendarTime? value, DateTime fallback) => value == null
        ? fallback
        : value.kind == TemporalKind.date
        ? value.value
        : displayCalendarTime(value, widget.zone, _clock);
    _start = civilFields(display(item?.start, widget.start));
    final range = item == null ? widget.end : null;
    _end = civilFields(
      display(item?.end, range ?? _start.add(const Duration(minutes: 30))),
    );
    // A drawn range becomes availability and deadline if switched to a task.
    _due = display(
      item?.due,
      range ?? DateTime.utc(_start.year, _start.month, _start.day, 18),
    );
    _title = TextEditingController(text: item?.title ?? '');
    _description = TextEditingController(text: item?.description ?? '');
    _location = TextEditingController(text: item?.location ?? '');
    _estimate = TextEditingController(
      text:
          (item?.estimatedMinutes ??
                  (range == null ? 45 : range.difference(_start).inMinutes))
              .toString(),
    );
    _interval = TextEditingController(
      text: (item?.completionRepeat?.interval ?? 7).toString(),
    );
    _calendar =
        item?.calendarId ??
        widget.initialCalendarId ??
        (_task ? 'tasks' : 'personal');
    _allDay = item?.isAllDay ?? false;
    if (_allDay && item?.end != null) {
      _end = _end.subtract(const Duration(days: 1));
    }
    _hasDue = item?.due != null || range != null;
    _hasStart = item?.start != null || range != null;
    _repeat = item?.completionRepeat?.basis.name ?? 'none';
    final eventRule = item?.rrule == null
        ? null
        : SimpleEventRecurrence.tryParse(item!.rrule!);
    _eventFrequency =
        eventRule?.frequency.name ?? (item?.rrule == null ? 'none' : 'custom');
    _eventHasCount = eventRule?.count != null;
    _eventInterval = TextEditingController(
      text: (eventRule?.interval ?? 1).toString(),
    );
    _eventCount = TextEditingController(
      text: (eventRule?.count ?? 10).toString(),
    );
  }

  @override
  void dispose() {
    for (final c in [
      _title,
      _description,
      _location,
      _estimate,
      _interval,
      _eventInterval,
      _eventCount,
    ]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pick(DateTime current, void Function(DateTime) changed) async {
    final day = await showDatePicker(
      context: context,
      initialDate: current,
      calendarDelegate: CivilCalendarDelegate(
        today: _clock.display(CalendarTime.utc(DateTime.now()), widget.zone),
      ),
      firstDate: DateTime.utc(2000),
      lastDate: DateTime.utc(2099, 12, 31),
    );
    if (day == null || !mounted) return;
    TimeOfDay? time;
    if (!_allDay || _task) {
      time = await showTimePicker(
        context: context,
        initialTime: TimeOfDay.fromDateTime(current),
      );
      if (time == null || !mounted) return;
    }
    setState(
      () => changed(
        DateTime.utc(
          day.year,
          day.month,
          day.day,
          time?.hour ?? 0,
          time?.minute ?? 0,
        ),
      ),
    );
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final old = widget.item;
      CalendarTime time(DateTime value, CalendarTime? template) {
        if ((_allDay && !_task) ||
            (_task && template?.kind == TemporalKind.date)) {
          return CalendarTime.date(value.year, value.month, value.day);
        }
        if (template != null && template.kind != TemporalKind.date) {
          return _clock.fromInstant(
            CalendarClock().instant(
              CalendarTime.civil(value, tzid: widget.zone),
              displayZone: widget.zone,
            ),
            template,
            widget.zone,
          );
        }
        return CalendarTime.civil(value, tzid: widget.zone);
      }

      CalendarTime? start = _task
          ? (_hasStart ? time(_start, old?.start) : null)
          : time(_start, old?.start);
      CalendarTime? end = _task ? null : time(_end, old?.end);
      if (_allDay && !_task) {
        final last = DateTime.utc(_end.year, _end.month, _end.day);
        final exclusive = DateTime.utc(last.year, last.month, last.day + 1);
        end = CalendarTime.date(exclusive.year, exclusive.month, exclusive.day);
      }
      final due = old?.rrule != null
          ? old?.due
          : _task && _hasDue
          ? time(_due, old?.due)
          : null;
      final repeat = _repeat == 'none'
          ? null
          : CompletionRepeat(
              interval: int.parse(_interval.text),
              basis: RepeatBasis.values.byName(_repeat),
              tzid: old?.completionRepeat?.tzid ?? widget.zone,
              cycle: old?.completionRepeat?.cycle ?? newId(),
            );
      if (old?.rrule != null) {
        start = old!.start;
        end = old.end;
      }
      final id = old?.id ?? newId();
      final eventRule = _task || !_eventRecurrenceChanged
          ? old?.rrule
          : _eventFrequency == 'none'
          ? null
          : SimpleEventRecurrence(
              frequency: SimpleRecurrenceFrequency.values.byName(
                _eventFrequency,
              ),
              interval: int.parse(_eventInterval.text),
              count: _eventHasCount ? int.parse(_eventCount.text) : null,
            ).toRRule();
      final item = CalendarItem(
        id: id,
        uid: old?.uid ?? '$id@calendar.invalid',
        calendarId: _calendar,
        kind: old?.kind ?? (_task ? ItemKind.task : ItemKind.event),
        title: _title.text.trim(),
        description: _description.text,
        location: _location.text,
        start: start,
        end: end,
        due: due,
        estimatedMinutes: _task
            ? old?.rrule != null
                  ? old?.estimatedMinutes
                  : int.parse(_estimate.text)
            : old?.estimatedMinutes,
        completedAt: old?.completedAt,
        priority: old?.priority ?? 0,
        rrule: eventRule,
        completionRepeat: repeat,
        parentUid: old?.parentUid,
        parentCalendarId: old?.parentCalendarId,
        occurrenceKey: old?.occurrenceKey,
        revision: old?.revision ?? 0,
        readOnly: old?.readOnly ?? false,
      );
      await widget.onSave(item);
      if (mounted) Navigator.pop(context);
    } on RevisionConflict {
      if (mounted) {
        setState(
          () => _error = 'L’elemento è cambiato. Chiudi e riapri l’editor.',
        );
      }
    } on ArgumentError {
      if (mounted) {
        setState(
          () => _error = 'Controlla gli orari: la fine o scadenza deve essere successiva all’inizio.',
        );
      }
    } catch (_) {
      if (mounted) {
        setState(
          () => _error =
              'Salvataggio non riuscito. Le modifiche restano nell’editor.',
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _delete() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Eliminare questo elemento?'),
        content: const Text('L’elemento sarà rimosso dall’archivio locale.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annulla'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Elimina'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() => _busy = true);
    try {
      await widget.onDelete!();
      if (mounted) Navigator.pop(context);
    } catch (_) {
      if (mounted) {
        setState(() {
          _busy = false;
          _error = 'Eliminazione non riuscita. Se l’attività è pianificata, rimuovi prima il blocco.';
        });
      }
    }
  }

  String _dateLabel(DateTime date) =>
      '${MaterialLocalizations.of(context).formatMediumDate(date)}'
      '${_allDay && !_task ? '' : ' · ${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(date), alwaysUse24HourFormat: true)}'}';
  @override
  Widget build(BuildContext context) {
    final readOnly =
        widget.item?.readOnly == true ||
        widget.item?.kind == ItemKind.completion;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .92,
        ),
        child: Form(
          key: _form,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 12, 24, 28),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 20),
                    decoration: BoxDecoration(
                      color: Theme.of(context).colorScheme.outlineVariant,
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                ),
                Row(
                  children: [
                    if (_canSwitchKind)
                      Expanded(
                        child: FittedBox(
                          // Shrinks instead of overflowing with large text.
                          fit: BoxFit.scaleDown,
                          alignment: AlignmentDirectional.centerStart,
                          child: SegmentedButton<bool>(
                            key: const ValueKey('kind-switch'),
                            showSelectedIcon: false,
                            segments: const [
                              ButtonSegment(
                                value: false,
                                label: Text('Evento'),
                              ),
                              ButtonSegment(
                                value: true,
                                label: Text('Attività'),
                              ),
                            ],
                            selected: {_task},
                            onSelectionChanged: _busy
                                ? null
                                : (value) => _setKind(value.single),
                          ),
                        ),
                      )
                    else
                      Expanded(
                        child: Text(
                          widget.item == null
                              ? (_task ? 'Nuova attività' : 'Nuovo evento')
                              : 'Modifica',
                          style: const TextStyle(
                            fontSize: 25,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -.5,
                          ),
                        ),
                      ),
                    IconButton(
                      tooltip: 'Chiudi',
                      onPressed: _busy ? null : () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                TextFormField(
                  controller: _title,
                  readOnly: readOnly,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(labelText: 'Titolo'),
                  autofocus: widget.item == null,
                  textInputAction: widget.item == null
                      ? TextInputAction.done
                      : TextInputAction.next,
                  // Quick create: type the title and confirm from the keyboard.
                  onFieldSubmitted: widget.item == null && !readOnly
                      ? (_) => _save()
                      : null,
                  validator: (value) => value == null || value.trim().isEmpty
                      ? 'Inserisci un titolo'
                      : null,
                ),
                const SizedBox(height: 16),
                DropdownButtonFormField<String>(
                  // Recreated with the kind: the calendar list differs.
                  key: ValueKey('calendar-$_task'),
                  initialValue: _calendar,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Calendario'),
                  items: _calendars.entries
                      .map(
                        (e) => DropdownMenuItem(
                          value: e.key,
                          child: Text(
                            e.value,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: readOnly
                      ? null
                      : (value) => setState(() {
                          _calendar = value!;
                          if (widget.remoteCalendars.contains(_calendar)) {
                            _repeat = 'none';
                          }
                        }),
                ),
                const SizedBox(height: 12),
                if (widget.item?.rrule != null || widget.lockSeriesTime)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      'Regola di ricorrenza conservata. La modifica temporale della serie è ancora in verifica.',
                    ),
                  )
                else if (!_task) ...[
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Tutto il giorno'),
                    value: _allDay,
                    onChanged: readOnly
                        ? null
                        : (value) => setState(() {
                            _allDay = value;
                            if (value) {
                              _end = _start;
                            } else {
                              _end = _start.add(const Duration(minutes: 30));
                            }
                          }),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.schedule),
                    title: const Text('Inizio'),
                    subtitle: Text(_dateLabel(_start)),
                    onTap: readOnly
                        ? null
                        : () => _pick(_start, (value) {
                            final duration = _end.difference(_start);
                            _start = value;
                            _end = value.add(duration);
                          }),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.timelapse),
                    title: Text(_allDay ? 'Ultimo giorno incluso' : 'Fine'),
                    subtitle: Text(_dateLabel(_end)),
                    onTap: readOnly
                        ? null
                        : () => _pick(_end, (value) => _end = value),
                  ),
                ] else ...[
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Scadenza'),
                    value: _hasDue,
                    onChanged: readOnly
                        ? null
                        : (value) => setState(() {
                            _hasDue = value;
                            if (!value) _repeat = 'none';
                          }),
                  ),
                  if (_hasDue)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(_dateLabel(_due)),
                      leading: const Icon(Icons.event_outlined),
                      onTap: readOnly
                          ? null
                          : () => _pick(_due, (value) => _due = value),
                    ),
                  SwitchListTile.adaptive(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Disponibile da'),
                    subtitle: const Text('Non occupa spazio nella timeline'),
                    value: _hasStart,
                    onChanged: readOnly
                        ? null
                        : (value) => setState(() => _hasStart = value),
                  ),
                  if (_hasStart)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(_dateLabel(_start)),
                      leading: const Icon(Icons.flag_outlined),
                      onTap: readOnly
                          ? null
                          : () => _pick(_start, (value) => _start = value),
                    ),
                  const SizedBox(height: 12),
                  TextFormField(
                    controller: _estimate,
                    readOnly: readOnly,
                    keyboardType: TextInputType.number,
                    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                    decoration: const InputDecoration(
                      labelText: 'Durata stimata',
                      suffixText: 'min',
                    ),
                    validator: (value) => (int.tryParse(value ?? '') ?? 0) < 1
                        ? 'Inserisci una durata positiva'
                        : null,
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<String>(
                    key: const ValueKey('task-repeat'),
                    initialValue: _repeat,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: 'Ripetizione dopo completamento',
                    ),
                    items: [
                      for (final (value, label) in const [
                        ('none', 'Non ripetere'),
                        ('calendarDays', 'Giorni di calendario'),
                        ('elapsedHours', 'Ore esatte'),
                      ])
                        DropdownMenuItem(
                          value: value,
                          child: Text(
                            label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged:
                        readOnly ||
                            !_hasDue ||
                            widget.remoteCalendars.contains(_calendar)
                        ? null
                        : (value) => setState(() => _repeat = value!),
                  ),
                  if (_repeat != 'none') ...[
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _interval,
                      readOnly: readOnly,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: InputDecoration(
                        labelText: 'Intervallo',
                        suffixText: _repeat == 'calendarDays'
                            ? 'giorni'
                            : 'ore',
                      ),
                      validator: (value) => (int.tryParse(value ?? '') ?? 0) < 1
                          ? 'Inserisci un intervallo positivo'
                          : null,
                    ),
                  ],
                ],
                if (!_task && widget.item?.kind != ItemKind.block) ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    key: const ValueKey('event-repeat'),
                    initialValue: _eventFrequency,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Ripetizione'),
                    items: const [
                      DropdownMenuItem(
                        value: 'none',
                        child: Text('Non ripetere'),
                      ),
                      DropdownMenuItem(
                        value: 'daily',
                        child: Text('Ogni giorno'),
                      ),
                      DropdownMenuItem(
                        value: 'weekly',
                        child: Text('Ogni settimana'),
                      ),
                      DropdownMenuItem(
                        value: 'weekdays',
                        child: Text(
                          'Dal lunedì al venerdì',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      DropdownMenuItem(
                        value: 'monthly',
                        child: Text('Ogni mese'),
                      ),
                      DropdownMenuItem(
                        value: 'yearly',
                        child: Text('Ogni anno'),
                      ),
                      DropdownMenuItem(
                        value: 'custom',
                        enabled: false,
                        child: Text(
                          'Personalizzata · conservata',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                    ],
                    validator: (_) =>
                        _eventRecurrenceChanged &&
                            _eventFrequency == 'weekdays' &&
                            _start.weekday > 5
                        ? 'Scegli una data iniziale dal lunedì al venerdì'
                        : null,
                    onChanged: readOnly || _eventFrequency == 'custom'
                        ? null
                        : (value) => setState(() {
                            _eventFrequency = value!;
                            _eventRecurrenceChanged = true;
                          }),
                  ),
                  if (_eventFrequency != 'none' &&
                      _eventFrequency != 'custom') ...[
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _eventInterval,
                      readOnly: readOnly,
                      keyboardType: TextInputType.number,
                      inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                      decoration: InputDecoration(
                        labelText: 'Ogni',
                        suffixText: switch (_eventFrequency) {
                          'daily' => 'giorni',
                          'monthly' => 'mesi',
                          'yearly' => 'anni',
                          _ => 'settimane',
                        },
                      ),
                      onChanged: (_) => _eventRecurrenceChanged = true,
                      validator: (value) {
                        final number = int.tryParse(value ?? '');
                        return number == null || number < 1 || number > 999
                            ? 'Scegli un intervallo da 1 a 999'
                            : null;
                      },
                    ),
                    SwitchListTile.adaptive(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Termina dopo un numero di occorrenze'),
                      value: _eventHasCount,
                      onChanged: readOnly
                          ? null
                          : (value) => setState(() {
                              _eventHasCount = value;
                              _eventRecurrenceChanged = true;
                            }),
                    ),
                    if (_eventHasCount)
                      TextFormField(
                        controller: _eventCount,
                        readOnly: readOnly,
                        keyboardType: TextInputType.number,
                        inputFormatters: [
                          FilteringTextInputFormatter.digitsOnly,
                        ],
                        decoration: const InputDecoration(
                          labelText: 'Occorrenze',
                        ),
                        onChanged: (_) => _eventRecurrenceChanged = true,
                        validator: (value) {
                          final number = int.tryParse(value ?? '');
                          return number == null || number < 1 || number > 1000
                              ? 'Scegli da 1 a 1000 occorrenze'
                              : null;
                        },
                      ),
                    if (_eventFrequency == 'monthly' ||
                        _eventFrequency == 'yearly')
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          'Le date che non esistono in un mese o anno vengono saltate.',
                        ),
                      ),
                    if (widget.item?.rrule != null)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text('La modifica si applica all’intera serie.'),
                      ),
                  ],
                ],
                if (!_allDay)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Text(
                      'Fuso: ${widget.zone}',
                      style: TextStyle(
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _location,
                  readOnly: readOnly,
                  decoration: const InputDecoration(
                    labelText: 'Luogo',
                    prefixIcon: Icon(Icons.place_outlined),
                  ),
                ),
                const SizedBox(height: 16),
                TextFormField(
                  controller: _description,
                  readOnly: readOnly,
                  minLines: 2,
                  maxLines: 5,
                  decoration: const InputDecoration(labelText: 'Note'),
                ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      _error!,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ),
                const SizedBox(height: 22),
                FilledButton.icon(
                  onPressed: _busy || readOnly ? null : _save,
                  icon: _busy
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.check),
                  label: const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text('Salva sul dispositivo'),
                  ),
                ),
                if (widget.onDelete != null && !readOnly)
                  TextButton(
                    onPressed: _busy ? null : _delete,
                    child: Text(
                      'Elimina',
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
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
}
