import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/i18n/soty_l10n.dart';
import '../../models/peer.dart';
import '../messenger/messenger_controller.dart';

/// Settings page listing locally blocked contacts. Removing a row unblocks the
/// contact; the contact and its message history stay untouched.
class BlockedUsersScreen extends StatefulWidget {
  final MessengerController messenger;

  const BlockedUsersScreen({super.key, required this.messenger});

  @override
  State<BlockedUsersScreen> createState() => _BlockedUsersScreenState();
}

class _BlockedUsersScreenState extends State<BlockedUsersScreen> {
  StreamSubscription<void>? _sub;

  @override
  void initState() {
    super.initState();
    _sub = widget.messenger.onChange.listen((_) {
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

  Future<void> _unblock(DtmPeer peer) async {
    await widget.messenger.setPeerBlocked(peer.pubKey, false);
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final blocked = widget.messenger.blockedContacts;
    return Scaffold(
      appBar: AppBar(title: Text(SotyL10n.tr(context, 'Blocked users'))),
      body: blocked.isEmpty
          ? Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.block,
                    size: 48,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    SotyL10n.tr(context, 'No blocked users'),
                    style: theme.textTheme.bodyLarge,
                  ),
                ],
              ),
            )
          : ListView.separated(
              itemCount: blocked.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final peer = blocked[index];
                final named = peer.displayName.trim().isNotEmpty;
                return ListTile(
                  key: ValueKey('blocked-${peer.pubKey}'),
                  leading: const CircleAvatar(child: Icon(Icons.block)),
                  title: Text(
                    named
                        ? peer.displayName
                        : SotyL10n.tr(context, 'Unnamed'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: named ? Text(_shortKey(peer.pubKey)) : null,
                  trailing: TextButton(
                    onPressed: () => unawaited(_unblock(peer)),
                    child: Text(SotyL10n.tr(context, 'Unblock')),
                  ),
                );
              },
            ),
    );
  }
}
