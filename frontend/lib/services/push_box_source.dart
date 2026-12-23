import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';

import '../utils/e2e_diag_log.dart';

import 'box/box_notifiers.dart';
import 'box/box_wire.dart';
import 'push_service.dart';
import 'web_push_bridge_stub.dart'
    if (dart.library.html) 'web_push_bridge_web.dart';

/// The app's push layer as box notifier registration sees it (E9): the Web
/// Push subscription on web, the FCM token on native.
///
/// A challenge code reaches the RUNNING app only — the push SW forwards it
/// to open pages, FCM's `onMessage` fires in the foreground — so no target
/// is offered while the page is hidden or the app is not resumed.
class PushBoxSource implements BoxPushSource {
  PushBoxSource({WebPushBridge? bridge})
    : _bridge = bridge ?? createWebPushBridge();

  final WebPushBridge _bridge;

  static bool get _firebase => Firebase.apps.isNotEmpty;

  @override
  Future<BoxPushTarget?> target() async {
    try {
      await PushService.signingOut;
      if (kIsWeb) {
        if (!_bridge.pageVisible) return null;
        final token = await _bridge.boxToken();
        return token == null
            ? null
            : (platform: NotifierPlatform.webpush, token: token);
      }
      if (!_firebase ||
          WidgetsBinding.instance.lifecycleState != AppLifecycleState.resumed) {
        return null;
      }
      final messaging = FirebaseMessaging.instance;
      final settings = await messaging.getNotificationSettings();
      if (settings.authorizationStatus != AuthorizationStatus.authorized &&
          settings.authorizationStatus != AuthorizationStatus.provisional) {
        return null;
      }
      final token = await messaging.getToken();
      return token == null ? null : (platform: NotifierPlatform.fcm, token: token);
    } on Object {
      return null;
    }
  }

  @override
  Stream<void> get targetChanged {
    if (kIsWeb) return _bridge.subscriptionChanged;
    if (!_firebase) return const Stream.empty();
    return FirebaseMessaging.instance.onTokenRefresh.map((_) {});
  }

  @override
  Stream<Uint8List> get challengeCodes {
    final raw = kIsWeb
        ? _bridge.boxChallengeCodes
        : _firebase
        ? FirebaseMessaging.onMessage
              .where((m) => m.data['type'] == 'notifier_challenge')
              .map((m) => m.data['code'])
        : const Stream.empty();
    return raw
        .map((code) => boxB64Decode(code, kBoxCodeBytes))
        .where((code) => code != null)
        .cast<Uint8List>();
  }

  /// The push SW's kept copy of a challenge code (web only), when it was
  /// pushed to [target]'s endpoint. Logs what the SW saw when the push came
  /// (`BOX_NOTIFIER_KEPT_CODE`): pages 0, or a page it saw and whose message
  /// never arrived, is why the code came by this road.
  @override
  Future<({Uint8List code, DateTime at})?> keptCode(
    BoxPushTarget target,
  ) async {
    try {
      final kept = await _bridge.takeKeptBoxCode();
      if (kept == null) return null;
      final code = boxB64Decode(kept.code, kBoxCodeBytes);
      final at = DateTime.fromMillisecondsSinceEpoch(kept.at);
      final ours =
          code != null &&
          target.platform == NotifierPlatform.webpush &&
          (jsonDecode(target.token) as Map)['endpoint'] == kept.endpoint;
      E2eDiagLog.add('BOX_NOTIFIER_KEPT_CODE', {
        'pages': kept.clients,
        'visible': kept.visible,
        'ageS': DateTime.now().difference(at).inSeconds,
        'ours': ours,
      });
      return ours ? (code: code, at: at) : null;
    } on Object {
      return null;
    }
  }
}
