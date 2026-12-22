import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/i18n/soty_l10n.dart';
import '../../core/transport/p2p/p2p_transport.dart';
import '../../models/peer.dart';
import '../messenger/messenger_controller.dart';

/// Devices known to the libp2p transport: contacts, discovered peers and
/// tracker-provided addresses, with their live online state.
class P2PDevicesScreen extends StatefulWidget {
  final P2PTransport? transport;
  final MessengerController messenger;

  const P2PDevicesScreen({
    super.key,
    required this.transport,
    required this.messenger,
  });

  @override
  State<P2PDevicesScreen> createState() => _P2PDevicesScreenState();
}

class _P2PDevicesScreenState extends State<P2PDevicesScreen> {
  StreamSubscription<DtmPeer>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.transport?.peers.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _sub?.cancel();
    super.dispose();
  }

  static String _shortKey(String key) => key.length <= 16
      ? key
      : '${key.substring(0, 8)}…${key.substring(key.length - 6)}';

  static String _shortPeerId(String id) => id.length <= 20
      ? id
      : '${id.substring(0, 12)}…${id.substring(id.length - 6)}';

  static String _timeLabel(DateTime time) {
    final local = time.toLocal();
    final dd = local.day.toString().padLeft(2, '0');
    final mo = local.month.toString().padLeft(2, '0');
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$dd.$mo $hh:$mm';
  }

  List<DtmPeer> _sorted(List<DtmPeer> peers) {
    final out = List<DtmPeer>.of(peers);
    out.sort((a, b) {
      if (a.online != b.online) return a.online ? -1 : 1;
      final bySeen = b.lastSeen.compareTo(a.lastSeen);
      if (bySeen != 0) return bySeen;
      return a.pubKey.compareTo(b.pubKey);
    });
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final transport = widget.transport;
    final peers = _sorted(transport?.knownPeers ?? const <DtmPeer>[]);
    return Scaffold(
      appBar: AppBar(title: Text(SotyL10n.tr(context, 'P2P devices'))),
      body: peers.isEmpty
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.wifi_find,
                    size: 48,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    SotyL10n.tr(context, 'No devices visible yet.'),
                    style: theme.textTheme.bodyLarge,
                  ),
                ],
              ),
            )
          : Column(
              children: [
                if (transport != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        SotyL10n.tr(
                          context,
                          '{n} of {max} direct peers in exchange',
                          {
                            'n': '${transport.activeConnections}',
                            'max': '${transport.maxActivePeers}',
                          },
                        ),
                        style: theme.textTheme.bodySmall,
                      ),
                    ),
                  ),
                Expanded(
                  child: ListView.separated(
                    itemCount: peers.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final peer = peers[index];
                      final knownName =
                          widget.messenger.peers[peer.pubKey]?.displayName ??
                              '';
                      final title = peer.displayName.trim().isNotEmpty
                          ? peer.displayName
                          : knownName.trim().isNotEmpty
                              ? knownName
                              : _shortKey(peer.pubKey);
                      final subtitle = [
                        _shortKey(peer.pubKey),
                        peer.online
                            ? SotyL10n.tr(context, 'online')
                            : SotyL10n.tr(context, 'Offline'),
                        if (peer.peerId != null) _shortPeerId(peer.peerId!),
                      ].join(' · ');
                      return ListTile(
                        key: ValueKey('p2p-device-${peer.pubKey}'),
                        leading: CircleAvatar(
                          backgroundColor: peer.online
                              ? Colors.green
                              : theme.colorScheme.surfaceContainerHighest,
                          child: Icon(
                            peer.online ? Icons.wifi : Icons.wifi_off,
                            color: peer.online ? Colors.white : null,
                            size: 18,
                          ),
                        ),
                        title: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          peer.addrs.isNotEmpty
                              ? '$subtitle\n${peer.addrs.first}'
                              : subtitle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        trailing: Text(
                          _timeLabel(peer.lastSeen),
                          style: theme.textTheme.labelSmall,
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
    );
  }
}
