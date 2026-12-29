import 'package:ferrogram/services/bandwidth_limiter.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('evaluates daytime and overnight schedule windows', () {
    const daytime = TransferScheduleConfig(
      scheduleEnabled: true,
      startHour: 9,
      endHour: 17,
    );
    expect(daytime.isWithinSchedule(DateTime(2026, 1, 1, 9)), isTrue);
    expect(daytime.isWithinSchedule(DateTime(2026, 1, 1, 16)), isTrue);
    expect(daytime.isWithinSchedule(DateTime(2026, 1, 1, 17)), isFalse);
    expect(daytime.isWithinSchedule(DateTime(2026, 1, 1, 8)), isFalse);

    const overnight = TransferScheduleConfig(
      scheduleEnabled: true,
      startHour: 22,
      endHour: 7,
    );
    expect(overnight.isWithinSchedule(DateTime(2026, 1, 1, 23)), isTrue);
    expect(overnight.isWithinSchedule(DateTime(2026, 1, 1, 3)), isTrue);
    expect(overnight.isWithinSchedule(DateTime(2026, 1, 1, 7)), isFalse);
    expect(overnight.isWithinSchedule(DateTime(2026, 1, 1, 12)), isFalse);
  });

  test('computes delay until next allowed window', () {
    const cfg = TransferScheduleConfig(
      scheduleEnabled: true,
      startHour: 22,
      endHour: 7,
    );
    expect(
      cfg.delayUntilNextWindow(DateTime(2026, 1, 1, 20, 0)),
      const Duration(hours: 2),
    );
    expect(
      cfg.delayUntilNextWindow(DateTime(2026, 1, 1, 23, 0)),
      Duration.zero,
    );
  });

  test('unlimited bandwidth completes immediately', () async {
    final limiter = BandwidthLimiter();
    final sw = Stopwatch()..start();
    await limiter.throttleUpload(10 * 1024 * 1024);
    await limiter.throttleDownload(10 * 1024 * 1024);
    expect(sw.elapsedMilliseconds, lessThan(200));
  });
}
