import 'package:calendar_app/civil_datetime.dart';
import 'package:calendar_app/editor.dart';
import 'package:calendar_app/timeline.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('calendar arithmetic retains dates across midnight jumps and skipped device dates', () {
    final delegate = CivilCalendarDelegate(today: DateTime.utc(2011, 12, 30));
    expect(delegate.getDay(2011, 12, 30), DateTime.utc(2011, 12, 30));
    expect(
      delegate.addDaysToDate(DateTime.utc(2011, 12, 29), 1),
      DateTime.utc(2011, 12, 30),
    );
    expect(
      delegate
          .addDaysToDate(DateTime.utc(2026, 3, 29), 1)
          .difference(DateTime.utc(2026, 3, 29))
          .inHours,
      24,
    );
    expect(
      delegate.addMonthsToMonthDate(DateTime.utc(2026, 12, 31), 1),
      DateTime.utc(2027, 1),
    );
  });
  testWidgets('Italian and English text dates use civil Gregorian validation', (
    tester,
  ) async {
    for (final locale in ['it', 'en']) {
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale(locale),
          supportedLocales: const [Locale('it'), Locale('en')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: Builder(
            builder: (context) {
              final localizations = MaterialLocalizations.of(context);
              final delegate = CivilCalendarDelegate(
                today: DateTime.utc(2011, 12, 30),
              );
              final skipped = locale == 'it' ? '30/12/2011' : '12/30/2011';
              expect(
                delegate.parseCompactDate(skipped, localizations),
                DateTime.utc(2011, 12, 30),
              );
              expect(
                delegate.parseCompactDate(
                  locale == 'it' ? '29/02/2024' : '02/29/2024',
                  localizations,
                ),
                DateTime.utc(2024, 2, 29),
              );
              expect(
                delegate.parseCompactDate(
                  locale == 'it' ? '29/02/2023' : '02/29/2023',
                  localizations,
                ),
                isNull,
              );
              expect(
                delegate.parseCompactDate('99/99/2026', localizations),
                isNull,
              );
              expect(
                delegate.parseCompactDate('fixture', localizations),
                isNull,
              );
              return const SizedBox();
            },
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }
  });
  testWidgets('editor retains UTC app fields during a phone-zone spring gap', (
    tester,
  ) async {
    CalendarItem? saved;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ItemEditor(
            start: DateTime.utc(2026, 3, 29, 1, 30),
            task: false,
            zone: 'UTC',
            onSave: (item) async {
              saved = item;
            },
          ),
        ),
      ),
    );
    await tester.enterText(
      find.byType(TextFormField).first,
      'Civil time regression',
    );
    await tester.tap(find.text('Inizio'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.keyboard_outlined));
    await tester.pumpAndSettle();
    final fields = find.descendant(
      of: find.byType(TimePickerDialog),
      matching: find.byType(TextFormField),
    );
    await tester.enterText(fields.at(0), '2');
    await tester.enterText(fields.at(1), '30');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Salva sul dispositivo'));
    await tester.tap(find.text('Salva sul dispositivo'));
    await tester.pumpAndSettle();
    expect(saved!.start!.value, DateTime.utc(2026, 3, 29, 2, 30));
    expect(saved!.end!.value, DateTime.utc(2026, 3, 29, 3));
  });
  testWidgets(
    'timeline creates selected civil fields during a device-zone gap',
    (tester) async {
      DateTime? created;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: TimelineView(
              date: DateTime.utc(2026, 3, 29),
              days: 3,
              zone: 'UTC',
              items: const [],
              allItems: const [],
              onDateChanged: (_) {},
              onCreate: (fields) => created = fields,
              onEdit: (_) {},
              onDrop: (_, _) {},
              onResize: (_, _) {},
              onComplete: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      tester
          .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
          .controller!
          .jumpTo(0);
      await tester.pump();
      final target = find
          .byWidgetPredicate((widget) => widget is DragTarget<CalendarItem>)
          .first;
      final top = tester.getTopLeft(target);
      await tester.longPressAt(top + const Offset(40, 160));
      await tester.pump();
      expect(created, DateTime.utc(2026, 3, 29, 2, 30));
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    },
  );
}
