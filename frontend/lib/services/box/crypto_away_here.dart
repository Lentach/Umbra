/// Where there is no other thread (the web): here.
Future<R> run<I, R>(R Function(I input) work, I input) async => work(input);
