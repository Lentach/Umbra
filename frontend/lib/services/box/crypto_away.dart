import '../../utils/e2e_diag_log.dart';
import 'crypto_away_here.dart'
    if (dart.library.io) 'crypto_away_isolate.dart'
    as platform;

/// Runs the pure function [work] on [input] and answers what it answered.
///
/// [work] is a top-level or static function that takes and gives bytes only:
/// what it holds is copied to the other thread, so a closure over `this` would
/// take half the app along.
typedef CryptoAway =
    Future<R> Function<I, R>(R Function(I input) work, I input);

/// This platform's way: an isolate of its own for each call, so the thread
/// that draws never waits for a key agreement (issue #376: 23 to 58 ms on a
/// phone) or a signature (10 to 16 ms). Starting one holds the caller for 0.05 ms and
/// costs about 1 ms (measured 2026-12-24), so none is kept running. The web has
/// no isolates: there it is done here, as before.
const CryptoAway cryptoAway = platform.run;

/// [work] through [away], and here when that failed.
///
/// [work] says "refused" with a value. So an error is never an answer: the
/// helper did not start, or died, or its memory was short, and the same work is
/// done again on this thread. What fails here too is thrown on.
Future<R> awayOrHere<I, R>(
  CryptoAway away,
  R Function(I input) work,
  I input,
) async {
  try {
    return await away(work, input);
  } on Object catch (e) {
    E2eDiagLog.add('BOX_CRYPTO_HERE', {'error': e.runtimeType.toString()});
    return work(input);
  }
}

/// One step after the other, in the order they were asked for.
class CryptoLane {
  Future<void> _last = Future<void>.value();

  Future<T> run<T>(Future<T> Function() step) {
    final mine = _last.then((_) => step());
    _last = mine.then<void>((_) {}, onError: (_) {});
    return mine;
  }
}
