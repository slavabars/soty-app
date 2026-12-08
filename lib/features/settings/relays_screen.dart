import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/host/host_link.dart';
import '../../core/i18n/soty_l10n.dart';
import '../../core/net/lan_relay_discovery.dart';
import '../../core/security_limits.dart' show maxHosts;
import '../../core/transport/host/default_relay.dart';
import '../../core/transport/host/host_transport.dart';

/// Relay manager: active relays, addresses the user removed and invitations
/// they declined, each with a way to connect or forget it. Connection state
/// refreshes whenever the messenger changes; the actions themselves rebuild
/// the list immediately.
class RelaysScreen extends StatefulWidget {
  final HostTransport host;

  /// App-wide change stream (the messenger's `onChange`), so connection state
  /// refreshes when an envelope or presence update lands.
  final Stream<void> changes;

  /// Manual LAN discovery for the "search" action; `null` hides it.
  final Future<List<LanRelayCandidate>> Function()? discoverLan;

  const RelaysScreen({
    super.key,
    required this.host,
    required this.changes,
    this.discoverLan,
  });

  @override
  State<RelaysScreen> createState() => _RelaysScreenState();
}

class _RelaysScreenState extends State<RelaysScreen> {
  List<LanRelayCandidate> _found = const [];
  bool _searching = false;

  String _tr(String key, [Map<String, Object> args = const {}]) =>
      SotyL10n.tr(context, key, args);

  Future<void> _connect(HostEndpoint endpoint) async {
    final added = await widget.host.addHost(endpoint);
    if (!mounted) return;
    setState(() {});
    if (!added) {
      _snack(_tr('Relay host list is full (max {max})', {'max': '$maxHosts'}));
    }
  }

  Future<void> _remove(HostEndpoint endpoint) async {
    await widget.host.removeHost(endpoint.addr);
    if (mounted) setState(() {});
  }

  Future<void> _openDetails(HostEndpoint endpoint) async {
    final canShare = HostEndpoint.isPublicAddr(endpoint.addr) &&
        (endpoint.edPubKey?.isNotEmpty ?? false);
    var shareable = widget.host.isShareable(endpoint.addr);
    final link = HostLink.encode(endpoint);
    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: Text(
            endpoint.addr,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(_tr('Private relay')),
                subtitle: canShare
                    ? null
                    : Text(
                        _tr('Only public wss:// relays can be shared.'),
                      ),
                value: !shareable,
                onChanged: canShare
                    ? (value) async {
                        await widget.host.setShareable(
                          endpoint.addr,
                          !value,
                        );
                        if (!ctx.mounted) return;
                        setLocal(() => shareable = !value);
                        if (mounted) setState(() {});
                      }
                    : null,
              ),
              if (shareable)
                SelectableText(
                  link,
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: Text(_tr('Close')),
            ),
            if (shareable)
              TextButton(
                onPressed: () async {
                  await Clipboard.setData(ClipboardData(text: link));
                  if (mounted) _snack(_tr('Copied'));
                },
                child: Text(_tr('Share')),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _searchLan() async {
    final discover = widget.discoverLan;
    if (discover == null || _searching) return;
    setState(() => _searching = true);
    try {
      final candidates = await discover();
      if (!mounted) return;
      final known = <String>{
        for (final endpoint in widget.host.hosts) endpoint.addr,
        for (final endpoint in widget.host.removedHosts) endpoint.addr,
        for (final endpoint in widget.host.declinedHosts) endpoint.addr,
      };
      final fresh = candidates
          .where((candidate) => !known.contains(candidate.addr))
          .toList(growable: false);
      setState(() => _found = fresh);
      if (fresh.isEmpty) _snack(_tr('No relays found'));
    } finally {
      if (mounted) setState(() => _searching = false);
    }
  }

  Future<void> _forget(String addr) async {
    await widget.host.forgetHost(addr);
    if (mounted) setState(() {});
  }

  Future<void> _decline(HostEndpoint endpoint) async {
    await widget.host.declineHost(endpoint);
    if (!mounted) return;
    setState(() {
      _found = _found
          .where((candidate) => candidate.addr != endpoint.addr)
          .toList(growable: false);
    });
  }

  void _snack(String text) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(_tr('Relays')),
        actions: [
          if (widget.discoverLan != null)
            IconButton(
              tooltip: _tr('Search in local network'),
              icon: _searching
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.wifi_find),
              onPressed: _searching ? null : () => unawaited(_searchLan()),
            ),
        ],
      ),
      body: StreamBuilder<void>(
        stream: widget.changes,
        builder: (context, _) {
          final connected = widget.host.connectedHosts
              .map((h) => h.addr)
              .toSet();
          final defaultRelay = defaultRelayEndpoint();
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              _sectionTitle(theme, 'Active relays'),
              if (widget.host.hosts.isEmpty) ...[
                _empty(theme),
                if (defaultRelay != null)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.settings_backup_restore),
                      title: Text(_tr('Restore default relay')),
                      subtitle: Text(defaultRelay.addr),
                      onTap: () => unawaited(_connect(defaultRelay)),
                    ),
                  ),
              ] else
                for (final endpoint in widget.host.hosts)
                  _tile(
                    theme,
                    endpoint,
                    connected: connected.contains(endpoint.addr),
                    onTap: endpoint.edPubKey == null
                        ? null
                        : () => unawaited(_openDetails(endpoint)),
                    onConnect: () => unawaited(_connect(endpoint)),
                    onRemove: () => unawaited(_remove(endpoint)),
                    removeLabel: 'Remove host',
                  ),
              if (_found.isNotEmpty) ...[
                const SizedBox(height: 24),
                _sectionTitle(theme, 'Found on your network'),
                for (final candidate in _found)
                  _tile(
                    theme,
                    candidate.endpoint,
                    onConnect: () => unawaited(_connect(candidate.endpoint)),
                    onRemove: () => unawaited(_decline(candidate.endpoint)),
                    removeLabel: 'Not now',
                  ),
              ],
              const SizedBox(height: 24),
              _sectionTitle(theme, 'Removed relays'),
              if (widget.host.removedHosts.isEmpty)
                _empty(theme)
              else
                for (final endpoint in widget.host.removedHosts)
                  if (!widget.host.declinedHosts.any(
                    (d) => d.addr == endpoint.addr,
                  ))
                    _tile(
                      theme,
                      endpoint,
                      onConnect: () => unawaited(_connect(endpoint)),
                      onRemove: () => unawaited(_forget(endpoint.addr)),
                      removeLabel: 'Forget',
                    ),
              const SizedBox(height: 24),
              _sectionTitle(theme, 'Declined invitations'),
              if (widget.host.declinedHosts.isEmpty)
                _empty(theme)
              else
                for (final endpoint in widget.host.declinedHosts)
                  _tile(
                    theme,
                    endpoint,
                    onConnect: () => unawaited(_connect(endpoint)),
                    onRemove: () => unawaited(_forget(endpoint.addr)),
                    removeLabel: 'Forget',
                  ),
            ],
          );
        },
      ),
    );
  }

  Widget _sectionTitle(ThemeData theme, String key) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(_tr(key), style: theme.textTheme.titleSmall),
  );

  Widget _empty(ThemeData theme) => Padding(
    padding: const EdgeInsets.only(bottom: 8),
    child: Text(_tr('Nothing here'), style: theme.textTheme.bodySmall),
  );

  Widget _tile(
    ThemeData theme,
    HostEndpoint endpoint, {
    bool? connected,
    VoidCallback? onTap,
    required VoidCallback onConnect,
    required VoidCallback onRemove,
    required String removeLabel,
  }) {
    final key = endpoint.edPubKey;
    return Card(
      child: ListTile(
        onTap: onTap,
        leading: const Icon(Icons.dns_outlined),
        title: Text(
          endpoint.addr,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        subtitle: Text(
          connected == null
              ? (key == null ? _tr('No pinned identity') : _shortKey(key))
              : '${_tr(connected ? 'Connected' : 'Offline')}'
                    '${key == null ? '' : ' · ${_shortKey(key)}'}'
                    '${_verifiedSuffix(endpoint.addr)}',
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            IconButton(
              tooltip: _tr('Connect'),
              icon: const Icon(Icons.link),
              onPressed: onConnect,
            ),
            IconButton(
              tooltip: _tr(removeLabel),
              icon: const Icon(Icons.delete_outline),
              onPressed: onRemove,
            ),
          ],
        ),
      ),
    );
  }

  /// " · last verified 2026-12-08" for a relay that has carried a session.
  String _verifiedSuffix(String addr) {
    final at = widget.host.usedAt(addr);
    if (at == null) return '';
    final local = at.toLocal();
    final date = '${local.year.toString().padLeft(4, '0')}-'
        '${local.month.toString().padLeft(2, '0')}-'
        '${local.day.toString().padLeft(2, '0')}';
    return ' · ${_tr('Last verified {date}', {'date': date})}';
  }

  static String _shortKey(String key) => key.length <= 16
      ? key
      : '${key.substring(0, 8)}…${key.substring(key.length - 6)}';
}
