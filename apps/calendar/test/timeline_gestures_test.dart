import 'package:calendar_app/timeline.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

CalendarItem _event({bool readOnly = false}) => CalendarItem(
  id: 'event',
  uid: 'event@example.test',
  calendarId: 'personal',
  kind: ItemKind.event,
  title: 'Meeting',
  readOnly: readOnly,
  start: CalendarTime.civil(DateTime.utc(2026, 10, 26, 9), tzid: 'Europe/Rome'),
  end: CalendarTime.civil(DateTime.utc(2026, 10, 26, 10), tzid: 'Europe/Rome'),
);

void main() {
  late ValueNotifier<CalendarItem> item;
  late List<DateTime> drops;
  late List<CalendarTime> resizes;
  late List<String> completions;
  setUp(() {
    item = ValueNotifier(_event());
    drops = [];
    resizes = [];
    completions = [];
  });
  tearDown(() => item.dispose());
  Future<void> launch(
    WidgetTester tester, {
    bool reducedMotion = false,
    List<CalendarItem> related = const [],
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(
        home: MediaQuery(
          data: MediaQueryData(
            size: const Size(390, 844),
            disableAnimations: reducedMotion,
          ),
          child: Scaffold(
            body: ValueListenableBuilder(
              valueListenable: item,
              builder: (context, value, _) => TimelineView(
                date: DateTime(2026, 10, 26),
                days: 3,
                zone: 'Europe/Rome',
                items: [value],
                allItems: [value, ...related],
                onDateChanged: (_) {},
                onCreate: (_) {},
                onEdit: (_) {},
                onComplete: (task) => completions.add(task.id),
                onDrop: (original, date) {
                  drops.add(date);
                  final fields = DateTime.utc(
                    date.year,
                    date.month,
                    date.day,
                    date.hour,
                    date.minute,
                  );
                  item.value = original.copyWith(
                    start: original.start!.withFields(fields),
                    end: original.end!.withFields(
                      fields.add(const Duration(hours: 1)),
                    ),
                  );
                },
                onResize: (original, end) {
                  resizes.add(end);
                  item.value = original.copyWith(end: end);
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder draggable() => find.byWidgetPredicate(
    (widget) =>
        widget is LongPressDraggable<CalendarItem> &&
        widget.data?.id == 'event',
  );
  Finder layout() => find.byKey(const ValueKey('event-layout-event/single'));
  Future<TestGesture> pickUp(WidgetTester tester) async {
    final gesture = await tester.startGesture(tester.getCenter(draggable()));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    return gesture;
  }

  Future<void> dispose(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
  }

  testWidgets(
    'drag keeps the grab offset, previews snapped time and commits once on release',
    (tester) async {
      await launch(tester);
      final startTop = tester.getTopLeft(layout()).dy;
      final gesture = await pickUp(tester);
      await gesture.moveBy(const Offset(0, 64));
      await tester.pump();
      expect(item.value.start!.value.hour, 9);
      expect(drops, isEmpty);
      expect(find.text('10:00'), findsWidgets);
      expect(find.byKey(const ValueKey('drop-preview-time')), findsOneWidget);
      await gesture.up();
      await tester.pump();
      expect(drops, [DateTime.utc(2026, 10, 26, 10)]);
      expect(item.value.start!.value.hour, 10);
      // The persisted change animates from the original position, with one stable
      // element identity instead of replacing the card when its start changes.
      await tester.pump(const Duration(milliseconds: 80));
      final middle = tester.getTopLeft(layout()).dy;
      expect(middle, greaterThan(startTop));
      expect(middle, lessThan(startTop + 64));
      await tester.pumpAndSettle();
      expect(tester.getTopLeft(layout()).dy, closeTo(startTop + 64, .1));
      expect(find.byKey(const ValueKey('drop-preview-time')), findsNothing);
      expect(tester.takeException(), isNull);
      await dispose(tester);
    },
  );

  testWidgets('cancelled drag changes neither time nor persisted intent', (
    tester,
  ) async {
    await launch(tester);
    final original = item.value.encode();
    final gesture = await pickUp(tester);
    await gesture.moveBy(const Offset(0, 48));
    await tester.pump();
    await gesture.cancel();
    await tester.pumpAndSettle();
    expect(drops, isEmpty);
    expect(item.value.encode(), original);
    expect(find.byKey(const ValueKey('drop-preview-time')), findsNothing);
    expect(tester.takeException(), isNull);
    await dispose(tester);
  });

  testWidgets('reduced motion applies the final position immediately', (
    tester,
  ) async {
    await launch(tester, reducedMotion: true);
    final top = tester.getTopLeft(layout()).dy;
    final gesture = await pickUp(tester);
    await gesture.moveBy(const Offset(0, 64));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump();
    expect(tester.getTopLeft(layout()).dy, closeTo(top + 64, .1));
    await dispose(tester);
  });

  testWidgets('resize previews continuously but persists only on release', (
    tester,
  ) async {
    await launch(tester);
    await tester.tap(find.text('Meeting'));
    await tester.pump();
    final handle = find.byKey(const ValueKey('resize-event'));
    expect(handle, findsOneWidget);
    final original = tester.getSize(layout()).height;
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 32));
    await tester.pump();
    expect(resizes, isEmpty);
    expect(tester.getSize(layout()).height, greaterThan(original));
    await gesture.up();
    await tester.pumpAndSettle();
    expect(resizes, hasLength(1));
    expect(item.value.end!.value.isAfter(DateTime.utc(2026, 10, 26, 10)), true);
    expect(tester.takeException(), isNull);
    await dispose(tester);
  });

  testWidgets('read-only event has no drag or resize action', (tester) async {
    item.value = _event(readOnly: true);
    await launch(tester);
    expect(draggable(), findsNothing);
    await tester.tap(find.text('Meeting'));
    await tester.pump();
    expect(find.bySemanticsLabel('Ridimensiona evento'), findsNothing);
    expect(drops, isEmpty);
    expect(resizes, isEmpty);
    await dispose(tester);
  });
  testWidgets('zoom rescales cached calendar geometry without mutating time', (
    tester,
  ) async {
    await launch(tester);
    final original = item.value.encode();
    expect(tester.getSize(layout()).height, closeTo(62, .1));
    await tester.tap(find.byTooltip('Aumenta scala oraria'));
    await tester.pumpAndSettle();
    expect(tester.getSize(layout()).height, closeTo(74, .1));
    expect(item.value.encode(), original);
    expect(drops, isEmpty);
    expect(resizes, isEmpty);
    expect(tester.takeException(), isNull);
    await dispose(tester);
  });
  testWidgets(
    'linked block completes the scoped task when another calendar has the same UID',
    (tester) async {
      final a = CalendarItem(
        id: 'a',
        uid: 'copied@example.test',
        calendarId: 'a',
        kind: ItemKind.task,
        title: 'A',
        completedAt: DateTime.utc(2026, 10, 26),
      );
      final b = CalendarItem(
        id: 'b',
        uid: a.uid,
        calendarId: 'b',
        kind: ItemKind.task,
        title: 'B',
      );
      item.value = CalendarItem.fromJson(
        _event().toJson()
          ..['kind'] = 'block'
          ..['parentUid'] = a.uid
          ..['parentCalendarId'] = 'b'
          ..['occurrenceKey'] = 'single'
          ..['end'] = CalendarTime.civil(
            DateTime.utc(2026, 10, 26, 11),
            tzid: 'Europe/Rome',
          ).toJson(),
      );
      await launch(tester, related: [a, b]);
      await tester.tap(find.byTooltip('Completa attività'));
      await tester.pump();
      expect(completions, ['b']);
      await dispose(tester);
    },
  );
  testWidgets('ambiguous legacy links do not expose a completion action', (
    tester,
  ) async {
    final a = CalendarItem(
      id: 'a',
      uid: 'copied@example.test',
      calendarId: 'a',
      kind: ItemKind.task,
      title: 'A',
    );
    final b = CalendarItem(
      id: 'b',
      uid: a.uid,
      calendarId: 'b',
      kind: ItemKind.task,
      title: 'B',
    );
    item.value = CalendarItem.fromJson(
      _event().toJson()
        ..['kind'] = 'block'
        ..['parentUid'] = a.uid
        ..['occurrenceKey'] = 'single'
        ..['end'] = CalendarTime.civil(
          DateTime.utc(2026, 10, 26, 11),
          tzid: 'Europe/Rome',
        ).toJson(),
    );
    await launch(tester, related: [a, b]);
    expect(find.byTooltip('Completa attività'), findsNothing);
    expect(
      find.byTooltip('Collegamento attività da verificare'),
      findsOneWidget,
    );
    expect(completions, isEmpty);
    await dispose(tester);
  });
}
