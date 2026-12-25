import 'box_signer.dart';

/// Off the web: pure Dart on another thread, so a phone re-signing a whole
/// subscribe chunk keeps drawing frames.
BoxSigner platformBoxSigner() => AwayBoxSigner();
