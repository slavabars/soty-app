import 'dart:async';

import 'package:flutter/services.dart';

/// Asks the platform whether an Activity is attached to the shared engine.
///
/// The foreground service can start the engine before (or without) any
/// Activity, and `runApp` is impossible without a view. The Activity pushes
/// `uiAttached` when it starts and answers `attached` on demand; the method
/// call handler is registered before the first await in `main`, so the single
/// buffered push cannot be lost.
class UiBridge {
  static const MethodChannel _channel = MethodChannel('ru.dcns.soty/ui');

  final Completer<void> _attached = Completer<void>();
  bool _done = false;

  bool get attached => _done;

  Future<void> get whenAttached => _attached.future;

  void listen() {
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'uiAttached') _markAttached();
      return null;
    });
  }

  /// Returns true when a view is already attached. A missing channel means a
  /// platform that always owns a view (desktop), never a headless engine.
  Future<bool> probe() async {
    try {
      final value = await _channel.invokeMethod<bool>('attached');
      if (value == true) _markAttached();
    } on MissingPluginException {
      _markAttached();
    } catch (_) {
      // Keep waiting; the push is the primary signal.
    }
    return _done;
  }

  void _markAttached() {
    if (_done) return;
    _done = true;
    _attached.complete();
  }
}
