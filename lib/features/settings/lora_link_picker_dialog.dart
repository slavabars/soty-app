import 'dart:async';

import 'package:flutter/material.dart';

import '../../core/i18n/soty_l10n.dart';
import '../../core/net/lora_discovery.dart';
import '../../core/transport/lora/lora_link_config.dart';

typedef LoraDiscover =
    Future<List<LoraCandidate>> Function({
      required bool wifi,
      required bool usb,
      required bool ble,
    });

/// Outcome of the link picker: either a new channel or an explicit disconnect.
class LoraLinkPickerResult {
  const LoraLinkPickerResult.connect(LoraLinkConfig this.link)
    : disconnect = false;

  const LoraLinkPickerResult.disconnect() : link = null, disconnect = true;

  final LoraLinkConfig? link;
  final bool disconnect;
}

Future<LoraLinkPickerResult?> showLoraLinkPickerDialog(
  BuildContext context, {
  required LoraLinkConfig? current,
  required LoraDiscover? discover,
}) {
  return showDialog<LoraLinkPickerResult>(
    context: context,
    builder: (_) => LoraLinkPickerDialog(current: current, discover: discover),
  );
}

enum _LinkKind { wifi, usb, ble }

class LoraLinkPickerDialog extends StatefulWidget {
  const LoraLinkPickerDialog({
    super.key,
    required this.current,
    required this.discover,
  });

  final LoraLinkConfig? current;
  final LoraDiscover? discover;

  @override
  State<LoraLinkPickerDialog> createState() => _LoraLinkPickerDialogState();
}

class _LoraLinkPickerDialogState extends State<LoraLinkPickerDialog> {
  late final TextEditingController _wifiController;
  late _LinkKind _kind;
  bool _wifiInvalid = false;
  bool _scanning = false;
  bool _scanned = false;
  int _scanToken = 0;
  List<LoraCandidate> _candidates = const [];

  @override
  void initState() {
    super.initState();
    final current = widget.current;
    _kind = switch (current) {
      UsbLoraLink() => _LinkKind.usb,
      BleLoraLink() => _LinkKind.ble,
      WifiLoraLink() || null => _LinkKind.wifi,
    };
    _wifiController = TextEditingController(
      text: current is WifiLoraLink ? current.describe : '',
    );
  }

  @override
  void dispose() {
    _wifiController.dispose();
    super.dispose();
  }

  void _select(_LinkKind next) {
    if (next == _kind) return;
    setState(() {
      _kind = next;
      _wifiInvalid = false;
      _scanning = false;
      _scanned = false;
      _candidates = const [];
      _scanToken++;
    });
  }

  void _connectWifi() {
    final link = WifiLoraLink.tryParse(_wifiController.text);
    if (link == null) {
      setState(() => _wifiInvalid = true);
      return;
    }
    Navigator.of(context).pop(LoraLinkPickerResult.connect(link));
  }

  Future<void> _scan() async {
    final discover = widget.discover;
    if (discover == null) return;
    final kind = _kind;
    final token = ++_scanToken;
    setState(() {
      _scanning = true;
      _scanned = true;
      _candidates = const [];
    });
    List<LoraCandidate> found;
    try {
      found = await discover(
        wifi: false,
        usb: kind == _LinkKind.usb,
        ble: kind == _LinkKind.ble,
      );
    } catch (_) {
      found = const [];
    }
    if (!mounted || token != _scanToken || kind != _kind) return;
    final matches = found.where((candidate) {
      return switch (kind) {
        _LinkKind.usb => candidate.config is UsbLoraLink,
        _LinkKind.ble => candidate.config is BleLoraLink,
        _LinkKind.wifi => candidate.config is WifiLoraLink,
      };
    }).toList(growable: false);
    setState(() {
      _scanning = false;
      _candidates = matches;
    });
  }

  Widget _buildSearch(_LinkKind kind) {
    final scanning = _scanning;
    final scanned = _scanned;
    final candidates = _candidates;
    final discover = widget.discover;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            OutlinedButton.icon(
              onPressed: scanning || discover == null
                  ? null
                  : () => unawaited(_scan()),
              icon: Icon(kind == _LinkKind.usb ? Icons.usb : Icons.bluetooth),
              label: Text(SotyL10n.tr(context, 'Scan')),
            ),
            if (scanning) ...[
              const SizedBox(width: 12),
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
              Text(SotyL10n.tr(context, 'Scanning…')),
            ],
          ],
        ),
        if (scanned && !scanning && candidates.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 16),
            child: Text(SotyL10n.tr(context, 'No radio found')),
          ),
        if (candidates.isNotEmpty)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 260),
            child: ListView(
              shrinkWrap: true,
              children: [
                for (final candidate in candidates)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      kind == _LinkKind.usb ? Icons.usb : Icons.bluetooth,
                    ),
                    title: Text(candidate.address),
                    subtitle:
                        candidate.detail == null ||
                            candidate.detail == candidate.address
                        ? null
                        : Text(candidate.detail!),
                    onTap: () => Navigator.of(
                      context,
                    ).pop(LoraLinkPickerResult.connect(candidate.config)),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    final kind = _kind;
    return AlertDialog(
      title: Text(SotyL10n.tr(context, 'Connection')),
      content: SizedBox(
        width: 360,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SegmentedButton<_LinkKind>(
              showSelectedIcon: false,
              style: const ButtonStyle(
                visualDensity: VisualDensity.compact,
              ),
              segments: [
                ButtonSegment(
                  value: _LinkKind.wifi,
                  label: Text(SotyL10n.tr(context, 'Wi-Fi')),
                ),
                ButtonSegment(
                  value: _LinkKind.usb,
                  label: Text(SotyL10n.tr(context, 'USB')),
                ),
                ButtonSegment(
                  value: _LinkKind.ble,
                  label: Text(SotyL10n.tr(context, 'Bluetooth')),
                ),
              ],
              selected: {kind},
              onSelectionChanged: (selection) {
                if (selection.isEmpty) return;
                _select(selection.first);
              },
            ),
            const SizedBox(height: 16),
            if (kind == _LinkKind.wifi) ...[
              TextField(
                controller: _wifiController,
                decoration: InputDecoration(
                  labelText: SotyL10n.tr(context, 'Host'),
                  hintText: '192.168.1.100:4403',
                  errorText: _wifiInvalid
                      ? SotyL10n.tr(context, 'Enter a valid host:port')
                      : null,
                ),
                onChanged: (_) {
                  if (_wifiInvalid) setState(() => _wifiInvalid = false);
                },
                onSubmitted: (_) => _connectWifi(),
              ),
            ] else
              _buildSearch(kind),
          ],
        ),
      ),
      actions: [
        if (current != null)
          TextButton(
            onPressed: () => Navigator.of(
              context,
            ).pop(const LoraLinkPickerResult.disconnect()),
            child: Text(SotyL10n.tr(context, 'Disconnect')),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(SotyL10n.tr(context, 'Cancel')),
        ),
        if (kind == _LinkKind.wifi)
          FilledButton(
            onPressed: _connectWifi,
            child: Text(SotyL10n.tr(context, 'Connect')),
          ),
      ],
    );
  }
}
