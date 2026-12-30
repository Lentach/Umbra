import '../models/message_model.dart';

const int kDisappearingMinSeconds = 5;
const int kDisappearingMaxSeconds = 2592000;

/// Whether [message]'s countdown is over. One with a timer that has not
/// started ([MessageModel.expiresAt] still null: a received one nobody has
/// opened, one of ours that has not gone out) never is: it waits (decision
/// 41 as amended 2026-12-28, #532).
bool isMessageExpired(MessageModel message, [DateTime? now]) =>
    message.expiresAt?.isBefore(now ?? DateTime.now()) ?? false;

/// Delay between a message expiring and its plaintext being DESTROYED.
///
/// Covers the server's own lag plus error in the server-time estimate. The
/// backend deletes expired rows from `@Cron(EVERY_MINUTE)`, so a row can
/// outlive its `expiresAt` by up to 60s; destroying inside that window means
/// the server re-serves a message whose only plaintext copy we just deleted,
/// which re-decrypts into a permanent "[Decryption failed]". Five minutes buys
/// that back many times over, and the cost of waiting is only that expired
/// plaintext lingers a few minutes longer than the UI shows it.
const Duration kExpiryPurgeGrace = Duration(minutes: 5);

/// Split [totalSeconds] into days, hours, minutes, seconds.
({int days, int hours, int minutes, int seconds}) splitDisappearingSeconds(
  int totalSeconds,
) {
  var remaining = totalSeconds;
  final days = remaining ~/ 86400;
  remaining %= 86400;
  final hours = remaining ~/ 3600;
  remaining %= 3600;
  final minutes = remaining ~/ 60;
  final seconds = remaining % 60;
  return (days: days, hours: hours, minutes: minutes, seconds: seconds);
}

int combineDisappearingSeconds({
  required int days,
  required int hours,
  required int minutes,
  required int seconds,
}) {
  return days * 86400 + hours * 3600 + minutes * 60 + seconds;
}
