import 'package:flutter/material.dart';

import '../../core/i18n/soty_l10n.dart';
import '../../core/net/lora_discovery.dart';
import '../../core/transport/lora/lora_link_config.dart';

/// Asks which discovered radio to use. Returns the chosen channel, or null
/// when the user picks "Not now"; the caller remembers the refusal.
Future<LoraLinkConfig?> showLoraSuggestionDialog(
  BuildContext context, {
  required List<LoraCandidate> candidates,
  LoraLinkConfig? current,
}) {
  return showDialog<LoraLinkConfig>(
    context: context,
    // An outside tap must not silently mean "Not now": that would remember a
    // refusal the user never made.
    barrierDismissible: false,
    builder: (_) => LoraSuggestionDialog(
      candidates: candidates,
      current: current,
    ),
  );
}

class LoraSuggestionDialog extends StatefulWidget {
  const LoraSuggestionDialog({
    super.key,
    required this.candidates,
    this.current,
  });

  final List<LoraCandidate> candidates;
  final LoraLinkConfig? current;

  @override
  State<LoraSuggestionDialog> createState() => _LoraSuggestionDialogState();
}

class _LoraSuggestionDialogState extends State<LoraSuggestionDialog> {
  int _selected = 0;

  @override
  Widget build(BuildContext context) {
    final current = widget.current;
    return AlertDialog(
      title: Text(SotyL10n.tr(context, 'Radio found on your network')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (current != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                '${SotyL10n.tr(context, 'Current channel')}: '
                '${current.describe}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
          for (var index = 0; index < widget.candidates.length; index++)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(
                _selected == index
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              title: Text(
                '${SotyL10n.tr(context, widget.candidates[index].kindKey)} · '
                '${widget.candidates[index].address}',
              ),
              subtitle: widget.candidates[index].detail == null
                  ? null
                  : Text(widget.candidates[index].detail!),
              onTap: () => setState(() => _selected = index),
            ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(SotyL10n.tr(context, 'Not now')),
        ),
        FilledButton(
          onPressed: () => Navigator.of(
            context,
          ).pop(widget.candidates[_selected].config),
          child: Text(SotyL10n.tr(context, 'Connect')),
        ),
      ],
    );
  }
}
