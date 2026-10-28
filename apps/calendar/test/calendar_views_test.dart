import 'package:calendar_app/agenda.dart';
import 'package:calendar_app/month.dart';
import 'package:calendar_app/timeline.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_icalendar/calendar_icalendar.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

CalendarItem _event(
  String id, {
  String? rule,
  CalendarTime? start,
  CalendarTime? end,
}) => CalendarItem(
  id: id,
  uid: '$id@example.test',
  calendarId: 'personal',
  kind: ItemKind.event,
  title: id,
  start: start ?? CalendarTime.utc(DateTime.utc(2026, 10, 19, 9)),
  end: end ?? CalendarTime.utc(DateTime.utc(2026, 10, 19, 10)),
  rrule: rule,
);
void main() {
  Future<void> launch(WidgetTester tester, Widget child) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('it'),
        supportedLocales: const [Locale('it')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(body: child),
      ),
    );
    await tester.pumpAndSettle();
  }

  CalendarAgenda agenda(
    List<CalendarItem> items, {
    String zone = 'Europe/Rome',
    void Function(CalendarItem)? onOpen,
  }) => CalendarAgenda(
    items: items,
    date: DateTime.utc(2026, 10, 26),
    zone: zone,
    days: 1,
    onOpen: onOpen ?? (_) {},
  );
  TimelineView timeline(
    List<CalendarItem> items,
    void Function(CalendarItem) onEdit,
  ) => TimelineView(
    date: DateTime.utc(2026, 10, 26),
    days: 3,
    zone: 'Europe/Rome',
    items: items,
    allItems: items,
    onDateChanged: (_) {},
    onCreate: (_) {},
    onEdit: onEdit,
    onDrop: (_, _) {},
    onResize: (_, _) {},
    onComplete: (_) {},
  );

  testWidgets(
    'remote embedded timezone and detached exceptions render in the user IANA zone',
    (tester) async {
      const body =
          'BEGIN:VCALENDAR\r\nVERSION:2.0\r\nBEGIN:VTIMEZONE\r\nTZID:Europe/Rome\r\n'
          'BEGIN:STANDARD\r\nDTSTART:19700101T000000\r\nTZOFFSETFROM:+0500\r\nTZOFFSETTO:+0500\r\nEND:STANDARD\r\nEND:VTIMEZONE\r\n'
          'BEGIN:VEVENT\r\nUID:fixture@example.test\r\nSUMMARY:Remote custom clock\r\n'
          'DTSTART;TZID=Europe/Rome:20261026T090000\r\nDTEND;TZID=Europe/Rome:20261026T100000\r\nEND:VEVENT\r\nEND:VCALENDAR\r\n';
      final p = const IcalendarReader().read(
        body,
        id: 'remote',
        calendarId: 'server',
      );
      await launch(
        tester,
        CalendarAgenda(
          items: [p.master],
          date: DateTime.utc(2026, 10, 26),
          zone: 'Europe/Rome',
          days: 1,
          onOpen: (_) {},
          series: {
            p.master.id: CalendarSeries(master: p.master, clock: p.clock),
          },
        ),
      );
      expect(find.textContaining('05:00'), findsOneWidget);
      expect(find.text('Remote custom clock'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'agenda and selected-day list show weekly occurrences and edit the persisted series',
    (tester) async {
      final series = _event('Weekly occurrence', rule: 'FREQ=WEEKLY;COUNT=3');
      CalendarItem? opened;
      await launch(tester, agenda([series], onOpen: (item) => opened = item));
      expect(find.text(series.title), findsOneWidget);
      // The visible row shows only the time; its accessible label carries the
      // resolved occurrence date.
      expect(find.bySemanticsLabel(RegExp('26/10/2026')), findsOneWidget);
      expect(find.text('10:00'), findsOneWidget);
      await tester.tap(find.text(series.title));
      expect(opened, same(series));
      expect(opened!.start!.value.day, 19);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'selected-day list resolves UTC crossings and task deadlines in the app zone',
    (tester) async {
      final crossing = _event(
        'After midnight',
        start: CalendarTime.utc(DateTime.utc(2026, 10, 25, 23, 30)),
        end: CalendarTime.utc(DateTime.utc(2026, 10, 26, 0, 30)),
      );
      final before = _event(
        'Prior day',
        start: CalendarTime.utc(DateTime.utc(2026, 10, 25, 20)),
        end: CalendarTime.utc(DateTime.utc(2026, 10, 25, 21)),
      );
      final task = CalendarItem(
        id: 'task',
        uid: 'task@example.test',
        calendarId: 'tasks',
        kind: ItemKind.task,
        title: 'Deadline today',
        start: CalendarTime.date(2026, 10, 20),
        due: CalendarTime.date(2026, 10, 26),
        estimatedMinutes: 45,
      );
      await launch(tester, agenda([crossing, before, task]));
      expect(find.text(crossing.title), findsOneWidget);
      expect(find.text(before.title), findsNothing);
      expect(
        find.bySemanticsLabel('Deadline today, Scadenza · 26/10/2026'),
        findsOneWidget,
      );
      expect(find.text('Scade'), findsOneWidget);
      expect(find.textContaining('00:30'), findsOneWidget);
    },
  );
  testWidgets(
    'all-day recurrence is shared by timeline and agenda beyond its master date',
    (tester) async {
      final recurring = _event(
        'Recurring all day',
        start: CalendarTime.date(2026, 10, 19),
        end: CalendarTime.date(2026, 10, 20),
        rule: 'FREQ=WEEKLY;COUNT=3',
      );
      await launch(tester, timeline([recurring], (_) {}));
      expect(find.text(recurring.title), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await launch(tester, agenda([recurring]));
      expect(find.text(recurring.title), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('Tutto il giorno · 26/10/2026')),
        findsOneWidget,
      );
    },
  );
  testWidgets('multiple all-day items can each be opened from the header', (
    tester,
  ) async {
    final first = _event(
      'First all day',
      start: CalendarTime.date(2026, 10, 26),
      end: CalendarTime.date(2026, 10, 27),
    );
    final second = _event(
      'Second all day',
      start: CalendarTime.date(2026, 10, 26),
      end: CalendarTime.date(2026, 10, 27),
    );
    CalendarItem? opened;
    await launch(tester, timeline([first, second], (item) => opened = item));
    await tester.tap(find.text('2 tutto il giorno'));
    await tester.pumpAndSettle();
    expect(find.text(first.title), findsOneWidget);
    expect(find.text(second.title), findsOneWidget);
    await tester.tap(find.text(second.title));
    await tester.pumpAndSettle();
    expect(opened, same(second));
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  });
  testWidgets(
    'unsupported recurrence has a visible warning while valid entries remain accessible',
    (tester) async {
      final good = _event(
        'Valid event',
        start: CalendarTime.utc(DateTime.utc(2026, 10, 26, 9)),
        end: CalendarTime.utc(DateTime.utc(2026, 10, 26, 10)),
      );
      final bad = _event('Unsupported', rule: 'FREQ=YEARLY;BYWEEKNO=-1');
      await launch(tester, agenda([good, bad]));
      expect(find.byKey(const ValueKey('projection-warning')), findsOneWidget);
      expect(find.text(good.title), findsOneWidget);
    },
  );
  testWidgets(
    'month grid marks recurring and multi-day items and swipes by month',
    (tester) async {
      final weekly = _event(
        'Weekly',
        start: CalendarTime.civil(
          DateTime.utc(2026, 10, 5, 9),
          tzid: 'Europe/Rome',
        ),
        end: CalendarTime.civil(
          DateTime.utc(2026, 10, 5, 10),
          tzid: 'Europe/Rome',
        ),
        rule: 'FREQ=WEEKLY;COUNT=3',
      );
      final trip = _event(
        'Trip',
        start: CalendarTime.date(2026, 10, 28),
        end: CalendarTime.date(2026, 10, 31),
      );
      var date = DateTime.utc(2026, 10, 12);
      final changes = <DateTime>[];
      await launch(
        tester,
        StatefulBuilder(
          builder: (context, setState) => MonthView(
            items: [weekly, trip],
            date: date,
            today: DateTime.utc(2026, 10, 27),
            zone: 'Europe/Rome',
            onDateChanged: (value) => setState(() {
              changes.add(value);
              date = value;
            }),
            onOpen: (_) {},
            onCreate: (_) {},
          ),
        ),
      );
      Finder day(int d, {bool marked = true}) => find.bySemanticsLabel(
        RegExp('^\\S+ $d ottobre 2026${marked ? ', con eventi' : r'$'}'),
      );
      // Weekly occurrences on the 5th, 12th and 19th, not the 26th.
      for (final d in [5, 12, 19]) {
        expect(day(d), findsOneWidget, reason: '$d');
      }
      expect(day(26, marked: false), findsOneWidget);
      // DATE end is exclusive: 28, 29, 30 but not 31.
      for (final d in [28, 29, 30]) {
        expect(day(d), findsOneWidget, reason: '$d');
      }
      expect(day(31, marked: false), findsOneWidget);
      // The selected day lists its occurrence below the grid.
      expect(find.text('Weekly'), findsOneWidget);
      await tester.tap(day(29));
      await tester.pumpAndSettle();
      expect(changes.last, DateTime.utc(2026, 10, 29));
      expect(find.text('Trip'), findsOneWidget);
      await tester.fling(day(15, marked: false), const Offset(-300, 0), 1000);
      await tester.pumpAndSettle();
      expect(changes.last, DateTime.utc(2026, 11, 29));
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('timeline flings settle on a whole day column', (tester) async {
    final dates = <DateTime>[];
    Future<void> show(int days) => launch(
      tester,
      TimelineView(
        date: DateTime.utc(2026, 10, 26),
        days: days,
        zone: 'Europe/Rome',
        items: const [],
        allItems: const [],
        onDateChanged: dates.add,
        onCreate: (_) {},
        onEdit: (_) {},
        onDrop: (_, _) {},
        onResize: (_, _) {},
        onComplete: (_) {},
      ),
    );
    await show(3);
    final body = tester.getCenter(find.byType(TimelineView));
    // The second pass keeps the same state with a narrower week column.
    for (final (index, distance) in [
      -70.0,
      -260.0,
      150.0,
      -40.0,
      -90.0,
    ].indexed) {
      if (index == 3) {
        await show(7);
        await tester.pumpAndSettle();
      }
      await tester.flingFrom(body, Offset(distance, 0), 600);
      await tester.pumpAndSettle();
      final first = dates.last;
      final header = find.bySemanticsLabel(
        RegExp('^\\S+ ${first.day} \\S+ ${first.year}\\b'),
      );
      // Every visible day starts on a column boundary after the hour gutter.
      final stride = (((390 - 48) / (index < 3 ? 3 : 7)) * 64).floor() / 64;
      final columns = (tester.getTopLeft(header).dx - 48) / stride;
      expect(columns, closeTo(columns.roundToDouble(), .01));
    }
    expect(dates.toSet().length, greaterThan(1));
    expect(tester.takeException(), isNull);
  });
}
