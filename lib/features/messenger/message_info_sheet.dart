import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../core/i18n/soty_l10n.dart';
import '../../core/storage/message_dao.dart' show DeliveryEvent, StoredMessageMeta;
import '../../models/message_payload.dart' show MediaKind;
import '../../models/message_status.dart';
import 'messenger_controller.dart';

/// Opens the read-only "Message info" sheet for [message].
Future<void> showMessageInfoSheet(
  BuildContext context, {
  required MessengerController messenger,
  required UiMessage message,
}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => MessageInfoSheet(messenger: messenger, message: message),
    );

/// Everything the device knows about one message: direction, keys, the local
/// delivery timeline, the channels that carried it and, for an inbound
/// envelope, the transport that received it. It never sends or changes
/// anything and never shows the plaintext of an undecryptable message.
class MessageInfoSheet extends StatefulWidget {
  final MessengerController messenger;
  final UiMessage message;

  const MessageInfoSheet({
    super.key,
    required this.messenger,
    required this.message,
  });

  @override
  State<MessageInfoSheet> createState() => _MessageInfoSheetState();
}

class _MessageInfoSheetState extends State<MessageInfoSheet> {
  late final Future<
      ({List<DeliveryEvent> events, StoredMessageMeta? meta, int? at})>
      _details = _load();

  Future<({List<DeliveryEvent> events, StoredMessageMeta? meta, int? at})>
      _load() async {
    final message = widget.message;
    final events = await widget.messenger.deliveryEventsFor(message.id);
    final meta = await widget.messenger.messageMetaFor(message.id);
    final at = events.isEmpty && message.outgoing
        ? await widget.messenger.statusUpdatedAtFor(message.id)
        : null;
    return (events: events, meta: meta, at: at);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return SafeArea(
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * 0.85,
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
          child: FutureBuilder(
            future: _details,
            builder: (context, snapshot) {
              final data = snapshot.data;
              final meta = data?.meta;
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    SotyL10n.tr(context, 'Message info'),
                    style: theme.textTheme.titleLarge,
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      _Chip(
                        text: SotyL10n.tr(
                          context,
                          widget.message.outgoing ? 'Outgoing' : 'Incoming',
                        ),
                      ),
                      if (widget.message.status != null)
                        _Chip(
                          text: SotyL10n.tr(
                            context,
                            _statusLabel(widget.message.status!),
                          ),
                          emphasised: true,
                        ),
                    ],
                  ),
                  const SizedBox(height: 16),
                  _row(
                    context,
                    'Created',
                    _timestamp(widget.message.timestamp),
                  ),
                  _copyRow(
                    context,
                    'Message ID',
                    widget.message.id,
                    mono: true,
                  ),
                  if (widget.message.senderName.isNotEmpty)
                    _row(
                      context,
                      SotyL10n.tr(context, 'Sender'),
                      widget.message.senderName,
                    ),
                  if (meta != null) ...[
                    _copyRow(context, 'From', meta.senderPubKey, mono: true),
                    _copyRow(context, 'To', meta.recipientPubKey, mono: true),
                  ],
                  if (widget.message.channels.isNotEmpty)
                    _row(
                      context,
                      'Channels',
                      widget.message.channels
                          .map((channel) => channel.wireName)
                          .join(' · '),
                    ),
                  if (meta != null && !widget.message.outgoing) ...[
                    _row(context, 'Received via', meta.source),
                    if (meta.hops > 0)
                      _row(context, 'Hops', '${meta.hops}'),
                  ],
                  if (widget.message.media != null)
                    _row(
                      context,
                      'Attachment',
                      _mediaLabel(context, widget.message.media!),
                    ),
                  if (widget.message.quote != null)
                    _row(
                      context,
                      'Reply to',
                      widget.message.quote!.preview,
                    ),
                  if (widget.message.corrId.isNotEmpty)
                    _row(
                      context,
                      'Correlation',
                      _short(widget.message.corrId),
                    ),
                  if (meta?.forked ?? false)
                    _row(
                      context,
                      'Signature chain',
                      SotyL10n.tr(context, 'Signature chain mismatch'),
                      error: true,
                    ),
                  if (widget.message.outgoing) ...[
                    const SizedBox(height: 20),
                    Text(
                      SotyL10n.tr(context, 'Delivery timeline'),
                      style: theme.textTheme.titleSmall,
                    ),
                    const SizedBox(height: 4),
                    ..._timeline(context, data?.events ?? const [], data?.at),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }

  List<Widget> _timeline(
    BuildContext context,
    List<DeliveryEvent> events,
    int? legacyAt,
  ) {
    if (events.isEmpty) {
      if (legacyAt == null) return const [];
      return [
        _timelineRow(
          context,
          SotyL10n.tr(context, 'Status updated'),
          legacyAt,
        ),
      ];
    }
    return [
      for (final event in events)
        _timelineRow(
          context,
          event.channel.isEmpty
              ? SotyL10n.tr(context, _statusLabel(event.status))
              : '${SotyL10n.tr(context, _statusLabel(event.status))} · '
                    '${_channelLabel(context, event.channel)}',
          event.at,
        ),
    ];
  }

  static String _channelLabel(BuildContext context, String wireName) =>
      switch (wireName) {
        'p2p' => SotyL10n.tr(context, 'Peer-to-peer'),
        'mesh' => SotyL10n.tr(context, 'Mesh'),
        'host' => SotyL10n.tr(context, 'Relay'),
        'lora' => SotyL10n.tr(context, 'Radio'),
        _ => wireName,
      };

  Widget _timelineRow(BuildContext context, String label, int at) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.circle, size: 8, color: theme.colorScheme.primary),
          const SizedBox(width: 8),
          Expanded(child: Text(label)),
          const SizedBox(width: 8),
          Text(_timestamp(at), style: theme.textTheme.bodySmall),
        ],
      ),
    );
  }

  Widget _row(
    BuildContext context,
    String label,
    String value, {
    bool error = false,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 118,
            child: Text(label, style: theme.textTheme.bodySmall),
          ),
          Expanded(
            child: Text(
              value,
              style: error
                  ? theme.textTheme.bodyMedium
                      ?.copyWith(color: theme.colorScheme.error)
                  : theme.textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
  }

  Widget _copyRow(
    BuildContext context,
    String label,
    String value, {
    bool mono = false,
  }) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 118,
            child: Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Text(label, style: theme.textTheme.bodySmall),
            ),
          ),
          Expanded(
            child: Text(
              value,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontFamily: mono ? 'monospace' : null,
              ),
            ),
          ),
          IconButton(
            icon: const Icon(Icons.copy, size: 18),
            tooltip: SotyL10n.tr(context, 'Copy'),
            onPressed: () => unawaited(_copy(context, value)),
          ),
        ],
      ),
    );
  }

  Future<void> _copy(BuildContext context, String value) async {
    await Clipboard.setData(ClipboardData(text: value));
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(SotyL10n.tr(context, 'Copied'))),
    );
  }

  static String _statusLabel(MessageStatus status) => switch (status) {
        MessageStatus.queued => 'Queued',
        MessageStatus.sent => 'Sent',
        MessageStatus.delivered => 'Delivered',
        MessageStatus.read => 'Read',
      };

  static String _timestamp(int milliseconds) {
    final date = DateTime.fromMillisecondsSinceEpoch(milliseconds).toLocal();
    String two(int value) => value.toString().padLeft(2, '0');
    return '${two(date.day)}.${two(date.month)}.${date.year} '
        '${two(date.hour)}:${two(date.minute)}:${two(date.second)}';
  }

  static String _mediaLabel(BuildContext context, MediaAttachment media) {
    final kind = SotyL10n.tr(
      context,
      switch (media.kind) {
        MediaKind.voice => 'Voice message',
        MediaKind.photo => 'Photo',
        MediaKind.video => 'Video',
        MediaKind.file => 'File',
      },
    );
    final size = _bytes(media.byteCount);
    return '$kind · ${media.mime} · $size';
  }

  static String _bytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    final kb = bytes / 1024;
    if (kb < 1024) return '${kb.toStringAsFixed(1)} KB';
    return '${(kb / 1024).toStringAsFixed(1)} MB';
  }

  static String _short(String key) => key.length <= 16
      ? key
      : '${key.substring(0, 8)}…${key.substring(key.length - 6)}';
}

class _Chip extends StatelessWidget {
  final String text;
  final bool emphasised;

  const _Chip({required this.text, this.emphasised = false});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: emphasised
            ? theme.colorScheme.primaryContainer
            : theme.colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Text(text, style: theme.textTheme.labelMedium),
    );
  }
}
