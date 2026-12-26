import 'dart:convert';

import 'package:clock/clock.dart';
import 'package:crypto/crypto.dart' show sha256;

import '../../utils/e2e_envelope.dart';
import '../encryption/content_kv.dart';
import 'signal_port.dart';

/// A pin, an edit or a reaction of ours that some device has not taken yet
/// (decision 170).
class KeptAction {
  KeptAction({
    required this.key,
    required this.conversationId,
    required this.peer,
    required DateTime at,
    required this.ttl,
    required this.identity,
    required this.jsons,
    required this.copyJsons,
    this.note = const {},
    this.was,
  }) : at = DateTime.fromMillisecondsSinceEpoch(
         at.millisecondsSinceEpoch,
         isUtc: true,
       );

  /// Null for a shape this build cannot read.
  static KeptAction? _read(Map<String, dynamic> entry) {
    if (entry case {
      'c': final int conversationId,
      'at': final int at,
      _bodyKey: {
        'key': final String key,
        'peer': final int peer,
        'j': final List<dynamic> jsons,
        'cp': final List<dynamic> copies,
        'to': final List<dynamic> peerDevices,
        'got': final bool reached,
        'out': final bool out,
        'note': final Map<String, dynamic> note,
      },
    }) {
      final body = entry[_bodyKey] as Map<String, dynamic>;
      final siblings = body['own'];
      final identity = body['idk'];
      final ttl = entry['ttl'];
      return KeptAction(
          key: key,
          conversationId: conversationId,
          peer: peer,
          at: DateTime.fromMillisecondsSinceEpoch(at, isUtc: true),
          ttl: ttl is int ? ttl : null,
          identity: identity is String ? identity : null,
          jsons: [...jsons.whereType<String>()],
          copyJsons: [...copies.whereType<String>()],
          note: note,
        )
        ..peerDevices = {...peerDevices.whereType<int>()}
        ..siblings = siblings is List<dynamic>
            ? {...siblings.whereType<int>()}
            : null
        ..reached = reached
        ..out = out
        ..stood = true
        ..onDevice = true;
    }
    return null;
  }

  static const String _bodyKey = 'act';

  Map<String, Object?> _entry() => {
    'c': conversationId,
    'at': at.millisecondsSinceEpoch,
    'ttl': ?ttl,
    _bodyKey: {
      'key': key,
      'peer': peer,
      'j': jsons,
      'cp': copyJsons,
      'to': peerDevices.toList(),
      'own': ?siblings?.toList(),
      'idk': ?identity,
      'got': reached,
      'out': out,
      'note': note,
    },
  };

  /// What it is an action of: a newer one of the same key takes its place.
  final String key;
  final int conversationId;
  final int peer;

  /// When the person tapped, in whole ms: the time every device judges it by.
  final DateTime at;

  /// How many seconds after [at] its message is gone; null = it stays.
  final int? ttl;

  /// The friend's account identity when the person tapped (base64); null = not
  /// known: none was pinned, or a build that did not write it kept this.
  final String? identity;

  /// Whether it brings the friend words of ours: an edit does, whole.
  late final bool hasWords = jsons.any(
    (json) => E2eEnvelope.parseAction(json)?.type == E2eEnvelope.typeEdit,
  );

  static const Duration _life = Duration(days: 30);

  /// Its message is gone at [now], or it waited for 30 days.
  bool isOver(DateTime now) => !now.isBefore(
    at.add(switch (ttl) {
      final int seconds => Duration(seconds: seconds),
      null => _life,
    }),
  );

  /// Its envelopes as first built, but for the account's list info, which is
  /// that of the moment they go, and their copies for our other devices.
  /// More than one only for a reaction taken off that may stand at the friend
  /// as one of several emoji: each `off` names one.
  final List<String> jsons;
  final List<String> copyJsons;

  /// Whether a device of the friend took it, or none is to get it any more
  /// that has not. Until then it goes to every device the friend has by the
  /// time it goes, and from then on to [peerDevices], those that still lack it.
  bool reached = false;
  Set<int> peerDevices = const {};

  /// Our other devices that still lack its copy; null = it did not go yet, and
  /// goes to each there is by then.
  Set<int>? siblings;

  /// Whether a frame of it, or of one whose place it took, may have left.
  bool out = false;

  /// What its message had when the person tapped; not kept on the device.
  final Object? was;

  /// What its message has again once it is undone: [was], or, where that is the
  /// work of an older one that never went, what was before that one.
  Object? get undone => switch (_before) {
    final older? when older.refused || !older.out => older.undone,
    _ => was,
  };

  /// It was refused, and is undone.
  bool refused = false;

  /// Whether it, or one whose place it took, stands already: the person was
  /// told that it goes out, so a refusal does not undo it any more.
  bool get stood => _stood || (_before?.stood ?? false);
  set stood(bool stands) {
    _stood = stands;
    if (stands) _before = null;
  }

  bool _stood = false;
  KeptAction? _before;

  /// It takes the place of [older].
  void replace(KeptAction older) {
    older.replaced = true;
    out = out || older.out;
    _before = older;
  }

  /// A newer one has its place.
  bool replaced = false;

  /// What `ActionSender` keeps of the state before it.
  final Map<String, Object?> note;

  /// Whether it was found on the device.
  bool onDevice = false;

  /// Its name there. The key names a message, and names are not sealed.
  late final String name =
      'act_${sha256.convert(utf8.encode(key)).toString().substring(0, 32)}';
}

/// Where our own pins, edits and reactions wait that some device has not
/// taken yet (decision 170), so that they outlive the app.
///
/// They lie in the drawer of the messages that did not go out
/// (`e2e_<uid>_boxunsent_v1_<name>`, decision 104) and share its rules: sealed
/// like the messages, gone with their chat, at a sign-out, with "delete all",
/// at `at + ttl` and after 30 days. An entry holds `c`, `at`, `ttl` and one
/// field more. It must never hold `w`, `type`, `content` or `q` at its top: a
/// reader of that drawer, an older release's too, takes an entry with them for
/// a message, and shows or SENDS it.
class KeptActions {
  KeptActions({
    required MessageRows rows,
    required Future<ContentKv> Function() open,
  }) : _rows = rows,
       _open = open;

  final MessageRows _rows;
  final Future<ContentKv> Function() _open;

  /// Whether the records are open: only then has a kept action a row to be
  /// shown on.
  bool get recordsOpen => _rows.recordsOpen;

  /// One at a time, in the order asked: a look and the drop it decides never
  /// have a newer action's write between them.
  Future<void> _last = Future.value();
  Future<T> _inTurn<T>(Future<T> Function() run) {
    final turn = _last.then((_) => run());
    _last = turn.then((_) {}, onError: (Object _) {});
    return turn;
  }

  /// Every action kept for account [own], by name; those whose time is over go.
  /// Throws when the store cannot be read: that is no "none".
  Future<Map<String, KeptAction>> all(int own) => _inTurn(() async {
    final held = await _read(own);
    final now = clock.now();
    for (final MapEntry(:key, :value) in held.entries.toList()) {
      if (!value.isOver(now)) continue;
      held.remove(key);
      await _rows.dropBoxUnsent(own, key);
    }
    return held;
  });

  /// What lies there, whatever its time.
  Future<Map<String, KeptAction>> _read(int own) async {
    final kv = await _open();
    // Null: [ContentKv.getString] is the truth already. Never a `reload` here,
    // which would refill the cache under another write.
    final truth = await kv.authoritativeSnapshot();
    final drawer = 'e2e_${own}_boxunsent_v1_';
    final held = <String, KeptAction>{};
    for (final key in [...truth?.keys ?? kv.getKeys()]) {
      if (!key.startsWith('${drawer}act_')) continue;
      final name = key.substring(drawer.length);
      final raw = truth == null ? kv.getString(key) : truth[key];
      final KeptAction? action;
      try {
        action = raw is String
            ? KeptAction._read(jsonDecode(raw) as Map<String, dynamic>)
            : null;
      } on Object {
        // A value whose key is not there now: it may come back.
        continue;
      }
      if (action != null) held[name] = action;
    }
    return held;
  }

  /// Keeps [action] as it is now, unless [still] says no when its turn comes
  /// (it was dropped, or a sign-out swept the drawer meanwhile). Notes in
  /// [action] whether the device has it: one the store refused lives in RAM
  /// alone.
  Future<void> put(int own, KeptAction action, bool Function() still) {
    final entry = action._entry();
    return _inTurn(() async {
      if (!still()) return;
      await _rows.saveBoxUnsent(own, action.name, entry);
      if (action.onDevice) return;
      try {
        final held = (await _read(own))[action.name];
        action.onDevice = held?.at.isAtSameMomentAs(action.at) ?? false;
      } on Object {
        // Not to be read: nobody may take that for "gone".
      }
    });
  }

  /// [action] is over: it goes, unless a newer one of another tab lies there
  /// under its name.
  Future<void> drop(int own, KeptAction action) => _inTurn(() async {
    final held = (await _read(own))[action.name];
    if (held == null || held.at.isAfter(action.at)) return;
    await _rows.dropBoxUnsent(own, action.name);
  });
}
