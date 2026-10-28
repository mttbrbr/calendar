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
          dialogTitle: 'Salva una copia di Calendar',
        ) !=
        null;
  }

  @override
  Future<String?> open() async {
    final file = await FilePicker.pickFile(
      dialogTitle: 'Apri un backup di Calendar',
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
          _message = 'Impossibile verificare l’archivio. Riapri questa schermata per riprovare.';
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
          _message = 'Il file non è un backup valido di Calendar o supera il limite di 64 MB.';
          _failed = true;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          _message =
              'Operazione non riuscita. I dati presenti sono stati conservati.';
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
      setState(() => _message = 'Copia salvata nella posizione scelta.');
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
        title: const Text('Ripristinare questa copia?'),
        content: Text(
          '${summary.events} eventi\n${summary.tasks} attività\n${summary.blocks} blocchi pianificati\n${summary.completions} completamenti\n\nSaranno ripristinate anche le preferenze.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Annulla'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Ripristina'),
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
            'Ripristino completato: ${summary.total} ${summary.total == 1 ? 'elemento' : 'elementi'}.${preferencesLoaded ? '' : ' Riapri Calendar per caricare le preferenze.'}';
      });
    }
  });
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: AppBar(title: const Text('Backup e ripristino')),
      body: ListView(
        padding: const EdgeInsets.all(24),
        children: [
          const Icon(Icons.inventory_2_outlined, size: 40),
          const SizedBox(height: 20),
          Text(
            'Una copia nelle tue mani',
            style: Theme.of(context).textTheme.headlineSmall,
          ),
          const SizedBox(height: 12),
          const Text(
            'Esporta eventi, attività, blocchi pianificati, cronologia e preferenze. Il file contiene i tuoi dati in chiaro: scegli dove conservarlo.',
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: _busy ? null : _export,
            icon: const Icon(Icons.file_download_outlined),
            label: const Text('Esporta una copia'),
          ),
          const SizedBox(height: 24),
          const Divider(),
          const SizedBox(height: 16),
          const Text(
            'Il ripristino è disponibile in un archivio nuovo. Un archivio già utilizzato viene conservato senza sovrascriverlo.',
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _busy || !_fresh ? null : _restore,
            icon: const Icon(Icons.file_upload_outlined),
            label: const Text('Apri un backup'),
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
