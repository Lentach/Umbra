import 'dart:async';

import 'package:fireplace/providers/encryption_provider.dart';
import 'package:fireplace/services/device_link/link_ceremony_controller.dart';
import 'package:fireplace/services/device_list/device_authority_engine.dart';

/// A small fake of the server half the account lock talks to, shared by the
/// arming tests. It keeps ONE thing the real server keeps: whether an
/// enrolment row exists (and which DAK it carries), and answers
/// `checkOwnKeyBundle`, `getDeviceList` and `enrollDeviceAuthority` from it,
/// so a test reaches "enrolled, list verified" the way the app does instead of
/// setting controller fields by hand.
///
/// A second enrolment is refused `already_enrolled`, exactly like the server
/// (`device-list.service.ts`), even when it carries the same DAK.
class FakeLockServer {
  FakeLockServer({required this.userId});

  final int userId;

  /// Everything either emit seam sent, in order.
  final List<(String, dynamic)> emitted = [];

  /// The enrolment row as `getDeviceList` serves it; null = not enrolled.
  Map<String, dynamic>? authorization;

  /// False models a LOST answer to the enrolment (the row is still written).
  bool answersEnrol = true;

  /// False models a server (or socket) that never answers the status ask.
  bool answersStatus = true;

  /// False models a list answer that never arrives.
  bool answersList = true;

  /// Overrides the answer to the next enrolment (a refusal): the row is NOT
  /// written when set.
  Map<String, dynamic>? enrolRefusal;

  /// Called when an enrolment reaches the server.
  void Function()? onEnrol;

  /// The extra fields the status answer carries.
  Map<String, dynamic> statusExtras = const {};

  /// Events that reached [encryption]'s emit seam beyond the lock ones.
  void Function(String event, dynamic data)? otherEncryptionEvents;

  late EncryptionProvider encryption;
  late LinkCeremonyController controller;

  int get enrolments => [for (final e in emitted) e.$1]
      .where((e) => e == 'enrollDeviceAuthority')
      .length;

  List<String> get events => [for (final e in emitted) e.$1];

  void fromEncryption(String event, dynamic data) {
    emitted.add((event, data));
    if (event == 'checkOwnKeyBundle') {
      if (!answersStatus) return;
      scheduleMicrotask(
        () => encryption.onOwnKeyBundleStatus({
          'exists': true,
          'linkingEnabled': authorization != null,
          ...statusExtras,
        }),
      );
      return;
    }
    otherEncryptionEvents?.call(event, data);
  }

  void fromController(String event, dynamic data) {
    emitted.add((event, data));
    switch (event) {
      case 'enrollDeviceAuthority':
        onEnrol?.call();
        final payload = data as Map<String, dynamic>;
        final refusal = enrolRefusal;
        Map<String, dynamic> answer;
        if (refusal != null) {
          answer = refusal;
        } else if (authorization != null) {
          answer = const {'success': false, 'error': 'already_enrolled'};
        } else {
          authorization = authorizationFrom(payload);
          answer = const {'success': true, 'listVersion': 1};
        }
        if (answersEnrol) {
          scheduleMicrotask(() => controller.onDeviceAuthorityEnrolled(answer));
        }
      case 'getDeviceList':
        if (!answersList) return;
        scheduleMicrotask(
          () => controller.onDeviceList({
            'userId': userId,
            'authorization': authorization,
          }),
        );
    }
  }

  /// The row the server stores for an enrolment payload.
  static Map<String, dynamic> authorizationFrom(Map<String, dynamic> payload) =>
      {
        'dakPub': payload['dakPub'],
        'enrollmentSig': payload['enrollmentSig'],
        'listSignature': payload['listSignature'],
        'listCanonical': payload['listCanonical'],
        'enrollmentCreatedAt': payload['createdAt'],
        'listVersion': 1,
      };

  /// An enrolment of this account by ANOTHER install (a different DAK, the
  /// same identity), as the list serves it.
  static Map<String, dynamic> otherInstallAuthorization({
    required int userId,
    required dynamic identityKeyPair,
  }) {
    final payload = DeviceAuthorityEngine().mintEnrollment(
      userId: userId,
      identity: identityKeyPair,
      createdAtMs: 1755600000000,
      platform: 'web',
    );
    return authorizationFrom(payload);
  }
}

/// Completes once [done] holds, polling with real time (the unit tests here
/// run on real timers). Throws a [TimeoutException] when it never does.
Future<void> eventually(
  bool Function() done, {
  Duration limit = const Duration(seconds: 3),
}) async {
  final stop = DateTime.now().add(limit);
  while (!done()) {
    if (DateTime.now().isAfter(stop)) {
      throw TimeoutException('condition not reached', limit);
    }
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}
