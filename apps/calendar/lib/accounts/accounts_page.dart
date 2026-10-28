import 'dart:isolate';

import 'package:calendar_icalendar/calendar_icalendar.dart';
import 'package:calendar_store/calendar_store.dart';
import 'package:flutter/material.dart';

import '../palette.dart';
import 'runtime.dart';

class AccountsPage extends StatelessWidget {
  const AccountsPage({required this.runtime, super.key});
  final CalendarRuntime runtime;
  void _connect(BuildContext context, [StoredAccount? account]) =>
      Navigator.of(context).push(
        MaterialPageRoute<void>(
          builder: (_) =>
              ConnectAccountPage(runtime: runtime, account: account),
        ),
      );
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: runtime,
    builder: (context, _) {
      final scheme = Theme.of(context).colorScheme;
      final busy = runtime.syncing || runtime.connecting;
      final muted = TextStyle(fontSize: 13, color: scheme.onSurfaceVariant);
      return Scaffold(
        appBar: AppBar(
          title: const Text('Account CalDAV'),
          actions: [
            if (runtime.configured.isNotEmpty)
              IconButton(
                tooltip: 'Sincronizza ora',
                onPressed: busy ? null : runtime.synchronize,
                icon: const Icon(Icons.sync),
              ),
            const SizedBox(width: 8),
          ],
          bottom: PreferredSize(
            preferredSize: const Size.fromHeight(2),
            child: runtime.syncing
                ? const LinearProgressIndicator(minHeight: 2)
                : const SizedBox(height: 2),
          ),
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 32),
          children: [
            if (runtime.configured.isEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 32, 4, 24),
                child: Column(
                  children: [
                    Icon(
                      Icons.cloud_outlined,
                      size: 36,
                      color: scheme.onSurfaceVariant,
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Il tuo calendario, sul tuo server',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.4,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Collega Baïkal o un altro server CalDAV. Eventi e attività restano disponibili anche offline.',
                      textAlign: TextAlign.center,
                      style: muted.copyWith(fontSize: 14),
                    ),
                  ],
                ),
              )
            else
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 16),
                child: Row(
                  children: [
                    Icon(
                      runtime.errors.isNotEmpty || runtime.conflicts > 0
                          ? Icons.error_outline
                          : Icons.check_circle_outline,
                      size: 18,
                      color: runtime.errors.isNotEmpty || runtime.conflicts > 0
                          ? scheme.error
                          : scheme.onSurfaceVariant,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        runtime.label,
                        style: const TextStyle(fontWeight: FontWeight.w600),
                      ),
                    ),
                  ],
                ),
              ),
            for (final account in runtime.configured)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Card(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ListTile(
                          title: Text(
                            Uri.parse(account.endpoint).host,
                            style: const TextStyle(
                              fontWeight: FontWeight.w600,
                              fontSize: 16,
                            ),
                          ),
                          subtitle: Text(
                            account.endpoint.startsWith('http://')
                                ? '${account.username} · HTTP senza TLS'
                                : account.username,
                          ),
                          trailing: IconButton(
                            tooltip: 'Aggiorna accesso e calendari',
                            icon: const Icon(Icons.manage_accounts_outlined),
                            onPressed: busy
                                ? null
                                : () => _connect(context, account),
                          ),
                        ),
                        if (runtime.errors[account.id] case final error?)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                            child: Text(
                              error,
                              style: TextStyle(color: scheme.error),
                            ),
                          ),
                        for (final collection
                            in runtime.documents.collections.where(
                              (c) => c.accountId == account.id,
                            ))
                          ListTile(
                            dense: true,
                            leading: Container(
                              width: 12,
                              height: 12,
                              decoration: BoxDecoration(
                                color: collection.available
                                    ? calendarColor(collection.id)
                                    : scheme.outlineVariant,
                                borderRadius: BorderRadius.circular(3),
                              ),
                            ),
                            title: Text(
                              collection.name.isEmpty
                                  ? Uri.parse(collection.href).pathSegments
                                        .where((s) => s.isNotEmpty)
                                        .last
                                  : collection.name,
                              style: const TextStyle(fontSize: 15),
                            ),
                            subtitle: Text(
                              '${collection.unrestrictedComponents ? 'Eventi e attività' : collection.components.map((c) => c == 'VTODO'
                                        ? 'Attività'
                                        : c == 'VEVENT'
                                        ? 'Eventi'
                                        : c).join(' · ')}${!collection.available
                                  ? ' · Non più disponibile sul server'
                                  : !collection.writable
                                  ? ' · Sola lettura'
                                  : ''}',
                            ),
                            trailing: collection.writable
                                ? null
                                : Icon(
                                    Icons.lock_outline,
                                    size: 16,
                                    color: scheme.onSurfaceVariant,
                                  ),
                          ),
                        const Divider(indent: 16, endIndent: 16),
                        SwitchListTile(
                          title: const Text('Sincronizzazione attiva'),
                          subtitle: const Text(
                            'In pausa conserva dati e modifiche in attesa.',
                          ),
                          value: account.enabled,
                          onChanged: busy
                              ? null
                              : (enabled) async {
                                  try {
                                    await runtime.setEnabled(account, enabled);
                                  } catch (_) {
                                    if (context.mounted) {
                                      _message(
                                        context,
                                        'Impossibile aggiornare l’account. Riprova.',
                                      );
                                    }
                                  }
                                },
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (runtime.conflicts > 0)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Card(
                  child: ListTile(
                    leading: Icon(Icons.compare_arrows, color: scheme.error),
                    title: Text('${runtime.conflicts} conflitti da risolvere'),
                    subtitle: const Text(
                      'Confronta le versioni prima di scegliere.',
                    ),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => ConflictsPage(runtime: runtime),
                      ),
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 4),
            if (runtime.configured.isEmpty)
              FilledButton.icon(
                onPressed: busy ? null : () => _connect(context),
                icon: const Icon(Icons.add_link),
                label: const Text('Collega account CalDAV'),
              )
            else
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(64, 52),
                ),
                onPressed: busy ? null : () => _connect(context),
                icon: const Icon(Icons.add),
                label: const Text('Collega account CalDAV'),
              ),
            if (runtime.documents.issues.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 20, 4, 0),
                child: Text(
                  '${runtime.documents.issues.length} documenti conservati ma non visualizzabili (formato non supportato o UID duplicato). Gli originali restano invariati.',
                  style: muted,
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 20, 4, 0),
              child: Text(
                'Sincronizza all’apertura, dopo ogni modifica e periodicamente mentre l’app è aperta. Attività con ricorrenze avanzate, blocchi collegati e inviti sono in sola lettura.',
                style: muted.copyWith(fontSize: 12),
              ),
            ),
          ],
        ),
      );
    },
  );
}

void _message(BuildContext context, String text) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

class ConnectAccountPage extends StatefulWidget {
  const ConnectAccountPage({required this.runtime, this.account, super.key});
  final CalendarRuntime runtime;
  final StoredAccount? account;
  @override
  State<ConnectAccountPage> createState() => _ConnectAccountPageState();
}

class _ConnectAccountPageState extends State<ConnectAccountPage> {
  final _form = GlobalKey<FormState>();
  late final _url = TextEditingController(text: widget.account?.endpoint ?? '');
  late final _username = TextEditingController(
    text: widget.account?.username ?? '',
  );
  final _password = TextEditingController();
  bool _busy = false, _obscure = true;
  late bool _allowHttp =
      widget.account?.endpoint.startsWith('http://') ?? false;
  String? _error;
  @override
  void dispose() {
    _url.dispose();
    _username.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await widget.runtime.connect(
        endpoint: parseEndpoint(_url.text, allowHttp: _allowHttp)!,
        username: _username.text.trim(),
        password: _password.text,
        expectedAccountId: widget.account?.id,
      );
      _password.clear();
      if (mounted) {
        Navigator.pop(context);
      }
    } catch (error) {
      if (mounted) setState(() => _error = connectionError(error));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: AppBar(
        title: Text(
          widget.account == null ? 'Collega CalDAV' : 'Aggiorna accesso',
        ),
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(
              'Inserisci l’indirizzo del server e le tue credenziali. Per Baïkal basta il dominio: l’app prova anche /dav.php/.',
              style: TextStyle(
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 24),
            TextFormField(
              controller: _url,
              enabled: !_busy,
              keyboardType: TextInputType.url,
              autocorrect: false,
              textInputAction: TextInputAction.next,
              decoration: const InputDecoration(
                labelText: 'Server',
                hintText: 'calendario.example.org',
                prefixIcon: Icon(Icons.dns_outlined),
              ),
              validator: (value) {
                if (parseEndpoint(value ?? '', allowHttp: _allowHttp) != null) {
                  return null;
                }
                return !_allowHttp &&
                        (value ?? '').trim().toLowerCase().startsWith('http://')
                    ? 'Per usare http:// attiva “Connessione HTTP” qui sotto.'
                    : 'Inserisci l’indirizzo del server, senza credenziali.';
              },
            ),
            const SizedBox(height: 4),
            SwitchListTile(
              key: const ValueKey('allow-http'),
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              value: _allowHttp,
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _allowHttp = value),
              title: const Text('Connessione HTTP'),
              subtitle: Text(
                _allowHttp
                    ? 'Senza TLS. Usala solo su una rete già cifrata, come Tailscale o una VPN: altrimenti la password viaggia in chiaro.'
                    : 'Per server raggiungibili solo via http://, per esempio tramite Tailscale.',
              ),
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _username,
              enabled: !_busy,
              autocorrect: false,
              textInputAction: TextInputAction.next,
              autofillHints: const [AutofillHints.username],
              decoration: const InputDecoration(
                labelText: 'Nome utente',
                prefixIcon: Icon(Icons.person_outline),
              ),
              validator: (value) =>
                  value == null || value.trim().isEmpty || value.contains(':')
                  ? 'Inserisci un nome utente valido.'
                  : null,
            ),
            const SizedBox(height: 16),
            TextFormField(
              controller: _password,
              enabled: !_busy,
              obscureText: _obscure,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: const [AutofillHints.password],
              decoration: InputDecoration(
                labelText: 'Password',
                prefixIcon: const Icon(Icons.lock_outline),
                suffixIcon: IconButton(
                  tooltip: _obscure ? 'Mostra password' : 'Nascondi password',
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                ),
              ),
              validator: (value) => value == null || value.isEmpty
                  ? 'Inserisci la password.'
                  : null,
              onFieldSubmitted: (_) {
                if (!_busy) _submit();
              },
            ),
            const SizedBox(height: 16),
            Text(
              'La password resta nello storage sicuro del dispositivo. Nessun servizio intermedio.',
              style: TextStyle(
                fontSize: 12,
                color: Theme.of(context).colorScheme.onSurfaceVariant,
              ),
            ),
            if (_error != null)
              Padding(
                padding: const EdgeInsets.only(top: 20),
                child: Text(
                  _error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ),
            const SizedBox(height: 24),
            FilledButton(
              onPressed: _busy ? null : _submit,
              child: _busy
                  ? const SizedBox(
                      width: 22,
                      height: 22,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Connetti e trova calendari'),
            ),
          ],
        ),
      ),
    ),
  );
}

class ConflictsPage extends StatefulWidget {
  const ConflictsPage({required this.runtime, super.key});
  final CalendarRuntime runtime;
  @override
  State<ConflictsPage> createState() => _ConflictsPageState();
}

class _ConflictsPageState extends State<ConflictsPage> {
  late Future<List<(StoredResource, ResourceConflict)>> _conflicts = _read();
  Future<List<(StoredResource, ResourceConflict)>> _read() async {
    final result = <(StoredResource, ResourceConflict)>[];
    for (final c in widget.runtime.documents.collections) {
      for (final r in await widget.runtime.resources.resources(c.id)) {
        final conflict = await widget.runtime.resources.conflict(r.id);
        if (conflict != null) result.add((r, conflict));
      }
    }
    return result;
  }

  Future<void> _resolve(
    StoredResource resource,
    ResourceConflict conflict,
  ) async {
    final previews = await _previewsInBackground(
      conflict.localBody,
      conflict.remoteBody,
    );
    if (!mounted) return;
    final choice = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Scegli la versione'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Sul dispositivo',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              Text(previews.$1.$1),
              const Divider(height: 32),
              const Text(
                'Sul server',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              Text(previews.$2.$1),
              const SizedBox(height: 16),
              const Text(
                'La scelta sostituisce l’altra versione. Se il server cambia ancora, la modifica verrà nuovamente fermata.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Annulla'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Usa server'),
          ),
          if (previews.$1.$2 && previews.$2.$2)
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Usa dispositivo'),
            ),
        ],
      ),
    );
    if (choice == null) return;
    try {
      await widget.runtime.resources.resolve(
        resource.id,
        expectedRevision: resource.revision,
        expectedRemoteEtag: conflict.remoteEtag,
        keepLocal: choice,
      );
      await widget.runtime.refresh();
      if (mounted) setState(() => _conflicts = _read());
      await widget.runtime.synchronize();
      if (mounted) setState(() => _conflicts = _read());
    } catch (_) {
      if (mounted) {
        _message(context, 'Il documento è cambiato. Riapri il conflitto.');
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Conflitti')),
    body: FutureBuilder(
      future: _conflicts,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(child: Text('Impossibile leggere i conflitti.'));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.data!.isEmpty) {
          return const Center(child: Text('Nessun conflitto da risolvere.'));
        }
        return ListView(
          children: [
            for (final (resource, conflict) in snapshot.data!)
              ListTile(
                leading: const Icon(Icons.compare_arrows),
                title: Text(
                  conflict.reason == 'remote-delete'
                      ? 'Eliminato sul server, modificato qui'
                      : 'Modificato su più dispositivi',
                ),
                subtitle: const Text('Confronta le due versioni'),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => _resolve(resource, conflict),
              ),
          ],
        );
      },
    ),
  );
}

(String, bool) _preview(String? body) {
  if (body == null) return ('Elemento eliminato', true);
  try {
    final p = const IcalendarReader().read(
      body,
      id: 'preview',
      calendarId: 'preview',
    );
    final item = p.master;
    return (
      '${item.title}\n${item.start?.value.toIso8601String() ?? item.due?.value.toIso8601String() ?? ''} ${item.start?.tzid ?? ''}\n${item.location}\n${item.description}',
      p.issues.isEmpty,
    );
  } catch (_) {
    return ('Documento non interpretabile. L’originale è conservato.', false);
  }
}

Future<((String, bool), (String, bool))> _previewsInBackground(
  String? local,
  String? remote,
) => Isolate.run(() => (_preview(local), _preview(remote)));
