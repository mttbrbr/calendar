import 'dart:async';
import 'dart:convert';

import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'editor.dart';
import 'accounts/runtime.dart';
import 'accounts/accounts_page.dart';
import 'agenda.dart';
import 'month.dart';
import 'backup.dart';
import 'completion_details.dart';
import 'palette.dart';
import 'civil_datetime.dart';
import 'timeline.dart';
import 'undo.dart';

final runtimeProvider = Provider<CalendarRuntime?>((_) => null);

final repositoryProvider = Provider<LocalCalendarRepository>(
  (ref) => throw StateError('Repository not configured'),
);
final itemsProvider = StreamProvider<List<CalendarItem>>(
  (ref) => ref.watch(repositoryProvider).watchItems(),
);
final initialPreferencesProvider = Provider<Map<String, String>>(
  (_) => const {},
);
final backupDocumentsProvider = Provider<BackupDocuments>(
  (_) => const NativeBackupDocuments(),
);

class CalendarApp extends ConsumerStatefulWidget {
  const CalendarApp({super.key});
  @override
  ConsumerState<CalendarApp> createState() => _CalendarAppState();
}

class _CalendarAppState extends ConsumerState<CalendarApp> {
  ThemeMode _mode = ThemeMode.system;
  late Map<String, String> _preferences;
  int _generation = 0;
  @override
  void initState() {
    super.initState();
    _preferences = ref.read(initialPreferencesProvider);
    final stored = _preferences['appearance.theme'];
    _mode =
        ThemeMode.values.where((v) => v.name == stored).firstOrNull ??
        ThemeMode.system;
  }

  Future<void> _restored() async {
    final preferences = await ref.read(repositoryProvider).readPreferences();
    if (mounted) {
      setState(() {
        _preferences = preferences;
        _mode =
            ThemeMode.values
                .where((v) => v.name == preferences['appearance.theme'])
                .firstOrNull ??
            ThemeMode.system;
        _generation++;
      });
    }
  }

  Future<void> _toggleTheme() async {
    final next = _mode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    await ref
        .read(repositoryProvider)
        .writePreference('appearance.theme', next.name);
    if (mounted) setState(() => _mode = next);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Calendar',
    debugShowCheckedModeBanner: false,
    locale: const Locale('en', 'GB'),
    supportedLocales: const [Locale('en', 'GB'), Locale('it')],
    localizationsDelegates: GlobalMaterialLocalizations.delegates,
    themeMode: _mode,
    theme: calendarTheme(Brightness.light),
    darkTheme: calendarTheme(Brightness.dark),
    home: ProviderScope(
      overrides: [initialPreferencesProvider.overrideWithValue(_preferences)],
      child: CalendarHome(
        key: ValueKey(_generation),
        onTheme: _toggleTheme,
        onRestored: _restored,
      ),
    ),
  );
}

class CalendarHome extends ConsumerStatefulWidget {
  const CalendarHome({
    required this.onTheme,
    required this.onRestored,
    super.key,
  });
  final Future<void> Function() onTheme;
  final Future<void> Function() onRestored;
  @override
  ConsumerState<CalendarHome> createState() => _CalendarHomeState();
}

class _CalendarHomeState extends ConsumerState<CalendarHome>
    with WidgetsBindingObserver {
  late final CalendarRuntime? _runtime;
  Map<String, CalendarSeries> get _series =>
      _runtime?.documents.series ?? const {};
  final Set<String> _hiddenRemote = {};
  Map<String, String> get _names => {
    ...calendarNames,
    for (final c in _runtime?.documents.collections ?? <StoredCollection>[])
      c.id: c.name.isEmpty ? 'CalDAV calendar' : c.name,
  };
  bool _isVisible(String id) => calendarNames.containsKey(id)
      ? _visible.contains(id)
      : !_hiddenRemote.contains(id);
  void _syncChanged() {
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) =>
      _runtime?.foreground(state == AppLifecycleState.resumed);
  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _runtime?.removeListener(_syncChanged);
    super.dispose();
  }

  void _accounts() {
    final runtime = _runtime;
    if (runtime == null) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(builder: (_) => AccountsPage(runtime: runtime)),
    );
  }

  DateTime _date = civilDay(DateTime.now());
  int _tab = 0, _days = 3;
  String _view = '3 days';
  String _zone = 'Europe/Rome';
  final Set<String> _visible = {...calendarNames.keys};
  final _clock = CalendarClock();

  @override
  void initState() {
    super.initState();
    _runtime = ref.read(runtimeProvider);
    WidgetsBinding.instance.addObserver(this);
    _runtime?.addListener(_syncChanged);
    _runtime?.foreground(true);
    final stored = ref.read(initialPreferencesProvider);
    try {
      final hidden = jsonDecode(stored['calendar.hidden_remote'] ?? '[]');
      if (hidden is List) _hiddenRemote.addAll(hidden.whereType<String>());
    } on FormatException {
      /* Keep defaults for malformed preferences. */
    }
    final zone = stored['calendar.zone'];
    if (_zones.contains(zone)) {
      _zone = zone!;
    }
    _date = civilDay(_clock.display(CalendarTime.utc(DateTime.now()), _zone));
    // Earlier builds stored the Italian label of the view.
    final storedView = stored['calendar.view'];
    final view =
        const {
          'Giorno': 'Day',
          '3 giorni': '3 days',
          'Settimana': 'Week',
          'Mese': 'Month',
        }[storedView] ??
        storedView;
    if (const ['Day', '3 days', 'Week', 'Month', 'Agenda'].contains(view)) {
      _view = view!;
      _days = view == 'Day'
          ? 1
          : view == 'Week'
          ? 7
          : 3;
    }
    final raw = stored['calendar.visible'];
    if (raw != null) {
      try {
        final decoded = jsonDecode(raw);
        if (decoded is List &&
            decoded.every((e) => e is String && calendarNames.containsKey(e))) {
          _visible
            ..clear()
            ..addAll(decoded.cast<String>());
        }
      } on FormatException {
        /* Preserve the archive even if a preference is malformed. */
      }
    }
  }

  void _movePeriod(int direction) {
    DateTime next;
    if (_view == 'Month') {
      final month = DateTime.utc(_date.year, _date.month + direction);
      final day = _date.day.clamp(
        1,
        DateUtils.getDaysInMonth(month.year, month.month),
      );
      next = DateTime.utc(month.year, month.month, day);
    } else {
      next = DateTime.utc(
        _date.year,
        _date.month,
        _date.day + direction * (_view == 'Agenda' ? 31 : _days),
      );
    }
    final first = DateTime.utc(2000), last = DateTime.utc(2099, 12, 31);
    setState(
      () => _date = next.isBefore(first)
          ? first
          : next.isAfter(last)
          ? last
          : next,
    );
  }

  Future<void> _perform(Future<void> Function() action) async {
    try {
      await action();
    } on RevisionConflict {
      if (mounted) {
        _message('The item has changed. Reopen it to update your edit.');
      }
    } catch (_) {
      if (mounted) {
        _message('Change not saved. The previous data has been kept.');
      }
    }
  }

  void _message(String message) =>
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));

  Future<void> _edit({
    CalendarItem? item,
    DateTime? start,
    DateTime? end,
    bool task = false,
  }) async {
    if (item?.kind == ItemKind.completion) {
      await showModalBottomSheet<void>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        builder: (_) =>
            CompletionDetails(item: item!, zone: _zone, clock: _clock),
      );
      return;
    }
    // Detached occurrences open the persisted series; no detached UID is saved.
    if (item != null && item.id.contains('/exception/')) {
      item = _series[item.id.split('/exception/').first]?.master ?? item;
    }
    final editing = item;
    final remote = _runtime?.documents;
    Map<String, String> calendarsFor(bool task) => {
      if (editing == null || !(remote?.ownsId(editing.id) ?? false))
        ...calendarNames,
      if (editing == null)
        for (final c in remote?.collections ?? <StoredCollection>[])
          if (c.permits(deleting: false, creating: true) &&
              (c.unrestrictedComponents ||
                  c.components.contains(task ? 'VTODO' : 'VEVENT')))
            c.id: '${_names[c.id]} · CalDAV',
      if (editing != null)
        editing.calendarId: _names[editing.calendarId] ?? 'Calendar',
    };
    final calendars = calendarsFor(task);
    final preferred = (await ref
        .read(repositoryProvider)
        .readPreferences())['calendar.default'];
    if (!mounted) return;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (_) => ItemEditor(
        calendars: calendars,
        initialCalendarId: calendars.containsKey(preferred)
            ? preferred
            : calendars.keys
                  .where((id) => !calendarNames.containsKey(id))
                  .firstOrNull,
        clock: editing == null ? null : _series[editing.id]?.clock,
        lockSeriesTime:
            editing != null &&
            ((_series[editing.id]?.rdates.isNotEmpty ?? false) ||
                (_series[editing.id]?.exdates.isNotEmpty ?? false) ||
                (_series[editing.id]?.overrides.isNotEmpty ?? false)),
        remoteCalendars: {
          for (final c in remote?.collections ?? <StoredCollection>[]) c.id,
        },
        item: editing,
        start: start ?? _defaultStart(),
        end: end,
        alternateCalendars: editing == null ? calendarsFor(!task) : null,
        task: editing?.isTask ?? task,
        zone: _zone,
        onSave: (value) async {
          final repository = ref.read(repositoryProvider);
          await repository.save(value, expectedRevision: editing?.revision);
          await repository.writePreference(
            'calendar.default',
            value.calendarId,
          );
        },
        onDelete: editing == null
            ? null
            : () => ref
                  .read(repositoryProvider)
                  .delete(editing.id, expectedRevision: editing.revision),
      ),
    );
  }

  /// The next full hour when today is shown, otherwise 09:00 of that day.
  DateTime _defaultStart() {
    final now = _clock.display(CalendarTime.utc(DateTime.now()), _zone);
    if (civilDay(now) == _date && now.hour < 23) {
      return DateTime.utc(now.year, now.month, now.day, now.hour + 1);
    }
    return _date.add(const Duration(hours: 9));
  }

  /// Offers to revert a timeline move or resize; see [revertMove].
  void _offerUndo(CalendarItem before, CalendarItem after, String message) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context)..hideCurrentSnackBar();
    messenger.showSnackBar(
      SnackBar(
        content: Text(message),
        action: SnackBarAction(
          label: 'Undo',
          onPressed: () => _perform(() async {
            final reverted = await revertMove(
              ref.read(repositoryProvider),
              before: before,
              after: after,
            );
            if (!reverted && mounted) {
              _message('The item changed in the meantime: nothing was undone.');
            }
          }),
        ),
      ),
    );
  }

  Future<void> _resize(CalendarItem item, CalendarTime end) =>
      _perform(() async {
        final after = item.copyWith(end: end);
        await ref
            .read(repositoryProvider)
            .save(after, expectedRevision: item.revision);
        _offerUndo(item, after, 'Duration updated');
      });

  Future<void> _complete(CalendarItem item) => _perform(() async {
    final repository = ref.read(repositoryProvider);
    if (item.rrule != null) {
      _message('Completing fixed occurrences is not available yet.');
      return;
    }
    if (item.completionRepeat != null) {
      final plan = planCompletion(item, DateTime.now().toUtc(), _clock);
      await repository.applyCompletion(
        taskId: item.id,
        expectedCycle: plan.cycle,
        history: plan.history,
        next: plan.next,
      );
    } else {
      await repository.save(
        item.copyWith(
          completedAt: item.isCompleted ? null : DateTime.now().toUtc(),
        ),
        expectedRevision: item.revision,
      );
    }
    if (mounted) {
      _message(
        item.completionRepeat == null
            ? 'Task updated on this device'
            : 'Completed. Next due date calculated.',
      );
    }
  });

  Future<void> _drop(CalendarItem item, DateTime start) => _perform(() async {
    if (item.readOnly) return;
    final repository = ref.read(repositoryProvider);
    if (item.rrule != null) {
      _message('Open the series to choose the occurrence to edit.');
      return;
    }
    if (item.isTask) {
      if (_runtime?.documents.ownsId(item.id) ?? false) {
        _message('Blocks linked to CalDAV tasks are not available yet.');
        return;
      }
      if (item.isCompleted) return;
      final items = await repository.readItems();
      final cycle = item.completionRepeat?.cycle ?? 'single';
      if (items.any(
        (e) =>
            e.kind == ItemKind.block &&
            e.parentUid == item.uid &&
            e.occurrenceKey == cycle &&
            resolveLinkedTask(e, items) == null,
      )) {
        _message(
          'Check or remove the block with an ambiguous link before rescheduling.',
        );
        return;
      }
      final existing = items
          .where(
            (e) =>
                e.kind == ItemKind.block &&
                refersToTask(e, item, items) &&
                e.occurrenceKey == cycle,
          )
          .firstOrNull;
      final id = existing?.id ?? blockIdentity(item);
      final block = CalendarItem(
        id: id,
        uid: existing?.uid ?? '$id@calendar.invalid',
        calendarId: existing?.calendarId ?? item.calendarId,
        kind: ItemKind.block,
        title: item.title,
        start: CalendarTime.civil(start, tzid: _zone),
        end: CalendarTime.civil(
          start.add(Duration(minutes: item.estimatedMinutes ?? 30)),
          tzid: _zone,
        ),
        parentUid: item.uid,
        parentCalendarId: item.calendarId,
        occurrenceKey: cycle,
        revision: existing?.revision ?? 0,
      );
      await repository.scheduleBlock(
        taskId: item.id,
        expectedTaskRevision: item.revision,
        intent: block,
        expectedBlockRevision: existing?.revision,
      );
    } else {
      final resourceClock = _series[item.id]?.clock ?? _clock;
      final duration = resourceClock
          .instant(item.end!, displayZone: _zone)
          .difference(resourceClock.instant(item.start!, displayZone: _zone));
      final nextStart = resourceClock.fromInstant(
        _clock.instant(
          CalendarTime.civil(start, tzid: _zone),
          displayZone: _zone,
        ),
        item.start!,
        _zone,
      );
      final after = item.copyWith(
        start: nextStart,
        end: resourceClock.fromInstant(
          resourceClock.instant(nextStart, displayZone: _zone).add(duration),
          item.end!,
          _zone,
        ),
      );
      await repository.save(after, expectedRevision: item.revision);
      _offerUndo(item, after, 'Event moved');
    }
    unawaited(HapticFeedback.selectionClick());
  });

  Future<void> _toggleCalendar(String id, bool selected) => _perform(() async {
    final isLocal = calendarNames.containsKey(id);
    final next = {...(isLocal ? _visible : _hiddenRemote)};
    (isLocal ? selected : !selected) ? next.add(id) : next.remove(id);
    await ref
        .read(repositoryProvider)
        .writePreference(
          isLocal ? 'calendar.visible' : 'calendar.hidden_remote',
          jsonEncode(next.toList()..sort()),
        );
    if (mounted) {
      setState(() {
        (isLocal ? _visible : _hiddenRemote)
          ..clear()
          ..addAll(next);
      });
    }
  });

  void _calendars() => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => StatefulBuilder(
      builder: (context, refresh) {
        final scheme = Theme.of(context).colorScheme;
        Widget calendar(MapEntry<String, String> entry) => CheckboxListTile(
          contentPadding: const EdgeInsets.symmetric(horizontal: 20),
          controlAffinity: ListTileControlAffinity.trailing,
          checkboxShape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(5),
          ),
          activeColor: calendarColor(entry.key),
          side: BorderSide(color: calendarColor(entry.key), width: 1.6),
          secondary: Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: calendarColor(entry.key),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          title: Text(entry.value),
          value: _isVisible(entry.key),
          onChanged: (selected) async {
            await _toggleCalendar(entry.key, selected!);
            if (context.mounted) refresh(() {});
          },
        );
        final remote = _names.entries
            .where((e) => !calendarNames.containsKey(e.key))
            .toList();
        return ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(context).height * .85,
          ),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.only(bottom: 24),
            children: [
              const _Grabber(),
              const Padding(
                padding: EdgeInsets.fromLTRB(20, 8, 20, 4),
                child: Text(
                  'Your calendars',
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.5,
                  ),
                ),
              ),
              const _SectionLabel('On this device'),
              for (final entry in calendarNames.entries) calendar(entry),
              if (remote.isNotEmpty) ...[
                const _SectionLabel('CalDAV servers'),
                for (final entry in remote) calendar(entry),
              ],
              const _SectionLabel('Settings'),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                leading: const Icon(Icons.cloud_outlined),
                title: const Text('CalDAV accounts'),
                subtitle: Text(
                  _runtime == null || _runtime.configured.isEmpty
                      ? 'Connect Baïkal or another server'
                      : _runtime.label,
                ),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  Navigator.pop(context);
                  _accounts();
                },
              ),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                leading: const Icon(Icons.public),
                title: const Text('Time zone'),
                subtitle: Text(_zone.replaceAll('_', ' ')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  final value = await showDialog<String>(
                    context: context,
                    builder: (context) => SimpleDialog(
                      title: const Text('Time zone'),
                      children: [
                        RadioGroup<String>(
                          groupValue: _zone,
                          onChanged: (value) => Navigator.pop(context, value),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              for (final zone in _zones)
                                RadioListTile<String>(
                                  value: zone,
                                  title: Text(zone.replaceAll('_', ' ')),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                  if (value == null || value == _zone) return;
                  await _perform(() async {
                    await ref
                        .read(repositoryProvider)
                        .writePreference('calendar.zone', value);
                    if (mounted) setState(() => _zone = value);
                  });
                  if (context.mounted) refresh(() {});
                },
              ),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                leading: Icon(
                  Theme.of(context).brightness == Brightness.dark
                      ? Icons.light_mode_outlined
                      : Icons.dark_mode_outlined,
                ),
                title: const Text('Change theme'),
                onTap: () => _perform(widget.onTheme),
              ),
              ListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 20),
                leading: const Icon(Icons.inventory_2_outlined),
                title: const Text('Backup and restore'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () {
                  final repository = ref.read(repositoryProvider);
                  final documents = ref.read(backupDocumentsProvider);
                  final restored = widget.onRestored;
                  final navigator = Navigator.of(this.context);
                  Navigator.pop(context);
                  navigator.push(
                    MaterialPageRoute<void>(
                      builder: (_) => BackupPage(
                        repository: repository,
                        documents: documents,
                        onRestored: restored,
                      ),
                    ),
                  );
                },
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Text(
                  'Works offline too: changes are saved on the device and sent to the server as soon as possible.',
                  style: TextStyle(
                    fontSize: 12,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    ),
  );

  Future<void> _demo() => _perform(() async {
    final repo = ref.read(repositoryProvider);
    if ((await repo.readItems()).isNotEmpty) return;
    final today = civilDay(
      _clock.display(CalendarTime.utc(DateTime.now()), _zone),
    );
    for (final entry in [
      (
        title: 'A space for your ideas',
        day: 0,
        hour: 9,
        minutes: 60,
        calendar: 'personal',
      ),
      (title: 'Focus time', day: 0, hour: 11, minutes: 90, calendar: 'work'),
      (
        title: 'Lunch with Giulia',
        day: 1,
        hour: 13,
        minutes: 60,
        calendar: 'personal',
      ),
      (
        title: 'Review the project',
        day: 2,
        hour: 10,
        minutes: 45,
        calendar: 'work',
      ),
    ]) {
      final id = newId();
      final start = DateTime.utc(
        today.year,
        today.month,
        today.day + entry.day,
        entry.hour,
      );
      await repo.save(
        CalendarItem(
          id: id,
          uid: '$id@calendar.invalid',
          calendarId: entry.calendar,
          kind: ItemKind.event,
          title: entry.title,
          start: CalendarTime.civil(start, tzid: _zone),
          end: CalendarTime.civil(
            start.add(Duration(minutes: entry.minutes)),
            tzid: _zone,
          ),
        ),
      );
    }
    final id = newId();
    await repo.save(
      CalendarItem(
        id: id,
        uid: '$id@calendar.invalid',
        calendarId: 'tasks',
        kind: ItemKind.task,
        title: 'Prepare the presentation',
        estimatedMinutes: 45,
      ),
    );
  });

  DateTime get _today =>
      civilDay(_clock.display(CalendarTime.utc(DateTime.now()), _zone));

  Future<void> _setView(String value) => _perform(() async {
    await ref.read(repositoryProvider).writePreference('calendar.view', value);
    if (!mounted) return;
    setState(() {
      _view = value;
      _days = value == 'Day'
          ? 1
          : value == 'Week'
          ? 7
          : 3;
    });
  });

  Future<void> _jump() async {
    final day = await showDatePicker(
      context: context,
      initialDate: _date,
      calendarDelegate: CivilCalendarDelegate(today: _today),
      firstDate: DateTime.utc(2000),
      lastDate: DateTime.utc(2099, 12, 31),
    );
    if (day != null && mounted) setState(() => _date = civilDay(day));
  }

  IconData get _syncIcon {
    final runtime = _runtime!;
    if (runtime.errors.isNotEmpty || runtime.conflicts > 0) {
      return Icons.cloud_off_outlined;
    }
    if (runtime.syncing) return Icons.cloud_sync_outlined;
    if (runtime.configured.isEmpty) return Icons.cloud_outlined;
    return runtime.pending > 0
        ? Icons.cloud_upload_outlined
        : Icons.cloud_done_outlined;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(itemsProvider);
    final allItems = state.asData?.value ?? const <CalendarItem>[];
    final items = allItems.where((e) => _isVisible(e.calendarId)).toList();
    final scheme = Theme.of(context).colorScheme;
    final localizations = MaterialLocalizations.of(context);
    final runtime = _runtime;
    final status = runtime == null || runtime.configured.isEmpty
        ? null
        : runtime.label;
    final title = _tab == 0 ? localizations.formatMonthYear(_date) : 'Tasks';
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: status == null ? 60 : 68,
        titleSpacing: 20,
        title: Semantics(
          button: _tab == 0,
          child: GestureDetector(
            onTap: _tab == 0 ? _jump : null,
            behavior: HitTestBehavior.opaque,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  title.substring(0, 1).toUpperCase() + title.substring(1),
                  style: const TextStyle(
                    fontSize: 24,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.8,
                  ),
                ),
                if (status != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      status,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        color:
                            runtime!.errors.isNotEmpty || runtime.conflicts > 0
                            ? scheme.error
                            : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          if (runtime != null)
            IconButton(
              tooltip: runtime.configured.isEmpty
                  ? 'Connect CalDAV'
                  : 'Accounts and sync',
              onPressed: _accounts,
              icon: Icon(_syncIcon),
            ),
          IconButton(
            tooltip: 'Search',
            onPressed: () => showSearch<void>(
              context: context,
              delegate: ItemSearch(
                ref.read(repositoryProvider),
                (item) => _edit(item: item),
                _names,
                (item) => switch (item.isTask ? item.due : item.start) {
                  final CalendarTime time => _label(time, item: item),
                  null => null,
                },
              ),
            ),
            icon: const Icon(Icons.search),
          ),
          IconButton(
            tooltip: 'Calendars and settings',
            onPressed: _calendars,
            icon: const Icon(Icons.tune),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: state.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => const Center(
          child: Text('Storage unavailable. Your data has been kept.'),
        ),
        data: (_) => Column(
          children: [
            if (_tab == 0)
              _Toolbar(
                view: _view,
                onToday: () => setState(() => _date = _today),
                onPrevious: () => _movePeriod(-1),
                onNext: () => _movePeriod(1),
                onView: _setView,
              ),
            Expanded(
              child: AnimatedSwitcher(
                duration: MediaQuery.disableAnimationsOf(context)
                    ? Duration.zero
                    : const Duration(milliseconds: 180),
                child: KeyedSubtree(
                  // Day, three-day and week share one timeline so zoom and
                  // scroll position survive a view change.
                  key: ValueKey(
                    _tab == 1
                        ? 'tasks'
                        : _view == 'Month' || _view == 'Agenda'
                        ? _view
                        : 'timeline',
                  ),
                  child: _tab == 1
                      ? _tasks(items)
                      : _view == 'Agenda'
                      ? _agenda(items)
                      : _view == 'Month'
                      ? _month(items)
                      : TimelineView(
                          series: _series,
                          date: _date,
                          days: _days,
                          zone: _zone,
                          items: items,
                          allItems: allItems,
                          onDateChanged: (date) =>
                              setState(() => _date = civilDay(date)),
                          scrollToNow: true,
                          onCreate: (date) => _edit(start: date),
                          onCreateRange: (start, end) =>
                              _edit(start: start, end: end),
                          onEdit: (item) => _edit(item: item),
                          onDrop: _drop,
                          onComplete: _complete,
                          onResize: _resize,
                        ),
                ),
              ),
            ),
            if (allItems.isEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: TextButton.icon(
                  onPressed: _demo,
                  icon: const Icon(Icons.auto_awesome_outlined, size: 16),
                  label: const Text('Explore with sample data'),
                ),
              ),
          ],
        ),
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: _tab == 1 ? 'New task' : 'New event',
        onPressed: () => _edit(task: _tab == 1),
        child: const Icon(Icons.add, size: 28),
      ),
      bottomNavigationBar: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: scheme.outlineVariant)),
        ),
        child: NavigationBar(
          selectedIndex: _tab,
          labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
          onDestinationSelected: (index) => setState(() => _tab = index),
          destinations: const [
            NavigationDestination(
              icon: Icon(Icons.calendar_today_outlined),
              selectedIcon: Icon(Icons.calendar_today),
              label: 'Calendar',
            ),
            NavigationDestination(
              icon: Icon(Icons.check_circle_outline),
              selectedIcon: Icon(Icons.check_circle),
              label: 'Tasks',
            ),
          ],
        ),
      ),
    );
  }

  Widget _tasks(List<CalendarItem> items) {
    final scheme = Theme.of(context).colorScheme;
    final tasks = items.where((e) => e.isTask).toList()
      ..sort((a, b) {
        final status = (a.isCompleted ? 1 : 0).compareTo(b.isCompleted ? 1 : 0);
        if (status != 0) return status;
        return (a.due?.value ?? DateTime.utc(9999)).compareTo(
          b.due?.value ?? DateTime.utc(9999),
        );
      });
    if (tasks.isEmpty) {
      return const _Empty(
        Icons.check_circle_outline,
        'No tasks',
        'Add a task: you can decide later when to spend time on it.',
      );
    }
    final open = tasks.where((t) => !t.isCompleted).toList();
    final done = tasks.where((t) => t.isCompleted).toList();
    final history = items.where((e) => e.kind == ItemKind.completion).toList();
    Widget row(CalendarItem task) {
      final details = [
        if (task.due != null) 'Due ${_label(task.due!, item: task)}',
        if (task.estimatedMinutes != null) '${task.estimatedMinutes} min',
        if (task.completionRepeat != null) 'Repeats',
      ];
      final color = itemColor(task);
      // Swiping right completes (or reopens) without opening the task.
      return Dismissible(
        key: ValueKey('task-row-${task.id}'),
        direction: task.readOnly
            ? DismissDirection.none
            : DismissDirection.startToEnd,
        dismissThresholds: const {DismissDirection.startToEnd: .3},
        confirmDismiss: (_) async {
          unawaited(HapticFeedback.selectionClick());
          await _complete(task);
          return false;
        },
        background: Container(
          alignment: AlignmentDirectional.centerStart,
          padding: const EdgeInsetsDirectional.only(start: 20),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                task.isCompleted ? Icons.undo : Icons.check,
                color: Colors.white,
              ),
              const SizedBox(width: 8),
              Text(
                task.isCompleted ? 'Reopen' : 'Complete',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
        child: InkWell(
          onTap: () => _edit(item: task),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 4, 4),
            child: Row(
              children: [
                Checkbox(
                  value: task.isCompleted,
                  activeColor: itemColor(task),
                  side: BorderSide(color: itemColor(task), width: 1.6),
                  onChanged: task.readOnly ? null : (_) => _complete(task),
                ),
                const SizedBox(width: 4),
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          task.title,
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w500,
                            color: task.isCompleted
                                ? scheme.onSurfaceVariant
                                : null,
                            decoration: task.isCompleted
                                ? TextDecoration.lineThrough
                                : null,
                          ),
                        ),
                        if (details.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Text(
                              details.join('  ·  '),
                              style: TextStyle(
                                fontSize: 13,
                                color: scheme.onSurfaceVariant,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'Task actions',
                  icon: Icon(Icons.more_horiz, color: scheme.onSurfaceVariant),
                  onSelected: (value) {
                    if (value == 'edit') {
                      unawaited(_edit(item: task));
                    }
                    if (value == 'plan') {
                      unawaited(_pickBlock(task));
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(value: 'edit', child: Text('Edit')),
                    if (!task.isCompleted)
                      const PopupMenuItem(
                        value: 'plan',
                        child: Text('Schedule on the timeline'),
                      ),
                  ],
                ),
              ],
            ),
          ),
        ),
      );
    }

    return ListView(
      padding: const EdgeInsets.fromLTRB(8, 4, 8, 112),
      children: [
        for (final task in open) row(task),
        if (done.isNotEmpty) ...[
          _SectionLabel('Completed · ${done.length}'),
          for (final task in done) row(task),
        ],
        if (history.isNotEmpty) ...[
          const _SectionLabel('History'),
          for (final item in history)
            ListTile(
              leading: const Icon(Icons.task_alt, size: 20),
              title: Text(item.title),
              subtitle: Text(
                MaterialLocalizations.of(context).formatMediumDate(
                  _clock.display(CalendarTime.utc(item.completedAt!), _zone),
                ),
              ),
              onTap: () => _edit(item: item),
            ),
        ],
      ],
    );
  }

  Future<void> _pickBlock(CalendarItem task) async {
    final day = await showDatePicker(
      context: context,
      initialDate: _date,
      calendarDelegate: CivilCalendarDelegate(
        today: _clock.display(CalendarTime.utc(DateTime.now()), _zone),
      ),
      firstDate: DateTime.utc(2000),
      lastDate: DateTime.utc(2099, 12, 31),
    );
    if (day == null || !mounted) return;
    final time = await showTimePicker(
      context: context,
      initialTime: const TimeOfDay(hour: 9, minute: 0),
    );
    if (time == null || !mounted) return;
    await _drop(
      task,
      DateTime.utc(day.year, day.month, day.day, time.hour, time.minute),
    );
    if (mounted) {
      setState(() {
        _date = civilDay(day);
        _tab = 0;
        _view = '3 days';
        _days = 3;
      });
    }
  }

  String _label(CalendarTime time, {CalendarItem? item}) {
    final clock = _series[item?.id]?.clock ?? _clock;
    final value = time.kind == TemporalKind.date
        ? time.value
        : displayCalendarTime(time, _zone, clock);
    return '${value.day}/${value.month}${time.kind == TemporalKind.date ? '' : ' ${value.hour.toString().padLeft(2, '0')}:${value.minute.toString().padLeft(2, '0')}'}';
  }

  Widget _agenda(List<CalendarItem> items) => CalendarAgenda(
    series: _series,
    items: items,
    date: _date,
    zone: _zone,
    onOpen: (item) => _edit(item: item),
  );

  Widget _month(List<CalendarItem> items) => MonthView(
    series: _series,
    items: items,
    date: _date,
    today: _today,
    zone: _zone,
    onDateChanged: (date) => setState(() => _date = civilDay(date)),
    onCreate: (date) => _edit(start: date.add(const Duration(hours: 9))),
    onOpen: (item) => _edit(item: item),
  );
}

class _Toolbar extends StatelessWidget {
  const _Toolbar({
    required this.view,
    required this.onToday,
    required this.onPrevious,
    required this.onNext,
    required this.onView,
  });
  final String view;
  final VoidCallback onToday, onPrevious, onNext;
  final ValueChanged<String> onView;
  static const views = ['Day', '3 days', 'Week', 'Month', 'Agenda'];
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Row(
        children: [
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: PopupMenuButton<String>(
                key: const ValueKey('view-switcher'),
                tooltip: 'Change view',
                initialValue: view,
                position: PopupMenuPosition.under,
                onSelected: onView,
                itemBuilder: (_) => [
                  for (final value in views)
                    PopupMenuItem(value: value, child: Text(value)),
                ],
                child: Container(
                  constraints: const BoxConstraints(minHeight: 36),
                  padding: const EdgeInsets.only(left: 14, right: 8),
                  decoration: BoxDecoration(
                    color: scheme.surfaceContainer,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          view,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 2),
                      const Icon(Icons.keyboard_arrow_down, size: 20),
                    ],
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: TextButton(
              onPressed: onToday,
              style: TextButton.styleFrom(
                backgroundColor: scheme.surfaceContainer,
                padding: const EdgeInsets.symmetric(horizontal: 14),
                textStyle: Theme.of(context).textTheme.labelLarge!
                    .copyWith(fontSize: 14, fontWeight: FontWeight.w600),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              child: const Text('Today'),
            ),
          ),
          const SizedBox(width: 4),
          IconButton(
            tooltip: 'Previous period',
            onPressed: onPrevious,
            icon: const Icon(Icons.chevron_left),
          ),
          IconButton(
            tooltip: 'Next period',
            onPressed: onNext,
            icon: const Icon(Icons.chevron_right),
          ),
        ],
      ),
    );
  }
}

const _zones = [
  'Europe/Rome',
  'Europe/London',
  'Europe/Paris',
  'Europe/Berlin',
  'Europe/Madrid',
  'Europe/Athens',
  'UTC',
  'America/New_York',
  'America/Chicago',
  'America/Los_Angeles',
  'America/Sao_Paulo',
  'Asia/Dubai',
  'Asia/Kolkata',
  'Asia/Tokyo',
  'Australia/Sydney',
];

class _Grabber extends StatelessWidget {
  const _Grabber();
  @override
  Widget build(BuildContext context) => Center(
    child: Container(
      width: 36,
      height: 4,
      margin: const EdgeInsets.symmetric(vertical: 12),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.outlineVariant,
        borderRadius: BorderRadius.circular(4),
      ),
    ),
  );
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 24, 16, 6),
    child: Text(
      text.toUpperCase(),
      style: TextStyle(
        fontSize: 11,
        fontWeight: FontWeight.w600,
        letterSpacing: 1.1,
        color: Theme.of(context).colorScheme.onSurfaceVariant,
      ),
    ),
  );
}

class _Empty extends StatelessWidget {
  const _Empty(this.icon, this.title, this.subtitle);
  final IconData icon;
  final String title, subtitle;
  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 32, color: scheme.onSurfaceVariant),
            const SizedBox(height: 16),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: TextStyle(color: scheme.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }
}

class ItemSearch extends SearchDelegate<void> {
  ItemSearch(
    this.repository,
    this.onOpen, [
    this.names = calendarNames,
    this.when,
  ]) : super(searchFieldLabel: 'Events, tasks, places');
  final LocalCalendarRepository repository;
  final Future<void> Function(CalendarItem) onOpen;
  final Map<String, String> names;

  /// Short date label of a result, resolved in the app zone.
  final String? Function(CalendarItem)? when;
  @override
  List<Widget> buildActions(BuildContext context) => [
    IconButton(
      tooltip: 'Clear search',
      onPressed: () => query = '',
      icon: const Icon(Icons.close),
    ),
  ];
  @override
  Widget buildLeading(BuildContext context) =>
      BackButton(onPressed: () => close(context, null));
  @override
  Widget buildResults(BuildContext context) => buildSuggestions(context);
  @override
  Widget buildSuggestions(BuildContext context) =>
      FutureBuilder<List<CalendarItem>>(
        future: repository.search(query),
        builder: (context, state) {
          if (state.hasError) {
            return const Center(child: Text('Search unavailable.'));
          }
          if (!state.hasData) {
            return const Center(child: CircularProgressIndicator());
          }
          final items = state.data!
              .where((e) => e.kind != ItemKind.completion)
              .toList();
          if (items.isEmpty) {
            return const Center(child: Text('No results on this device'));
          }
          return ListView(
            children: [
              for (final item in items)
                ListTile(
                  leading: Icon(
                    item.isTask
                        ? Icons.check_circle_outline
                        : Icons.event_outlined,
                    color: itemColor(item),
                  ),
                  title: Text(item.title),
                  subtitle: Text(
                    [
                      ?when?.call(item),
                      item.location.isEmpty
                          ? names[item.calendarId] ?? ''
                          : item.location,
                    ].where((part) => part.isNotEmpty).join(' · '),
                  ),
                  onTap: () {
                    close(context, null);
                    unawaited(onOpen(item));
                  },
                ),
            ],
          );
        },
      );
}
