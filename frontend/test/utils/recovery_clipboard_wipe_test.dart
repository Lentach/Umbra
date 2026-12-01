import 'package:fireplace/services/recovery_phrase_export.dart';
import 'package:fireplace/utils/recovery_clipboard_wipe.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// Decision 162: on Android the 60 s wipe also runs while the app is not
/// resumed, blind, and a system alarm backs it up. The channel and the system
/// clipboard are faked; the timer runs on the test clock.
void main() {
  final wipe = RecoveryClipboardWipe.instance;
  final channelCalls = <MethodCall>[];
  String? clip;

  List<String> methods() => [for (final c in channelCalls) c.method];

  void background(WidgetTester tester) => tester.binding
    ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
    ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
    ..handleAppLifecycleStateChanged(AppLifecycleState.paused);

  void foreground(WidgetTester tester) => tester.binding
    ..handleAppLifecycleStateChanged(AppLifecycleState.hidden)
    ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
    ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);

  /// A widget test on [platform] with the native channel and the system
  /// clipboard faked. The platform override must be cleared INSIDE the test
  /// body: the framework checks it before any tearDown runs.
  void wipeTest(
    String name,
    TargetPlatform platform,
    Future<void> Function(WidgetTester tester) body,
  ) {
    testWidgets(name, (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      channelCalls.clear();
      clip = null;
      tester.binding.defaultBinaryMessenger
        ..setMockMethodCallHandler(PlatformRecoveryPhraseExport.channel,
            (call) async {
          channelCalls.add(call);
          if (call.method == 'clearClipboard') {
            return true;
          }
          return null;
        })
        ..setMockMethodCallHandler(SystemChannels.platform, (call) async {
          if (call.method == 'Clipboard.setData') {
            clip = (call.arguments as Map)['text'] as String?;
            return null;
          }
          if (call.method == 'Clipboard.getData') {
            return clip == null ? null : <String, dynamic>{'text': clip};
          }
          return null;
        });
      try {
        await body(tester);
      } finally {
        foreground(tester);
        wipe.reset();
        debugDefaultTargetPlatformOverride = null;
        tester.binding.defaultBinaryMessenger
          ..setMockMethodCallHandler(PlatformRecoveryPhraseExport.channel, null)
          ..setMockMethodCallHandler(SystemChannels.platform, null);
      }
    });
  }

  /// Copy: the words are on the clipboard and tracked; only the schedule call
  /// is kept in [channelCalls].
  Future<void> copy(WidgetTester tester, String words) async {
    clip = words;
    wipe.track(words);
    await tester.pump();
    channelCalls.removeWhere((c) => c.method != 'scheduleClipboardWipe');
  }

  setUp(wipe.reset);

  wipeTest('Copy schedules the alarm 5 s after the timer',
      TargetPlatform.android, (tester) async {
    await copy(tester, 'alpha beta');
    expect(channelCalls.single.method, 'scheduleClipboardWipe');
    expect(channelCalls.single.arguments, {'delayMs': 65000});
  });

  wipeTest('a Copy of the same words while wipeNow reads: the settle takes '
      'the timer with it, no blind clear erases a later copy',
      TargetPlatform.android, (tester) async {
    clip = 'alpha beta';
    wipe.track('alpha beta');
    await tester.pump();
    final first = wipe.wipeNow();
    clip = 'alpha beta';
    wipe.track('alpha beta');
    await first;
    await tester.pump();
    expect(wipe.pending, isFalse);
    channelCalls.clear();

    background(tester);
    clip = 'my bank IBAN copied later';
    await tester.pump(const Duration(seconds: 61));
    await tester.pump();

    expect(methods(), isNot(contains('clearClipboard')));
    expect(clip, 'my bank IBAN copied later');
  });

  // The fake system drops the background clear silently and still answers
  // true: what MIUI's foreground-only WRITE_CLIPBOARD app-op does.
  wipeTest('timer in the background: one blind attempt, the phrase stays '
      'pending and the alarm stays armed', TargetPlatform.android,
      (tester) async {
    await copy(tester, 'alpha beta');
    background(tester);
    channelCalls.clear();

    await tester.pump(const Duration(seconds: 61));
    await tester.pump();

    expect(methods(), ['clearClipboard']);
    expect(clip, 'alpha beta', reason: 'the system ignored the clear');
    expect(wipe.pending, isTrue, reason: 'a blind clear is never proof');
  });

  wipeTest('after the blind attempt the resume still wipes the words and '
      'then cancels the alarm', TargetPlatform.android, (tester) async {
    await copy(tester, 'alpha beta');
    background(tester);
    await tester.pump(const Duration(seconds: 61));
    await tester.pump();
    channelCalls.clear();

    foreground(tester);
    await tester.pump();
    await tester.pump();

    expect(clip, '');
    expect(wipe.pending, isFalse);
    expect(methods(), ['cancelClipboardWipe']);
  });

  wipeTest('after the blind attempt the resume keeps other content and '
      'cancels the alarm', TargetPlatform.android, (tester) async {
    await copy(tester, 'alpha beta');
    background(tester);
    await tester.pump(const Duration(seconds: 61));
    await tester.pump();
    clip = 'copied later';
    channelCalls.clear();

    foreground(tester);
    await tester.pump();
    await tester.pump();

    expect(clip, 'copied later');
    expect(wipe.pending, isFalse);
    expect(methods(), ['cancelClipboardWipe']);
  });

  wipeTest('foreground: something else on the clipboard is NOT erased and '
      'the alarm is cancelled', TargetPlatform.android, (tester) async {
    await copy(tester, 'alpha beta');
    clip = 'a shopping list';
    channelCalls.clear();

    await tester.pump(const Duration(seconds: 61));
    await tester.pump();

    expect(clip, 'a shopping list');
    expect(methods(), ['cancelClipboardWipe']);
    expect(wipe.pending, isFalse);
  });

  wipeTest('foreground: the words are wiped by a read-compare and the alarm '
      'is cancelled, no blind clear', TargetPlatform.android, (tester) async {
    await copy(tester, 'alpha beta');
    channelCalls.clear();

    await tester.pump(const Duration(seconds: 61));
    await tester.pump();

    expect(clip, '');
    expect(methods(), ['cancelClipboardWipe']);
  });

  wipeTest('a second Copy reschedules the alarm and restarts the timer',
      TargetPlatform.android, (tester) async {
    await copy(tester, 'alpha beta');
    await tester.pump(const Duration(seconds: 30));
    clip = 'gamma delta';
    wipe.track('gamma delta');
    await tester.pump();
    expect(methods(), ['scheduleClipboardWipe', 'scheduleClipboardWipe']);

    await tester.pump(const Duration(seconds: 40));
    expect(clip, 'gamma delta', reason: 'the new timer has run only 40 s');
    await tester.pump(const Duration(seconds: 21));
    await tester.pump();
    expect(clip, '');
  });

  wipeTest('wipeNow settles the phrase and cancels the alarm',
      TargetPlatform.android, (tester) async {
    await copy(tester, 'alpha beta');
    channelCalls.clear();
    await wipe.wipeNow();
    expect(clip, '');
    expect(methods(), ['cancelClipboardWipe']);
    expect(wipe.pending, isFalse);
  });

  wipeTest('wipeNow whose read is empty keeps the phrase and the alarm',
      TargetPlatform.android, (tester) async {
    await copy(tester, 'alpha beta');
    clip = null;
    channelCalls.clear();
    await wipe.wipeNow();
    expect(wipe.pending, isTrue);
    expect(channelCalls, isEmpty);
  });

  wipeTest('reset cancels the alarm', TargetPlatform.android, (tester) async {
    await copy(tester, 'alpha beta');
    channelCalls.clear();
    wipe.reset();
    await tester.pump();
    expect(methods(), ['cancelClipboardWipe']);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.macOS]) {
    wipeTest('$platform: no channel call at all, the background timer still '
        'defers to the resume', platform, (tester) async {
      clip = 'alpha beta';
      wipe.track('alpha beta');
      background(tester);
      await tester.pump(const Duration(seconds: 61));
      await tester.pump();
      expect(wipe.pending, isTrue);
      expect(clip, 'alpha beta');

      foreground(tester);
      await tester.pump();
      await tester.pump();
      expect(clip, '');
      expect(channelCalls, isEmpty);
    });
  }
}
