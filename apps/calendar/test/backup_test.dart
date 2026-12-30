import 'dart:convert';

import 'package:calendar_app/backup.dart';
import 'package:calendar_app/private_storage.dart';
import 'package:calendar_domain/calendar_domain.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

final class _Documents implements BackupDocuments {
  String? selected, saved;
  int opened = 0;
  bool saveResult = true;
  @override
  Future<String?> open() async {
    opened++;
    return selected;
  }

  @override
  Future<bool> save(String source) async {
    saved = source;
    return saveResult;
  }
}

void main() {
  late LocalCalendarRepository repository;
  late _Documents documents;
  var reloads = 0;
  setUp(() {
    repository = LocalCalendarRepository(CalendarDatabase.memory());
    documents = _Documents();
    reloads = 0;
  });
  tearDown(() => repository.close());
  CalendarItem task() => CalendarItem(
    id: 'task',
    uid: 'task@example.test',
    calendarId: 'tasks',
    kind: ItemKind.task,
    title: 'Backup task',
  );
  String archive() => jsonEncode({
    'format': 'calendar-local-backup',
    'version': 1,
    'items': [task().toJson()],
    'preferences': {'appearance.theme': 'dark'},
  });
  Future<void> launch(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: BackupPage(
          repository: repository,
          documents: documents,
          onRestored: () async {
            reloads++;
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'export writes a complete local archive through document service',
    (tester) async {
      await repository.save(task());
      await launch(tester);
      await tester.tap(find.text('Export a copy'));
      await tester.pumpAndSettle();
      expect(
        LocalCalendarRepository.inspectLocalBackup(documents.saved!).tasks,
        1,
      );
      expect(find.text('Copy saved in the chosen location.'), findsOneWidget);
      expect((await repository.readItems()).single.title, 'Backup task');
    },
  );

  testWidgets('restore previews first then commits records and preferences', (
    tester,
  ) async {
    documents.selected = archive();
    await launch(tester);
    await tester.tap(find.text('Open a backup'));
    await tester.pumpAndSettle();
    expect(find.text('Restore this copy?'), findsOneWidget);
    expect(await repository.readItems(), isEmpty);
    await tester.tap(find.text('Restore'));
    await tester.pumpAndSettle();
    expect((await repository.readItems()).single.uid, 'task@example.test');
    expect((await repository.readPreferences())['appearance.theme'], 'dark');
    expect(reloads, 1);
    expect(find.text('Restore complete: 1 item.'), findsOneWidget);
  });

  testWidgets('cancelled confirmation does not touch persisted state', (
    tester,
  ) async {
    documents.selected = archive();
    await launch(tester);
    await tester.tap(find.text('Open a backup'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(await repository.readItems(), isEmpty);
    expect(await repository.readPreferences(), isEmpty);
    expect(reloads, 0);
  });

  testWidgets('used archives cannot open the restore picker', (tester) async {
    await repository.save(task());
    documents.selected = archive();
    await launch(tester);
    final button = tester.widget<OutlinedButton>(
      find.widgetWithText(OutlinedButton, 'Open a backup'),
    );
    expect(button.onPressed, isNull);
    expect(documents.opened, 0);
  });

  testWidgets('invalid archives report an error without writing records', (
    tester,
  ) async {
    documents.selected = '{"not-a-calendar":true}';
    await launch(tester);
    await tester.tap(find.text('Open a backup'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('The file is not a valid Calendar backup'),
      findsOneWidget,
    );
    expect(await repository.readItems(), isEmpty);
    expect(reloads, 0);
  });

  testWidgets('native cancellation is quiet and leaves the archive usable', (
    tester,
  ) async {
    await launch(tester);
    await tester.tap(find.text('Open a backup'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(await repository.readItems(), isEmpty);
    expect(tester.takeException(), isNull);
  });

  test('stream import enforces actual bytes and strict UTF8', () async {
    expect(
      await readBackupStream(
        Stream.fromIterable([
          [0xC3],
          [0xA0],
        ]),
      ),
      'à',
    );
    await expectLater(
      readBackupStream(
        Stream.fromIterable([
          [1, 2],
          [3, 4],
        ]),
        maxBytes: 3,
      ),
      throwsFormatException,
    );
    await expectLater(
      readBackupStream(Stream.value([0xC3])),
      throwsFormatException,
    );
  });

  test('iOS storage preparation requires native confirmation', () async {
    const channel = MethodChannel('calendar/private-storage');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'excludeApplicationSupportFromBackup');
      return true;
    });
    await prepareIosPrivateStorage();
    messenger.setMockMethodCallHandler(channel, (_) async => false);
    await expectLater(prepareIosPrivateStorage(), throwsStateError);
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'private-storage'),
    );
    await expectLater(
      prepareIosPrivateStorage(),
      throwsA(isA<PlatformException>()),
    );
  });
}
