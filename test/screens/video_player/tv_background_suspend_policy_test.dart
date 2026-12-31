import 'package:flutter_test/flutter_test.dart';
import 'package:plezy/media/live_tv_support.dart';
import 'package:plezy/screens/video_player/tv_background_suspend_policy.dart';

void main() {
  test('Android TV VOD releases the player after the background grace period', () {
    expect(
      shouldSuspendPlayerForTvBackground(isAndroid: true, isTv: true, isLive: false, alreadySuspended: false),
      isTrue,
    );
  });

  test('live TV retains its tuned session and time-shift state', () {
    expect(
      shouldSuspendPlayerForTvBackground(isAndroid: true, isTv: true, isLive: true, alreadySuspended: false),
      isFalse,
    );
  });

  test('non-Android and non-TV players do not use the TV suspend flow', () {
    expect(
      shouldSuspendPlayerForTvBackground(isAndroid: false, isTv: true, isLive: false, alreadySuspended: false),
      isFalse,
    );
    expect(
      shouldSuspendPlayerForTvBackground(isAndroid: true, isTv: false, isLive: false, alreadySuspended: false),
      isFalse,
    );
  });

  test('an already suspended player is not scheduled again', () {
    expect(
      shouldSuspendPlayerForTvBackground(isAndroid: true, isTv: true, isLive: false, alreadySuspended: true),
      isFalse,
    );
  });

  test('TV backgrounding stops non-resumable live sessions', () {
    expect(shouldStopLiveSessionForTvBackground(isTv: true, policy: LiveTvBackgroundPolicy.stopAndExit), isTrue);
  });

  test('TV backgrounding retains capture-buffer sessions', () {
    expect(shouldStopLiveSessionForTvBackground(isTv: true, policy: LiveTvBackgroundPolicy.retainSession), isFalse);
  });

  test('non-TV backgrounding does not use the TV live-session policy', () {
    expect(shouldStopLiveSessionForTvBackground(isTv: false, policy: LiveTvBackgroundPolicy.stopAndExit), isFalse);
  });

  group('a video that was playing when the app left', () {
    bool staysPaused(Duration? away, {bool isAndroid = true, bool isTv = true}) =>
        shouldStayPausedAfterTvBackground(isAndroid: isAndroid, isTv: isTv, away: away);

    test('stays paused only after more than the grace period away', () {
      expect(staysPaused(const Duration(seconds: 31)), isTrue);
      expect(staysPaused(const Duration(hours: 9)), isTrue);
      expect(staysPaused(const Duration(seconds: 30)), isFalse);
      expect(staysPaused(null), isFalse);
    });

    test('plays on however long the clock says when it ran backwards', () {
      expect(staysPaused(const Duration(hours: -1)), isFalse);
    });

    test('plays on at any time on phones, tablets and other platforms', () {
      expect(staysPaused(const Duration(hours: 9), isTv: false), isFalse);
      expect(staysPaused(const Duration(hours: 9), isAndroid: false), isFalse);
    });
  });
}
