import 'dart:convert';
import 'dart:typed_data';

import 'package:calendar_store/calendar_store.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/foundation.dart' show compute;

abstract interface class BackupDocuments {
  Future<bool> save(String source);
  Future<String?> open();
}

final class NativeBackupDocuments implements BackupDocuments {
  const NativeBackupDocuments();
  @override
  Future<bool> save(String source) async {
    final day = DateTime.now().toUtc().toIso8601String().substring(0, 10);
    return await FilePicker.saveFile(
          fileName: 'calendar-$day.calendar.json',
          bytes: Uint8List.fromList(utf8.encode(source)),
          mimeType: 'application/json',
          dialogTitle: 'Save a copy of Calendar',
        ) !=
        null;
  }

  @override
  Future<String?> open() async {
    final file = await FilePicker.pickFile(
      dialogTitle: 'Open a Calendar backup',
      type: FileType.custom,
      allowedExtensions: ['json'],
    );
    if (file == null) return null;
    return readBackupStream(file.readAsByteStream());
  }
}

/// Check the actual stream, even when the provider reports an absent or stale
/// length. Never load an unbounded document or accept lossy UTF-8 replacement.
Future<String> readBackupStream(
  Stream<List<int>> stream, {
  int maxBytes = 64 * 1024 * 1024,
}) async {
  final bytes = BytesBuilder(copy: false);
  await for (final chunk in stream) {
    if (bytes.length + chunk.length > maxBytes) {
      throw const FormatException('Backup size limit');
    }
    bytes.add(chunk);
  }
  return utf8.decode(bytes.takeBytes());
}

class BackupPage extends StatefulWidget {
  const BackupPage({
    required this.repository,
    required this.documents,
    required this.onRestored,
    super.key,
  });
  final LocalCalendarRepository repository;
  final BackupDocuments documents;
  final Future<void> Function() onRestored;
  @override
  State<BackupPage> createState() => _BackupPageState();
}

class _BackupPageState extends State<BackupPage> {
  bool _busy = false, _fresh = false, _confirming = false;
  String? _message;
  bool _failed = false;
  @override
  void initState() {
    super.initState();
    _loadAvailability();
  }

  Future<void> _loadAvailability() async {
    try {
      final fresh = await widget.repository.canRestoreLocalBackup();
      if (mounted) setState(() => _fresh = fresh);
    } catch (_) {
      if (mounted) {
        setState(() {
          _message =
              'Could not check the storage. Reopen this screen to try again.';
          _failed = true;
        });
      }
    }
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
      _failed = false;
      _confirming = false;
    });
    try {
      await action();
    } on FormatException {
      if (mounted) {
        setState(() {
          _message = 'The file is not a valid Calendar backup or exceeds the 64 MB limit.';
          _failed = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _message = 'Operation failed. Your existing data has been kept.';
          _failed = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _export() => _run(() async {
    final source = await widget.repository.exportLocalBackup();
    final saved = await widget.documents.save(source);
    if (mounted && saved) {
      setState(() => _message = 'Copy saved in the chosen location.');
    }
  });
  Future<void> _restore() => _run(() async {
    if (!await widget.repository.canRestoreLocalBackup()) {
      await _loadAvailability();
      return;
    }
    final source = await widget.documents.open();
    if (source == null) return;
    final summary = source.length < 16384
        ? LocalCalendarRepository.inspectLocalBackup(source)
        : await compute(LocalCalendarRepository.inspectLocalBackup, source);
    if (!mounted) return;
    setState(() => _confirming = true);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Restore this copy?'),
        content: Text(
          '${summary.events} events\n${summary.tasks} tasks\n${summary.blocks} scheduled blocks\n${summary.completions} completions\n\nPreferences will be restored too.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Restore'),
          ),
        ],
      ),
    );
    if (mounted) setState(() => _confirming = false);
    if (confirmed != true) return;
    await widget.repository.restoreLocalBackup(source);
    var preferencesLoaded = true;
    try {
      await widget.onRestored();
    } catch (_) {
      preferencesLoaded = false;
    }
    if (mounted) {
      setState(() {
        _fresh = false;
        _message =
            'Restore complete: ${summary.total} ${summary.total == 1 ? 'item' : 'items'}.${preferencesLoaded ? '' : ' Reopen Calendar to load the preferences.'}';
      });
    }
  });
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: AppBar(title: const Text('Backup and restore')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Icon(Icons.inventory_2_outlined, size: 40),
          const SizedBox(height: 20),
          Text(
            'A copy in your hands',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 12),
          const Text(
            'Export events, tasks, scheduled blocks, history and preferences. The file contains your data in plain text: choose where to keep it.',
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _busy ? null : _export,
            icon: const Icon(Icons.file_download_outlined),
            label: const Text('Export a copy'),
          ),
          const SizedBox(height: 24),
          const Divider(),
          const SizedBox(height: 16),
          const Text(
            'Restore is available in new, empty storage. Storage already in use is kept and never overwritten.',
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _busy || !_fresh ? null : _restore,
            icon: const Icon(Icons.file_upload_outlined),
            label: const Text('Open a backup'),
          ),
          if (_busy && !_confirming)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: LinearProgressIndicator(),
            ),
          if (_message != null)
            Padding(
              padding: const EdgeInsets.only(top: 24),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  _message!,
                  style: TextStyle(
                    color: _failed
                        ? Theme.of(context).colorScheme.error
                        : Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}
