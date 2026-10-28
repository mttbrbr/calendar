import 'dart:async';

import 'package:calendar_app/timeline.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late List<DateTime> created;
  late List<(DateTime, DateTime)> ranges;
  late Completer<void> editor;

  Future<void> launch(
    WidgetTester tester, {
    List<CalendarItem> items = const [],
  }) async {
    // Created inside the test's fake-async zone so its completion is flushed.
    editor = Completer<void>();
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimelineView(
            date: DateTime.utc(2026, 10, 26),
            days: 3,
            zone: 'Europe/Rome',
            items: items,
            allItems: items,
            onDateChanged: (_) {},
            onCreate: created.add,
            onCreateRange: (start, end) {
              ranges.add((start, end));
              return editor.future;
            },
            onEdit: (_) {},
            onDrop: (_, _) {},
            onResize: (_, _) {},
            onComplete: (_) {},
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  ScrollController vertical(WidgetTester tester) => tester
      .widget<SingleChildScrollView>(find.byType(SingleChildScrollView))
      .controller!;

  /// Global position of [minute] in the first day column, scrolled to 00:00.
  Future<Offset Function(double minute)> origin(WidgetTester tester) async {
    vertical(tester).jumpTo(0);
    await tester.pump();
    final top = tester.getTopLeft(
      find
          .byWidgetPredicate((widget) => widget is DragTarget<CalendarItem>)
          .first,
    );
    // 64 dp per hour; +4 keeps the pointer inside the slot.
    return (minute) => top + Offset(40, minute / 60 * 64 + 4);
  }

  Future<TestGesture> press(WidgetTester tester, Offset at) async {
    final gesture = await tester.startGesture(at);
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    return gesture;
  }

  Finder preview() => find.byKey(const ValueKey('create-preview'));

  setUp(() {
    created = [];
    ranges = [];
  });

  testWidgets('dragging down selects a range and keeps it while editing', (
    tester,
  ) async {
    await launch(tester);
    final at = await origin(tester);
    final gesture = await press(tester, at(9 * 60));
    expect(preview(), findsOneWidget);
    expect(find.text('09:00 – 09:30\n30 min'), findsOneWidget);
    await gesture.moveBy(const Offset(0, 96));
    await tester.pump();
    expect(find.text('09:00 – 10:30\n1 h 30 min'), findsOneWidget);
    await gesture.up();
    await tester.pump();
    expect(ranges, [
      (DateTime.utc(2026, 10, 26, 9), DateTime.utc(2026, 10, 26, 10, 30)),
    ]);
    expect(created, isEmpty);
    // The selection stays visible until the editor is closed.
    expect(preview(), findsOneWidget);
    editor.complete();
    await tester.pumpAndSettle();
    expect(preview(), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('dragging up keeps the pressed slot inside the range', (
    tester,
  ) async {
    await launch(tester);
    final at = await origin(tester);
    final gesture = await press(tester, at(10 * 60));
    await gesture.moveBy(const Offset(0, -64));
    await tester.pump();
    expect(find.text('09:00 – 10:15\n1 h 15 min'), findsOneWidget);
    await gesture.up();
    await tester.pump();
    expect(ranges.single, (
      DateTime.utc(2026, 10, 26, 9),
      DateTime.utc(2026, 10, 26, 10, 15),
    ));
    editor.complete();
    await tester.pump();
  });

  testWidgets('a long press without dragging creates at the pressed slot', (
    tester,
  ) async {
    await launch(tester);
    final at = await origin(tester);
    final gesture = await press(tester, at(10 * 60));
    // Jitter under the touch slop is not a drag.
    await gesture.moveBy(const Offset(0, 5));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    expect(created, [DateTime.utc(2026, 10, 26, 10)]);
    expect(ranges, isEmpty);
    expect(preview(), findsNothing);
  });

  testWidgets('holding at the bottom edge scrolls and extends the range', (
    tester,
  ) async {
    await launch(tester);
    final at = await origin(tester);
    final gesture = await press(tester, at(11 * 60));
    final viewport = tester.getRect(find.byType(SingleChildScrollView));
    await gesture.moveTo(Offset(at(0).dx, viewport.bottom - 8));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(vertical(tester).offset, greaterThan(200));
    await gesture.up();
    await tester.pump();
    final (start, end) = ranges.single;
    expect(start, DateTime.utc(2026, 10, 26, 11));
    // Beyond the ~12:15 visible before scrolling, still on the same day.
    expect(end.isAfter(DateTime.utc(2026, 10, 26, 15)), isTrue);
    expect(end.isAfter(DateTime.utc(2026, 10, 27)), isFalse);
    expect(end.minute % 15, 0);
    editor.complete();
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('an ordinary vertical drag still scrolls without creating', (
    tester,
  ) async {
    await launch(tester);
    final before = vertical(tester).offset;
    await tester.drag(
      find.byType(SingleChildScrollView),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();
    expect(vertical(tester).offset, greaterThan(before + 100));
    expect(created, isEmpty);
    expect(ranges, isEmpty);
    expect(preview(), findsNothing);
  });

  testWidgets('tapping empty grid clears the selected event', (tester) async {
    final meeting = CalendarItem(
      id: 'meeting',
      uid: 'meeting@example.test',
      calendarId: 'personal',
      kind: ItemKind.event,
      title: 'Meeting',
      start: CalendarTime.civil(
        DateTime.utc(2026, 10, 26, 9),
        tzid: 'Europe/Rome',
      ),
      end: CalendarTime.civil(
        DateTime.utc(2026, 10, 26, 10),
        tzid: 'Europe/Rome',
      ),
    );
    await launch(tester, items: [meeting]);
    await tester.tap(find.text('Meeting'));
    await tester.pump();
    expect(find.bySemanticsLabel('Ridimensiona evento'), findsOneWidget);
    final at = await origin(tester);
    await tester.tapAt(at(4 * 60));
    await tester.pump();
    expect(find.bySemanticsLabel('Ridimensiona evento'), findsNothing);
    expect(created, isEmpty);
  });
}
