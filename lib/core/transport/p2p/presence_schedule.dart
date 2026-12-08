import '../../security_limits.dart';

/// Chooses which known peers one p2p presence pass should probe.
///
/// Every peer costs a dial plus an identify exchange, so the pass is bounded
/// by [batchSize] and goes round-robin: the peer probed longest ago goes
/// first. A peer that just failed waits out an exponential backoff instead of
/// being retried on every pass, which keeps a long contact list from turning
/// into a permanent battery drain.
class PresenceSchedule {
  PresenceSchedule({
    this.batchSize = presenceProbeBatch,
    this.backoffBase = presenceProbeBackoffBase,
    this.backoffMax = presenceProbeBackoffMax,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now;

  final int batchSize;
  final Duration backoffBase;
  final Duration backoffMax;
  final DateTime Function() _clock;

  final Map<String, DateTime> _lastProbe = <String, DateTime>{};
  final Map<String, DateTime> _nextTry = <String, DateTime>{};
  final Map<String, int> _failures = <String, int>{};

  /// Keys to probe now, oldest probe first, at most [batchSize].
  List<String> due(Iterable<String> keys) {
    final now = _clock();
    final ready = <String>[];
    for (final key in keys) {
      final next = _nextTry[key];
      if (next != null && next.isAfter(now)) continue;
      ready.add(key);
    }
    ready.sort((a, b) {
      final atA = _lastProbe[a];
      final atB = _lastProbe[b];
      if (atA == null && atB == null) return 0;
      if (atA == null) return -1;
      if (atB == null) return 1;
      return atA.compareTo(atB);
    });
    return ready.take(batchSize).toList(growable: false);
  }

  /// Backoff after [failures] consecutive failed probes.
  Duration backoffFor(int failures) {
    if (failures <= 0) return Duration.zero;
    final shift = failures - 1;
    final ms = backoffBase.inMilliseconds * (1 << (shift > 10 ? 10 : shift));
    return Duration(
      milliseconds: ms > backoffMax.inMilliseconds
          ? backoffMax.inMilliseconds
          : ms,
    );
  }

  void markSuccess(String key) {
    final now = _clock();
    _lastProbe[key] = now;
    _nextTry.remove(key);
    _failures.remove(key);
  }

  void markFailure(String key) {
    final now = _clock();
    final failures = (_failures[key] ?? 0) + 1;
    _failures[key] = failures;
    _lastProbe[key] = now;
    _nextTry[key] = now.add(backoffFor(failures));
  }

  /// Forgets bookkeeping for peers that are no longer known.
  void retain(Iterable<String> keys) {
    final keep = keys.toSet();
    _lastProbe.removeWhere((key, _) => !keep.contains(key));
    _nextTry.removeWhere((key, _) => !keep.contains(key));
    _failures.removeWhere((key, _) => !keep.contains(key));
  }

  int failuresFor(String key) => _failures[key] ?? 0;
}
