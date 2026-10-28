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
    expect(find.text('3 giorni'), findsOneWidget);
    // Without an account no sync status competes with the month title.
    expect(find.text('Esplora con dati di esempio'), findsOneWidget);
    expect(find.byIcon(Icons.cloud_outlined), findsNothing);
    expect(find.byTooltip('Nuovo evento'), findsOneWidget);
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
        title: 'Attività ripristinata',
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
      await tester.tap(find.byTooltip('Calendari e impostazioni'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Backup e ripristino'));
      await tester.tap(find.text('Backup e ripristino'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Apri un backup'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ripristina'));
      await tester.pumpAndSettle();
      expect(find.text('Ripristino completato: 1 elemento.'), findsOneWidget);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(
        tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
        ThemeMode.dark,
      );
      expect(find.text('Agenda'), findsOneWidget);
      await tester.tap(find.text('Attività'));
      await tester.pumpAndSettle();
      expect(find.text('Attività ripristinata'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await disposeApp(tester);
    },
  );
  testWidgets('creates an event and persists it from the editor', (
    tester,
  ) async {
    await launch(tester);
    await tester.tap(find.byTooltip('Nuovo evento'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Titolo'),
      'Appuntamento di prova',
    );
    await tester.ensureVisible(find.text('Salva sul dispositivo'));
    await tester.tap(find.text('Salva sul dispositivo'));
    await tester.pumpAndSettle();
    final items = await repository.readItems();
    expect(items.single.title, 'Appuntamento di prova');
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
        title: 'Preparare slide',
        estimatedMinutes: 45,
      ),
    );
    await launch(tester);
    await tester.tap(find.text('Attività'));
    await tester.pumpAndSettle();
    expect(find.text('Preparare slide'), findsOneWidget);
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
    await tester.tap(find.byTooltip('Calendari e impostazioni'));
    await tester.pumpAndSettle();
    expect(find.text('I tuoi calendari'), findsOneWidget);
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
          title: [
            'Uno spazio per le idee',
            'Concentrazione',
            'Pranzo con Giulia',
          ][i],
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
    expect(find.text('Concentrazione'), findsOneWidget);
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
    await tester.tap(find.byTooltip('Calendari e impostazioni'));
    await tester.pumpAndSettle();
    expect(find.text('I tuoi calendari'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await disposeApp(tester);
  });

  testWidgets('a cold launch restores theme, view and calendar visibility', (
    tester,
  ) async {
    await repository.writePreference('appearance.theme', 'dark');
    await repository.writePreference('calendar.view', 'Giorno');
    await repository.writePreference('calendar.zone', 'UTC');
    await repository.writePreference('calendar.visible', '["work"]');
    await launch(tester);
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.dark,
    );
    expect(find.text('Giorno'), findsOneWidget);
    await tester.tap(find.byTooltip('Calendari e impostazioni'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CheckboxListTile>(
            find.widgetWithText(CheckboxListTile, 'Personale'),
          )
          .value,
      isFalse,
    );
    expect(
      tester
          .widget<CheckboxListTile>(
            find.widgetWithText(CheckboxListTile, 'Lavoro'),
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
        title: 'Preparare slide',
      ),
    );
    await launch(tester);
    await tester.tap(find.text('Attività'));
    await tester.pumpAndSettle();
    await tester.drag(find.text('Preparare slide'), const Offset(300, 0));
    await tester.pumpAndSettle();
    expect((await repository.readItems()).single.isCompleted, isTrue);
    expect(find.text('Preparare slide'), findsOneWidget);
    expect(find.text('Nuova attività'), findsNothing);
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
      find.widgetWithText(TextFormField, 'Titolo'),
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
