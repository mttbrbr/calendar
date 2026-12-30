import 'dart:io';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:calendar_app/app.dart';
import 'package:calendar_app/backup.dart';
import 'package:calendar_app/timeline.dart';
import 'package:calendar_time/calendar_time.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:flutter/gestures.dart' show kLongPressTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

final class _BackupDocuments implements BackupDocuments {
  _BackupDocuments(this.source);
  final String source;
  @override
  Future<String?> open() async => source;
  @override
  Future<bool> save(String source) async => true;
}

void main() {
  setUpAll(() async {
    final directory = Platform.environment['CALENDAR_FONT_DIR'];
    if (directory != null) {
      for (final entry in {
        'Roboto': 'Roboto-Regular.ttf',
        'MaterialIcons': 'MaterialIcons-Regular.otf',
      }.entries) {
        final loader = FontLoader(entry.key)
          ..addFont(
            File('$directory/${entry.value}')
                .readAsBytes()
                .then(ByteData.sublistView),
          );
        await loader.load();
      }
    }
  });
  final captureKey = GlobalKey();
  late LocalCalendarRepository repository;
  setUp(() {
    repository = LocalCalendarRepository(CalendarDatabase.memory());
  });
  tearDown(() => repository.close());
  Future<void> launch(
    WidgetTester tester, {
    double width = 390,
    double textScale = 1,
    BackupDocuments? documents,
  }) async {
    tester.view.physicalSize = Size(width, 844);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = textScale;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          repositoryProvider.overrideWithValue(repository),
          initialPreferencesProvider.overrideWithValue(
            await repository.readPreferences(),
          ),
          if (documents != null)
            backupDocumentsProvider.overrideWithValue(documents),
        ],
        child: MediaQuery(
          data: MediaQueryData(
            size: Size(width, 844),
            textScaler: TextScaler.linear(textScale),
          ),
          child: RepaintBoundary(key: captureKey, child: const CalendarApp()),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> disposeApp(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }

  testWidgets('empty local calendar is usable without an account', (
    tester,
  ) async {
    await launch(tester);
    expect(find.text('3 days'), findsOneWidget);
    // Without an account no sync status competes with the month title.
    expect(find.text('Explore with sample data'), findsOneWidget);
    expect(find.byIcon(Icons.cloud_outlined), findsNothing);
    expect(find.byTooltip('New event'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });
  testWidgets(
    'backup restore reloads items, theme and calendar preferences without restart',
    (tester) async {
      final task = CalendarItem(
        id: 'restored',
        uid: 'restored@example.test',
        calendarId: 'personal',
        kind: ItemKind.task,
        title: 'Restored task',
      );
      final source = jsonEncode({
        'format': 'calendar-local-backup',
        'version': 1,
        'items': [task.toJson()],
        'preferences': {
          'appearance.theme': 'dark',
          'calendar.view': 'Agenda',
          'calendar.zone': 'UTC',
          'calendar.visible': '["personal"]',
        },
      });
      await launch(tester, documents: _BackupDocuments(source));
      await tester.tap(find.byTooltip('Calendars and settings'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Backup and restore'));
      await tester.tap(find.text('Backup and restore'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open a backup'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();
      expect(find.text('Restore complete: 1 item.'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        ThemeMode.dark,
      );
      expect(find.text('Agenda'), findsOneWidget);
      await tester.tap(find.text('Tasks'));
      await tester.pumpAndSettle();
      expect(find.text('Restored task'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    },
  );
  testWidgets('creates an event and persists it from the editor', (
    tester,
  ) async {
    await launch(tester);
    await tester.tap(find.byTooltip('New event'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Title'),
      'Test appointment',
    );
    await tester.ensureVisible(find.text('Save on this device'));
    await tester.tap(find.text('Save on this device'));
    await tester.pumpAndSettle();
    final items = await repository.readItems();
    expect(items.single.title, 'Test appointment');
    expect(items.single.kind, ItemKind.event);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });
  testWidgets('task completion remains a local durable action', (tester) async {
    await repository.save(
      CalendarItem(
        id: 'task',
        uid: 'task',
        calendarId: 'tasks',
        kind: ItemKind.task,
        title: 'Prepare slides',
        estimatedMinutes: 45,
      ),
    );
    await launch(tester);
    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    expect(find.text('Prepare slides'), findsOneWidget);
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect((await repository.readItems()).single.isCompleted, isTrue);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });
  testWidgets('three-day calendar and settings fit a small phone', (
    tester,
  ) async {
    await launch(tester, width: 360);
    await tester.tap(find.byTooltip('Calendars and settings'));
    await tester.pumpAndSettle();
    expect(find.text('Your calendars'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });
  testWidgets('seeded timeline renders and can produce a review artifact', (
    tester,
  ) async {
    final today = DateTime.now();
    for (var i = 0; i < 3; i++) {
      await repository.save(
        CalendarItem(
          id: 'event$i',
          uid: 'event$i',
          calendarId: i == 1 ? 'work' : 'personal',
          kind: ItemKind.event,
          title: ['A space for ideas', 'Focus time', 'Lunch with Giulia'][i],
          start: CalendarTime.civil(
            DateTime(today.year, today.month, today.day + i, 9 + i),
            tzid: 'Europe/Rome',
          ),
          end: CalendarTime.civil(
            DateTime(today.year, today.month, today.day + i, 10 + i, 30),
            tzid: 'Europe/Rome',
          ),
        ),
      );
    }
    await launch(tester);
    expect(find.text('Focus time'), findsOneWidget);
    expect(tester.takeException(), isNull);
    if (Platform.environment['CALENDAR_CAPTURE'] case final String path) {
      final render = captureKey.currentContext!.findRenderObject();
      if (render is RenderRepaintBoundary) {
        await tester.runAsync(() async {
          final image = await render.toImage(pixelRatio: 2);
          final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
          await File(path).writeAsBytes(bytes!.buffer.asUint8List());
          image.dispose();
        });
      }
    }
    await disposeApp(tester);
  });

  testWidgets('large text retains access to calendar settings', (tester) async {
    await launch(tester, width: 375, textScale: 2);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Calendars and settings'));
    await tester.pumpAndSettle();
    expect(find.text('Your calendars'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('a cold launch restores theme, view and calendar visibility', (
    tester,
  ) async {
    await repository.writePreference('appearance.theme', 'dark');
    await repository.writePreference('calendar.view', 'Day');
    await repository.writePreference('calendar.zone', 'UTC');
    await repository.writePreference('calendar.visible', '["work"]');
    await launch(tester);
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.dark,
    );
    expect(find.text('Day'), findsOneWidget);
    await tester.tap(find.byTooltip('Calendars and settings'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CheckboxListTile>(
            find.widgetWithText(CheckboxListTile, 'Personal'),
          )
          .value,
      isFalse,
    );
    expect(
      tester
          .widget<CheckboxListTile>(
            find.widgetWithText(CheckboxListTile, 'Work'),
          )
          .value,
      isTrue,
    );
    expect(find.text('UTC'), findsWidgets);
    await disposeApp(tester);
  });
  testWidgets('swiping a task row completes it without opening it', (
    tester,
  ) async {
    await repository.save(
      CalendarItem(
        id: 'task',
        uid: 'task',
        calendarId: 'tasks',
        kind: ItemKind.task,
        title: 'Prepare slides',
      ),
    );
    await launch(tester);
    await tester.tap(find.text('Tasks'));
    await tester.pumpAndSettle();
    await tester.drag(find.text('Prepare slides'), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect((await repository.readItems()).single.isCompleted, isTrue);
    expect(find.text('Prepare slides'), findsOneWidget);
    expect(find.text('New task'), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });
  testWidgets('drawing a range on the timeline creates an event for it', (
    tester,
  ) async {
    await launch(tester);
    final timeline = find.byType(TimelineView);
    tester
        .widget<SingleChildScrollView>(
          find.descendant(
            of: timeline,
            matching: find.byType(SingleChildScrollView),
          ),
        )
        .controller!
        .jumpTo(0);
    await tester.pump();
    final top = tester.getTopLeft(
      find
          .descendant(
            of: timeline,
            matching: find.byWidgetPredicate(
              (widget) => widget is DragTarget<CalendarItem>,
            ),
          )
          .first,
    );
    final gesture = await tester.startGesture(top + const Offset(40, 64 + 4));
    await tester.pump(kLongPressTimeout + const Duration(milliseconds: 50));
    await gesture.moveBy(const Offset(0, 96));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Title'),
      'Corsa',
    );
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final today = DateTime.now();
    final created = (await repository.readItems()).single;
    expect(created.title, 'Corsa');
    expect(created.kind, ItemKind.event);
    final day = CalendarClock().display(
      CalendarTime.utc(today.toUtc()),
      'Europe/Rome',
    );
    expect(
      created.start,
      CalendarTime.civil(
        DateTime.utc(day.year, day.month, day.day, 1),
        tzid: 'Europe/Rome',
      ),
    );
    expect(
      created.end,
      CalendarTime.civil(
        DateTime.utc(day.year, day.month, day.day, 2, 30),
        tzid: 'Europe/Rome',
      ),
    );
    expect(find.byKey(const ValueKey('create-preview')), findsNothing);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });
}
