import 'package:dtm_app/core/transport/p2p/presence_schedule.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a pass probes at most batchSize peers, least recently probed first',
      () {
    final now = DateTime.utc(2026, 12, 8, 12);
    final schedule = PresenceSchedule(clock: () => now, batchSize: 2);
    final keys = ['a', 'b', 'c', 'd'];

    final first = schedule.due(keys);
    expect(first, hasLength(2));
    schedule.markSuccess(first[0]);
    schedule.markSuccess(first[1]);

    final second = schedule.due(keys);
    expect(second, hasLength(2));
    expect(second, isNot(contains(first[0])));
    expect(second, isNot(contains(first[1])));
  });

  test('a failed probe backs off exponentially up to the ceiling', () {
    final now = DateTime.utc(2026, 12, 8, 12);
    var clock = now;
    final schedule = PresenceSchedule(clock: () => clock);

    expect(schedule.backoffFor(1), const Duration(minutes: 2));
    expect(schedule.backoffFor(2), const Duration(minutes: 4));
    expect(schedule.backoffFor(3), const Duration(minutes: 8));
    expect(schedule.backoffFor(40), const Duration(hours: 1));

    schedule.markFailure('a');
    expect(schedule.due(['a']), isEmpty);
    clock = now.add(const Duration(minutes: 3));
    expect(schedule.due(['a']), ['a']);
  });

  test('a success clears the backoff and the failure count', () {
    final now = DateTime.utc(2026, 12, 8, 12);
    var clock = now;
    final schedule = PresenceSchedule(clock: () => clock);
    schedule.markFailure('a');
    schedule.markFailure('a');
    expect(schedule.failuresFor('a'), 2);

    clock = now.add(const Duration(hours: 2));
    expect(schedule.due(['a']), ['a']);
    schedule.markSuccess('a');
    expect(schedule.failuresFor('a'), 0);
    expect(schedule.due(['a']), ['a']);
  });

  test('retain forgets peers that left the book', () {
    final now = DateTime.utc(2026, 12, 8, 12);
    final schedule = PresenceSchedule(clock: () => now);
    schedule.markFailure('a');
    schedule.markFailure('b');

    schedule.retain(['a']);
    expect(schedule.failuresFor('a'), 1);
    expect(schedule.failuresFor('b'), 0);
  });
}
