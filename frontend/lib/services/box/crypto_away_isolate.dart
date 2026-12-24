import 'dart:isolate';

/// [work] in an isolate of its own. Its closure holds these two and nothing else.
Future<R> run<I, R>(R Function(I input) work, I input) =>
    Isolate.run(() => work(input));
