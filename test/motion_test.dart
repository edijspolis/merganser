import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:merganser/look/motion.dart';

/// The water only moves while someone may be looking.
void main() {
  testWidgets('comes to rest, wakes up, and stands still in the background', (t) async {
    final motion = Motion(rest: const Duration(milliseconds: 200));
    addTearDown(motion.dispose);
    var ticks = 0;
    motion.addListener(() => ticks++);
    Future<int> during(int ms) async {
      final before = ticks;
      for (var i = 0; i < ms ~/ 20; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pump(const Duration(milliseconds: 50));
      }
      return ticks - before;
    }

    expect(await during(200), greaterThan(4), reason: 'it flows');
    await during(2400);
    expect(await during(200), 0, reason: 'nobody touched anything for a while');
    final at = motion.seconds;
    await t.tapAt(const Offset(5, 5));
    expect(await during(300), greaterThan(4), reason: 'someone did');
    expect(motion.seconds, inExclusiveRange(at, at + 1), reason: 'it goes on from where it was');
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(await during(200), 0, reason: 'another window is in front');
    await t.tapAt(const Offset(5, 5));
    expect(await during(200), 0);
    t.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(await during(200), greaterThan(4), reason: 'it is back');
    motion.still = true;
    await t.tapAt(const Offset(5, 5));
    expect(await during(200), 0, reason: 'someone likes it still');
  });

  test('draws large windows less often where that is slow', () {
    expect(Motion.beat(const Size(1920, 1080), x11: true), lessThan(36));
    expect(Motion.beat(const Size(3840, 2160), x11: true), greaterThan(120));
    expect(Motion.beat(const Size(3840, 2160), x11: false), 33);
  });
}
