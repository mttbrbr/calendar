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
          title: const Text('CalDAV accounts'),
          actions: [
            if (runtime.configured.isNotEmpty)
              IconButton(
                tooltip: 'Sync now',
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
                      'Your calendar, on your server',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        letterSpacing: -.4,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Connect Baïkal or another CalDAV server. Events and tasks stay available offline too.',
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
                                ? '${account.username} · HTTP without TLS'
                                : account.username,
                          ),
                          trailing: IconButton(
                            tooltip: 'Update sign-in and calendars',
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
                              '${collection.unrestrictedComponents ? 'Events and tasks' : collection.components.map((c) => c == 'VTODO'
                                        ? 'Tasks'
                                        : c == 'VEVENT'
                                        ? 'Events'
                                        : c).join(' · ')}${!collection.available
                                  ? ' · No longer available on the server'
                                  : !collection.writable
                                  ? ' · Read-only'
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
                          title: const Text('Sync enabled'),
                          subtitle: const Text(
                            'When paused, data and pending changes are kept.',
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
                                        'Could not update the account. Try again.',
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
                    title: Text('${runtime.conflicts} conflicts to resolve'),
                    subtitle: const Text(
                      'Compare the versions before choosing.',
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
                label: const Text('Connect CalDAV account'),
              )
            else
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  minimumSize: const Size(64, 52),
                ),
                onPressed: busy ? null : () => _connect(context),
                icon: const Icon(Icons.add),
                label: const Text('Connect CalDAV account'),
              ),
            if (runtime.documents.issues.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 20, 4, 0),
                child: Text(
                  '${runtime.documents.issues.length} documents kept but not displayable (unsupported format or duplicate UID). The originals are unchanged.',
                  style: muted,
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 20, 4, 0),
              child: Text(
                'Syncs on opening, after every change and periodically while the app is open. Tasks with advanced recurrence, linked blocks and invitations are read-only.',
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
          widget.account == null ? 'Connect CalDAV' : 'Update sign-in',
        ),
      ),
      body: Form(
        key: _form,
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            Text(
              'Enter the server address and your credentials. For Baïkal the domain is enough: the app also tries /dav.php/.',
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
                    ? 'To use http:// turn on “HTTP connection” below.'
                    : 'Enter the server address, without credentials.';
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
              title: const Text('HTTP connection'),
              subtitle: Text(
                _allowHttp
                    ? 'Without TLS. Use it only on an already encrypted network, such as Tailscale or a VPN: otherwise the password travels in plain text.'
                    : 'For servers reachable only over http://, for example through Tailscale.',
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
                labelText: 'Username',
                prefixIcon: Icon(Icons.person_outline),
              ),
              validator: (value) =>
                  value == null || value.trim().isEmpty || value.contains(':')
                  ? 'Enter a valid username.'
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
                  tooltip: _obscure ? 'Show password' : 'Hide password',
                  onPressed: () => setState(() => _obscure = !_obscure),
                  icon: Icon(
                    _obscure
                        ? Icons.visibility_outlined
                        : Icons.visibility_off_outlined,
                  ),
                ),
              ),
              validator: (value) =>
                  value == null || value.isEmpty ? 'Enter the password.' : null,
              onFieldSubmitted: (_) {
                if (!_busy) _submit();
              },
            ),
            const SizedBox(height: 16),
            Text(
              'The password stays in the device’s secure storage. No intermediate service.',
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
                  : const Text('Connect and find calendars'),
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
        title: const Text('Choose the version'),
        content: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'On this device',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              Text(previews.$1.$1),
              const Divider(height: 32),
              const Text(
                'On the server',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              Text(previews.$2.$1),
              const SizedBox(height: 16),
              const Text(
                'Your choice replaces the other version. If the server changes again, the edit will be stopped again.',
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Use server'),
          ),
          if (previews.$1.$2 && previews.$2.$2)
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Use device'),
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
        _message(context, 'The document has changed. Reopen the conflict.');
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Conflicts')),
    body: FutureBuilder(
      future: _conflicts,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(child: Text('Could not read the conflicts.'));
        }
        if (!snapshot.hasData) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.data!.isEmpty) {
          return const Center(child: Text('No conflicts to resolve.'));
        }
        return ListView(
          children: [
            for (final (resource, conflict) in snapshot.data!)
              ListTile(
                leading: const Icon(Icons.compare_arrows),
                title: Text(
                  conflict.reason == 'remote-delete'
                      ? 'Deleted on the server, edited here'
                      : 'Edited on several devices',
                ),
                subtitle: const Text('Compare the two versions'),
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
  if (body == null) return ('Item deleted', true);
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
    return ('The document cannot be read. The original is kept.', false);
  }
}

Future<((String, bool), (String, bool))> _previewsInBackground(
  String? local,
  String? remote,
) => Isolate.run(() => (_preview(local), _preview(remote)));
