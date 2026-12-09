import 'dart:async';

import '../security_limits.dart' show maxLoraSuggestionCandidates;
import '../transport/lora/lora_link_config.dart';
import 'lora_discovery.dart';

/// Decides when LoRa discovery may run and which verified channels are worth
/// asking the user about.
///
/// Battery: nothing here polls. The app calls [check] on a connectivity event,
/// on resume and when the radio switch is turned on; [networkKey] suppresses
/// repeat scans of the same network and a ready saved channel suppresses the
/// scan entirely.
class LoraWatcher {
  LoraWatcher({
    required bool Function() enabled,
    required LoraLinkConfig? Function() current,
    required bool Function() ready,
    required Future<List<LoraCandidate>> Function({bool usb, bool ble})
    discover,
    required bool Function(String key) declined,
    this.onFound,
  }) : _enabled = enabled,
       _current = current,
       _ready = ready,
       _discover = discover,
       _declined = declined;

  final bool Function() _enabled;
  final LoraLinkConfig? Function() _current;
  final bool Function() _ready;
  final Future<List<LoraCandidate>> Function({bool usb, bool ble}) _discover;
  final bool Function(String key) _declined;
  final Future<void> Function(List<LoraCandidate> found)? onFound;

  String? _lastNetworkKey;
  bool _busy = false;

  /// Scans at most once per [networkKey], unless [force] is set. A saved
  /// channel that is already ready means there is nothing to replace, so no
  /// scan runs at all.
  Future<void> check({
    String? networkKey,
    bool usb = false,
    bool ble = false,
    bool force = false,
  }) async {
    if (_busy || !_enabled()) return;
    if (!force && networkKey != null && networkKey == _lastNetworkKey) {
      return;
    }
    _busy = true;
    try {
      if (networkKey != null) _lastNetworkKey = networkKey;
      if (_ready() && _current() != null) return;
      final found = await _discover(usb: usb, ble: ble);
      final currentKey = _current()?.key;
      final fresh = found
          .where(
            (candidate) =>
                candidate.key != currentKey && !_declined(candidate.key),
          )
          .toList(growable: false);
      // One radio reachable over several links is offered once, but only
      // after the refused links are gone: the alternate must still surface.
      final merged = LoraDiscovery.mergeCandidates(fresh);
      final offered = merged
          .take(maxLoraSuggestionCandidates)
          .toList(growable: false);
      if (offered.isNotEmpty) await onFound?.call(offered);
    } finally {
      _busy = false;
    }
  }

  /// Forgets the last network, so the next [check] scans again (used by the
  /// manual "Find radio" action).
  void resetNetwork() => _lastNetworkKey = null;
}
