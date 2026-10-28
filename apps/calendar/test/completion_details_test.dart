import 'package:calendar_app/completion_details.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'completion detail is immutable and uses the calendar display zone',
    (tester) async {
      final item = CalendarItem(
        id: 'history',
        uid: 'history@example.test',
        calendarId: 'tasks',
        kind: ItemKind.completion,
        title: 'Completed task',
        parentUid: 'task@example.test',
        parentCalendarId: 'tasks',
        occurrenceKey: 'initial',
        completedAt: DateTime.utc(2026, 10, 26, 23, 30),
      );
      await tester.pumpWidget(
        MaterialApp(
          home: MediaQuery(
            data: const MediaQueryData(alwaysUse24HourFormat: true),
            child: Scaffold(
              body: CompletionDetails(
                item: item,
                zone: 'Europe/Rome',
                clock: CalendarClock(),
              ),
            ),
          ),
        ),
      );
      expect(find.textContaining('October 27, 2026'), findsOneWidget);
      expect(find.textContaining('00:30'), findsOneWidget);
      expect(find.byType(TextFormField), findsNothing);
      expect(find.text('Salva sul dispositivo'), findsNothing);
      expect(find.text('Elimina'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
