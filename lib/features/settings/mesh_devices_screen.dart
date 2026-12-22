import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_mesh_network/flutter_mesh_network.dart' show MeshNode;

import '../../core/i18n/soty_l10n.dart';
import '../../core/transport/mesh/mesh_transport.dart';
import '../messenger/messenger_controller.dart';

/// Devices heard on the BLE / Wi-Fi Direct mesh, including nodes that are not
/// imported contacts yet.
class MeshDevicesScreen extends StatefulWidget {
  final MeshTransport? transport;
  final MessengerController messenger;

  const MeshDevicesScreen({
    super.key,
    required this.transport,
    required this.messenger,
  });

  @override
  State<MeshDevicesScreen> createState() => _MeshDevicesScreenState();
}

class _MeshDevicesScreenState extends State<MeshDevicesScreen> {
  StreamSubscription<MeshNode>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.transport?.deviceEvents.listen((_) {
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

  static String _timeLabel(DateTime time) {
    final local = time.toLocal();
    final dd = local.day.toString().padLeft(2, '0');
    final mo = local.month.toString().padLeft(2, '0');
    final hh = local.hour.toString().padLeft(2, '0');
    final mm = local.minute.toString().padLeft(2, '0');
    return '$dd.$mo $hh:$mm';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final devices = widget.transport?.visibleDevices ?? const <MeshNode>[];
    return Scaffold(
      appBar: AppBar(title: Text(SotyL10n.tr(context, 'Mesh devices'))),
      body: devices.isEmpty
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.bluetooth_searching,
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
          : ListView.separated(
              itemCount: devices.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final node = devices[index];
                final online = node.isOnline();
                final knownName =
                    widget.messenger.peers[node.id]?.displayName ?? '';
                final rawName = node.name.trim();
                final title = rawName.isNotEmpty
                    ? rawName
                    : knownName.trim().isNotEmpty
                        ? knownName
                        : _shortKey(node.id);
                final subtitle = [
                  _shortKey(node.id),
                  online
                      ? SotyL10n.tr(context, 'online')
                      : SotyL10n.tr(context, 'Offline'),
                  if (node.connectionType != null) node.connectionType!.name,
                ].join(' · ');
                return ListTile(
                  key: ValueKey('mesh-device-${node.id}'),
                  leading: CircleAvatar(
                    backgroundColor: online
                        ? Colors.green
                        : theme.colorScheme.surfaceContainerHighest,
                    child: Icon(
                      Icons.bluetooth,
                      color: online ? Colors.white : null,
                      size: 18,
                    ),
                  ),
                  title: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    subtitle,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  trailing: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (node.signalStrength != 0)
                        Text(
                          '${node.signalStrength} dBm',
                          style: theme.textTheme.labelSmall,
                        ),
                      Text(
                        _timeLabel(node.lastSeen),
                        style: theme.textTheme.labelSmall,
                      ),
                    ],
                  ),
                );
              },
            ),
    );
  }
}
