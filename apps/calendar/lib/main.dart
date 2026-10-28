import 'dart:io';

import 'package:calendar_store/calendar_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'accounts/runtime.dart';
import 'private_storage.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final directory = await getApplicationSupportDirectory();
    await directory.create(recursive: true);
    if (Platform.isIOS) await prepareIosPrivateStorage();
    final runtime = CalendarRuntime(
      CalendarDatabase.file(File('${directory.path}/calendar.sqlite')),
    );
    await runtime.initialize();
    final repository = runtime.repository;
    // Open and migrate before rendering a screen which could accept writes.
    await repository.readItems();
    final preferences = await repository.readPreferences();
    runApp(
      ProviderScope(
        overrides: [
          repositoryProvider.overrideWithValue(repository),
          runtimeProvider.overrideWithValue(runtime),
          initialPreferencesProvider.overrideWithValue(preferences),
        ],
        child: const CalendarApp(),
      ),
    );
  } catch (_) {
    // Preserve the database on failure. Do not leak paths or user data here.
    runApp(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: Padding(
              padding: EdgeInsets.all(32),
              child: Text(
                'Impossibile aprire l’archivio locale.\n'
                'I dati sono stati conservati. Riavvia l’app per riprovare.',
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
