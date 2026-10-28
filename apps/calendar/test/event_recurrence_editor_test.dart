import 'package:calendar_app/editor.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'weekly editor intent persists and expands while custom rules survive title edits',
    (tester) async {
      final repository = LocalCalendarRepository(CalendarDatabase.memory());
      addTearDown(repository.close);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ItemEditor(
              start: DateTime.utc(2026, 10, 26, 9),
              task: false,
              zone: 'UTC',
              onSave: repository.save,
            ),
          ),
        ),
      );
      await tester.enterText(
        find.byType(TextFormField).first,
        'Weekly planning',
      );
      await tester.ensureVisible(find.text('Ripetizione'));
      await tester.tap(find.byType(DropdownButtonFormField<String>).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ogni settimana').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.widgetWithText(TextFormField, 'Ogni'));
      await tester.enterText(find.widgetWithText(TextFormField, 'Ogni'), '2');
      await tester.ensureVisible(
        find.text('Termina dopo un numero di occorrenze'),
      );
      await tester.tap(find.text('Termina dopo un numero di occorrenze'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextFormField, 'Occorrenze'),
        '3',
      );
      await tester.ensureVisible(find.text('Salva sul dispositivo'));
      await tester.tap(find.text('Salva sul dispositivo'));
      await tester.pumpAndSettle();
      final saved = (await repository.readItems()).single;
      expect(saved.rrule, 'FREQ=WEEKLY;INTERVAL=2;COUNT=3');
      final rows = RecurrenceEngine(CalendarClock()).expand(
        saved,
        from: DateTime.utc(2026, 10, 26),
        until: DateTime.utc(2026, 12),
        displayZone: 'UTC',
      );
      expect(rows.map((row) => row.start.value), [
        DateTime.utc(2026, 10, 26, 9),
        DateTime.utc(2026, 11, 9, 9),
        DateTime.utc(2026, 11, 23, 9),
      ]);
      final custom = saved.copyWith(rrule: 'FREQ=MONTHLY;BYDAY=MO;BYSETPOS=-1');
      CalendarItem? edited;
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ItemEditor(
              item: custom,
              start: DateTime.utc(2026, 10, 26),
              task: false,
              zone: 'UTC',
              onSave: (item) async {
                edited = item;
              },
            ),
          ),
        ),
      );
      await tester.enterText(
        find.byType(TextFormField).first,
        'Renamed custom series',
      );
      await tester.ensureVisible(find.text('Salva sul dispositivo'));
      await tester.tap(find.text('Salva sul dispositivo'));
      await tester.pumpAndSettle();
      expect(edited!.title, 'Renamed custom series');
      expect(edited!.rrule, custom.rrule);
      expect(edited!.start, custom.start);
      final fixedTask = CalendarItem(
        id: 'fixed-task',
        uid: 'fixed-task@example.test',
        calendarId: 'tasks',
        kind: ItemKind.task,
        title: 'Fixed task',
        start: CalendarTime.date(2026, 10, 26),
        due: CalendarTime.date(2026, 10, 27),
        rrule: 'FREQ=WEEKLY',
      );
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ItemEditor(
              item: fixedTask,
              start: DateTime.utc(2026, 10, 26),
              task: true,
              zone: 'UTC',
              onSave: (item) async {
                edited = item;
              },
            ),
          ),
        ),
      );
      await tester.enterText(
        find.byType(TextFormField).first,
        'Renamed fixed task',
      );
      await tester.ensureVisible(find.text('Salva sul dispositivo'));
      await tester.tap(find.text('Salva sul dispositivo'));
      await tester.pumpAndSettle();
      expect(edited!.estimatedMinutes, isNull);
      expect(edited!.rrule, fixedTask.rrule);
      expect(edited!.due, fixedTask.due);
    },
  );
  testWidgets('a drawn range prefills an event and can become a task', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final saved = <CalendarItem>[];
    Future<void> open() async {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ItemEditor(
              start: DateTime.utc(2026, 10, 26, 9),
              end: DateTime.utc(2026, 10, 26, 10, 30),
              task: false,
              zone: 'UTC',
              calendars: const {'personal': 'Personale', 'work': 'Lavoro'},
              alternateCalendars: const {
                'tasks': 'Attività',
                'personal': 'Personale',
              },
              initialCalendarId: 'work',
              onSave: (item) async => saved.add(item),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
    }

    // Event: title and the keyboard action are enough.
    await open();
    await tester.enterText(find.byType(TextFormField).first, 'Focus');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final event = saved.single;
    expect(event.kind, ItemKind.event);
    expect(event.calendarId, 'work');
    expect(event.start!.value, DateTime.utc(2026, 10, 26, 9));
    expect(event.end!.value, DateTime.utc(2026, 10, 26, 10, 30));

    // Task: the range becomes availability, deadline and estimate.
    await open();
    await tester.tap(find.text('Attività'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField).first, 'Report');
    await tester.ensureVisible(find.text('Salva sul dispositivo'));
    await tester.tap(find.text('Salva sul dispositivo'));
    await tester.pumpAndSettle();
    final task = saved.last;
    expect(task.kind, ItemKind.task);
    // 'work' only accepts events here, so the task calendar is used.
    expect(task.calendarId, 'tasks');
    expect(task.start!.value, DateTime.utc(2026, 10, 26, 9));
    expect(task.due!.value, DateTime.utc(2026, 10, 26, 10, 30));
    expect(task.end, isNull);
    expect(task.estimatedMinutes, 90);
    expect(tester.takeException(), isNull);
  });
}
