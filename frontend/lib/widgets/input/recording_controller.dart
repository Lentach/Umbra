import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:provider/provider.dart';
import 'package:record/record.dart';

import '../../l10n/app_localizations.dart';
import '../../providers/conversations_provider.dart';
import '../../providers/messaging_provider.dart';
import '../../services/voice_audio_coordinator.dart';
import '../../theme/rpg_theme.dart';
import '../../utils/e2e_diag_log.dart';
import '../../utils/fragmented_mp4_duration.dart';
import '../../utils/page_load_nonce.dart';
import '../../utils/mic_permission_state_stub.dart'
    if (dart.library.html) '../../utils/mic_permission_state_web.dart'
    as mic_perm;
import '../../utils/recording_blob_url_stub.dart'
    if (dart.library.html) '../../utils/recording_blob_url_web.dart'
    as recording_blob;
import '../../utils/secure_context_stub.dart'
    if (dart.library.html) '../../utils/secure_context_web.dart'
    as secure_context;
import '../top_snackbar.dart';
import 'recording_waveform.dart';

/// Thrown by [_checkMicPermission] after showing the permission snackbar so
/// [startRecording] does not show a second generic error.
class MicRecordingPermissionDenied implements Exception {
  const MicRecordingPermissionDenied();
}

/// First encoder in [candidates] for which [isSupported] resolves true; falls
/// back to the LAST candidate (wav — `isEncoderSupported` is unconditionally
/// true for wav) when none match. Used to pick a MediaRecorder-backed web
/// encoder (aacLc → opus → wav) so recording avoids record_web's WAV/AudioWorklet
/// path, which drops samples and clips on mobile.
@visibleForTesting
Future<AudioEncoder> resolveSupportedEncoder(
  List<AudioEncoder> candidates,
  Future<bool> Function(AudioEncoder) isSupported,
) async {
  for (final e in candidates) {
    if (await isSupported(e)) return e;
  }
  return candidates.last;
}

/// Category for a recording-start error. Only used on the paths where `start()`
/// actually throws (the wav fallback + native); on the MediaRecorder path the
/// delegate swallows the error, so failures are detected via device enumeration
/// + `isRecording()` instead (see [RecordingControllerState.startRecording]).
@visibleForTesting
enum RecordingStartFailure { noMicrophone, permissionDenied, generic }

/// Best-effort classification of a thrown start error by its string form.
@visibleForTesting
RecordingStartFailure classifyRecordingStartError(Object error) {
  final s = error.toString().toLowerCase();
  if (s.contains('notfounderror') ||
      s.contains('requested device not found') ||
      s.contains('devices not found')) {
    return RecordingStartFailure.noMicrophone;
  }
  if (s.contains('notallowederror') ||
      s.contains('permissiondenied') ||
      s.contains('permission denied')) {
    return RecordingStartFailure.permissionDenied;
  }
  return RecordingStartFailure.generic;
}

/// Tap-to-toggle voice recording. Owns the `AudioRecorder` lifecycle and the
/// recording bar (trash + pulsing dot + timer + decorative waveform).
///
/// No gestures: the mic is a plain tap (the parent wires [onMicTap] so it can do
/// iOS-WebKit keyboard housekeeping before calling [startRecording]). Recording
/// ends only via [stopAndSend] / [cancelRecording] / the 120 s cap.
class RecordingController extends StatefulWidget {
  const RecordingController({
    super.key,
    required this.onVoiceSent,
    required this.onRecordingStateChanged,
    required this.onMicTap,
    required this.isSendingVoice,
  });

  /// Called when a voice message has been recorded and is ready to send.
  final Future<void> Function({
    required int duration,
    int? conversationId,
    String? localAudioPath,
    Uint8List? audioBytes,
  }) onVoiceSent;

  /// Notifies parent of [isRecording] changes so it can toggle the composer UI.
  final void Function(bool isRecording) onRecordingStateChanged;

  /// Idle mic tapped. Parent does iOS keyboard housekeeping, then calls
  /// [RecordingControllerState.startRecording]. Kept in the parent so this
  /// widget stays `FocusNode`-agnostic.
  final VoidCallback onMicTap;

  /// Whether a voice message is currently being uploaded/sent.
  final bool isSendingVoice;

  @override
  State<RecordingController> createState() => RecordingControllerState();
}

class RecordingControllerState extends State<RecordingController>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  MessagingProvider? _messagingProvider;
  ConversationsProvider? _conversationsProvider;

  /// Widget tests: drive [stopAndSend] / [cancelRecording] without hardware.
  @visibleForTesting
  bool testSkipHardware = false;

  /// Session cache: once the OS mic permission is granted we never re-request
  /// it (native). Reduces the re-prompt churn the user reported.
  static bool _micPermissionGranted = false;

  // ── recording state ──
  bool _isRecording = false;
  AudioRecorder? _audioRecorder;
  String? _recordingPath;
  Timer? _recordingTimer;
  DateTime? _recordingStartTime;

  /// Re-entrancy: true from the first line of [startRecording] until start
  /// resolves/fails. A second tap during the async start window is a no-op —
  /// this is the load-bearing half of the double-start guard (the parent's
  /// `IgnorePointer` covers only the post-start window).
  bool _isStarting = false;

  /// Re-entrancy across [stopAndSend] / [cancelRecording] / the 120 s timer,
  /// all reachable as discrete taps in the same frame.
  bool _isStopping = false;

  /// Widget tests: what a stopped recording's URL is released through. The
  /// real release is web-only (`URL.revokeObjectURL`), which no host test can
  /// reach. Non-null only under test.
  @visibleForTesting
  static void Function(String url)? debugRevokeOverride;

  /// Frees the audio a stopped recording holds (A3-CMP-08). On the web
  /// `recorder.stop()` returns a blob URL whose bytes stay in page memory until
  /// it is revoked: every voice note — sent, deleted with the trash button or
  /// dropped as too short — kept its audio until the page reloaded. A no-op
  /// off the web, where the same value is a file path the caller deletes.
  static void _releaseRecordingBlob(String? url) {
    if (url == null || url.isEmpty) return;
    (debugRevokeOverride ?? recording_blob.revokeRecordingBlobUrl)(url);
  }

  /// A recording was discarded because the app went away; the user is told
  /// when it comes back ([_announceDiscardedWhileAway]).
  bool _discardedWhileAway = false;

  /// The chat the running recording started in. The composer is shared
  /// across chats on the desktop split view, so the open chat can change
  /// under a recording: the note, its 120 s auto-send and the "recording…"
  /// signal all belong to THIS chat, never to the one open when they fire.
  /// Null when no chat was open at the start (the resume reassert opens it a
  /// moment later): such a recording belongs to no chat yet, is never
  /// discarded for a chat opening, and goes to the chat open at stop.
  int? _recordingConversationId;

  // ── decorative animation (dot pulse + timer rebuild + waveform sweep) ──
  late final AnimationController _waveformController;

  // ── public getters ──
  bool get isRecording => _isRecording;
  @visibleForTesting
  bool get isStarting => _isStarting;

  /// Discards clips shorter than this (silent — accidental fast taps).
  static const int kMinVoiceRecordingMs = 500;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _cacheProvidersFromContext();
  }

  void _cacheProvidersFromContext() {
    try {
      _messagingProvider ??= context.read<MessagingProvider>();
      if (_conversationsProvider == null) {
        _conversationsProvider = context.read<ConversationsProvider>();
        _conversationsProvider!.addListener(_onConversationsChanged);
      }
    } on ProviderNotFoundException {
      // RecordingController unit tests may omit the provider tree.
    }
  }

  /// The open chat is no longer the one this recording started in. A
  /// recording that started with no chat open has none to leave.
  bool get _recordingLeftItsChat =>
      _isRecording &&
      !_isStopping &&
      _recordingConversationId != null &&
      _conversationsProvider?.activeConversationId != _recordingConversationId;

  /// A recording is DISCARDED, not sent, when the open chat changes: the
  /// provider sends into the open chat, and a note for another chat would
  /// land in this chat's list. [cancelRecording] stops the signal for the
  /// original chat and tells the user. Deferred a microtask: this runs inside
  /// the provider's notification.
  void _onConversationsChanged() {
    if (!_recordingLeftItsChat) return;
    scheduleMicrotask(() {
      if (mounted && _recordingLeftItsChat) unawaited(cancelRecording());
    });
  }

  /// A recording is DISCARDED when the app goes to the background (owner
  /// 2026-11-26): after a call or a screen lock the wall-clock 120 s timer
  /// would otherwise send a note the user never confirmed, over the cap.
  /// Only `paused` / `hidden` count: `inactive` is a web tab losing focus or
  /// a system dialog (the microphone permission prompt). A start still in
  /// flight has no recording to discard here; [startRecording] reads the
  /// state once the recorder is up and discards then.
  ///
  /// The "canceled" notice is shown on `resumed`, not now: its 2.5 s timer
  /// would expire while nobody can see it.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _announceDiscardedWhileAway();
      return;
    }
    if (state != AppLifecycleState.paused &&
        state != AppLifecycleState.hidden) {
      return;
    }
    if (_isRecording && !_isStopping) {
      _discardedWhileAway = true;
      unawaited(cancelRecording(announce: false));
    }
  }

  bool get _appIsAway {
    final state = WidgetsBinding.instance.lifecycleState;
    return state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden;
  }

  void _announceDiscardedWhileAway() {
    if (!_discardedWhileAway) return;
    _discardedWhileAway = false;
    if (!mounted) return;
    showTopSnackBar(
      context,
      AppLocalizations.of(context).snackbarVoiceRecordingCanceled,
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    // Do NOT repeat() here — only while recording (idle spin wastes frames on web).
    _waveformController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
    );
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _conversationsProvider?.removeListener(_onConversationsChanged);
    _waveformController.dispose();
    _recordingTimer?.cancel();
    _recordingTimer = null;
    if (_isStopping) {
      // stopAndSend / cancelRecording is suspended on recorder.stop(): it owns
      // the recorder and the recording file, and it keeps running past this
      // teardown. Releasing here would delete the very file the pending send is
      // about to read, losing the voice note with no bubble and no error.
      super.dispose();
      return;
    }
    if (_isRecording || _isStarting) {
      _messagingProvider?.setIsRecordingVoice(false);
      _emitRecordingVoiceToRecipient(false);
      unawaited(_releaseRecorderSilently());
    } else {
      final recorder = _audioRecorder;
      _audioRecorder = null;
      recorder?.dispose();
    }
    super.dispose();
  }

  // ── permission ──
  Future<void> _checkMicPermission() async {
    if (kIsWeb || !(Platform.isAndroid || Platform.isIOS)) return;
    if (_micPermissionGranted) return;
    final current = await Permission.microphone.status;
    if (current.isGranted) {
      _micPermissionGranted = true;
      return;
    }
    final status = await Permission.microphone.request();
    if (status.isGranted) {
      _micPermissionGranted = true;
      return;
    }
    if (status.isDenied || status.isPermanentlyDenied) {
      if (!mounted) return;
      showTopSnackBar(
        context,
        AppLocalizations.of(context).snackbarMicrophonePermissionRequired,
      );
      throw const MicRecordingPermissionDenied();
    }
  }

  // ── recording lifecycle ──
  Future<void> _releaseRecorderSilently() async {
    _recordingTimer?.cancel();
    _recordingTimer = null;
    _recordingStartTime = null;
    if (_waveformController.isAnimating) _waveformController.stop();
    final recorder = _audioRecorder;
    _audioRecorder = null;
    if (recorder != null) {
      try {
        _releaseRecordingBlob(await recorder.stop());
      } catch (_) {}
      try {
        await recorder.dispose();
      } catch (_) {}
    }
    final path = _recordingPath;
    _recordingPath = null;
    if (!kIsWeb && path != null) {
      try {
        final file = File(path);
        if (await file.exists()) await file.delete();
      } catch (_) {}
    }
  }

  void _showNotSentSnackBar(String message) {
    if (!mounted) return;
    showTopSnackBar(context, message);
  }

  /// [setState] that degrades to a plain field write once the State is gone.
  ///
  /// [stopAndSend] must run to completion after a mid-stop teardown so the
  /// recording still reaches [RecordingController.onVoiceSent]; an unguarded
  /// setState would throw there and skip the dispatch entirely.
  void _setStateIfMounted(VoidCallback fn) {
    if (mounted) {
      setState(fn);
    } else {
      fn();
    }
  }

  /// Through [MessagingProvider.sendRecordingVoiceIndicator], which sends
  /// nothing to a box-covered peer (decision 33, like typing). Always to the
  /// chat the recording started in, so "stopped" reaches the chat that was
  /// told "recording…".
  void _emitRecordingVoiceToRecipient(bool isRecording) {
    final convs = _conversationsProvider;
    final messaging = _messagingProvider;
    if (convs == null || messaging == null) return;
    final convId = _recordingConversationId;
    if (convId == null) return;
    final conv = convs.getConversationById(convId);
    if (conv == null) return;
    messaging.sendRecordingVoiceIndicator(
      convs.getOtherUserId(conv),
      convId,
      isRecording: isRecording,
    );
  }

  /// Public: idle mic tapped. Parent ([ChatInputBar._onMicTap]) calls this after
  /// iOS keyboard housekeeping.
  Future<void> startRecording() async {
    if (_isRecording || _isStarting || _isStopping || widget.isSendingVoice) {
      return;
    }
    _isStarting = true;
    VoiceAudioCoordinator.instance.pauseActive();
    final messaging = context.read<MessagingProvider>();
    if (kIsWeb) {
      final permState = await mic_perm.queryMicPermissionState();
      E2eDiagLog.add('mic.start', {
        'loadNonce': kPageLoadNonce,
        'permState': permState,
      });
    }
    try {
      await _checkMicPermission();
      if (!mounted) return;

      _audioRecorder = AudioRecorder();

      if (kIsWeb && !secure_context.isWebSecureContext()) {
        if (mounted) {
          showTopSnackBar(
            context,
            AppLocalizations.of(context)
                .snackbarVoiceRecordingRequiresSecureContext,
          );
        }
        await _releaseRecorderSilently();
        return;
      }

      // Web: pick a MediaRecorder-backed encoder (aacLc → opus → wav by browser
      // support). wav routes to record_web's AudioWorklet path, which drops
      // samples + clips the tail on mobile; aacLc/opus route to the native
      // MediaRecorder. Native keeps aacLc (.m4a).
      final encoder = kIsWeb
          ? await resolveSupportedEncoder(
              const [AudioEncoder.aacLc, AudioEncoder.opus, AudioEncoder.wav],
              _audioRecorder!.isEncoderSupported,
            )
          : AudioEncoder.aacLc;
      if (!mounted) {
        await _releaseRecorderSilently();
        return;
      }

      // Web no-mic pre-check: MediaRecorderDelegate swallows a no-device
      // getUserMedia error, so detect it deterministically before starting.
      if (kIsWeb) {
        final inputs = await _audioRecorder!.listInputDevices();
        if (!mounted) {
          await _releaseRecorderSilently();
          return;
        }
        if (inputs.isEmpty) {
          showTopSnackBar(
            context,
            AppLocalizations.of(context).snackbarNoMicrophoneFound,
          );
          await _releaseRecorderSilently();
          return;
        }
      }

      if (kIsWeb) {
        final ext = switch (encoder) {
          AudioEncoder.aacLc => 'm4a',
          AudioEncoder.opus => 'webm',
          _ => 'wav',
        };
        _recordingPath = 'voice_${DateTime.now().millisecondsSinceEpoch}.$ext';
      } else {
        final tempDir = await getTemporaryDirectory();
        _recordingPath =
            '${tempDir.path}/voice_${DateTime.now().millisecondsSinceEpoch}.m4a';
        if (!mounted) {
          await _releaseRecorderSilently();
          return;
        }
      }

      await _audioRecorder!.start(
        RecordConfig(
          encoder: encoder,
          bitRate: 128000,
          sampleRate: 44100,
          numChannels: 1,
        ),
        path: _recordingPath!,
      );
      if (!mounted) {
        await _releaseRecorderSilently();
        return;
      }

      // Web start-failure post-check: MediaRecorderDelegate.start() swallows a
      // denied/blocked getUserMedia error and resolves anyway. If recording did
      // not actually engage, surface it instead of starting a fake session.
      if (kIsWeb && !await _audioRecorder!.isRecording()) {
        if (mounted) {
          showTopSnackBar(
            context,
            AppLocalizations.of(context).snackbarMicrophonePermissionDenied,
          );
        }
        await _releaseRecorderSilently();
        return;
      }

      // The app went away while the recorder was opening (Home, power key):
      // `paused` / `hidden` arrived with no recording to discard yet, and a
      // live one would be auto-sent by the 120 s timer with nobody there.
      // The CURRENT state decides, not a latched event: a `paused` that is
      // already over, and `inactive` (the permission prompt), keep it.
      if (_appIsAway) {
        _discardedWhileAway = true;
        await _releaseRecorderSilently();
        return;
      }

      _recordingStartTime = DateTime.now();
      messaging.setIsRecordingVoice(true);
      _recordingConversationId = _conversationsProvider?.activeConversationId;
      _emitRecordingVoiceToRecipient(true);
      _waveformController.repeat();

      setState(() => _isRecording = true);
      widget.onRecordingStateChanged(true);
      if (!kIsWeb) HapticFeedback.lightImpact();

      // Auto-stop at 120 s. Display driven by _waveformController, not this timer.
      _recordingTimer = Timer.periodic(const Duration(seconds: 1), (timer) {
        if (!mounted || _recordingStartTime == null) return;
        final elapsed =
            DateTime.now().difference(_recordingStartTime!).inSeconds;
        if (elapsed >= 120) stopAndSend();
      });
    } on MicRecordingPermissionDenied {
      await _releaseRecorderSilently();
    } catch (e) {
      await _releaseRecorderSilently();
      if (mounted) {
        final l10n = AppLocalizations.of(context);
        final msg = switch (classifyRecordingStartError(e)) {
          RecordingStartFailure.noMicrophone => l10n.snackbarNoMicrophoneFound,
          RecordingStartFailure.permissionDenied =>
              l10n.snackbarMicrophonePermissionDenied,
          RecordingStartFailure.generic =>
              l10n.snackbarFailedToStartRecording,
        };
        showTopSnackBar(context, msg);
        debugPrint('Recording error: $e');
      }
    } finally {
      _isStarting = false;
    }
  }

  /// Public: tap send. Stops, applies the 500 ms min (silent), uploads.
  ///
  /// Runs to completion even when the State is torn down mid-stop (back
  /// navigation, or the unfriend/block auto-pop in ChatDetailScreen): the
  /// callbacks and the conversation id are captured before the first await, and
  /// every setState degrades to a plain field write once unmounted.
  Future<void> stopAndSend() async {
    if (!_isRecording || _isStopping) return;
    if (_audioRecorder == null && !testSkipHardware) return;
    // The open chat changed under the recording (the 120 s timer, or a tap
    // that beat the switch's own discard): never send it to the chat now
    // open.
    if (_recordingLeftItsChat) {
      await cancelRecording();
      return;
    }
    _isStopping = true;

    final l10n = AppLocalizations.of(context);
    final messaging = _messagingProvider ?? context.read<MessagingProvider>();
    messaging.setIsRecordingVoice(false);
    _emitRecordingVoiceToRecipient(false);
    final onVoiceSent = widget.onVoiceSent;
    final onRecordingStateChanged = widget.onRecordingStateChanged;
    // The chat the recording started in: ChatDetailScreen.dispose clears
    // activeConversationId, so a send that outlives the screen has to carry
    // the id captured here. A recording that started with no chat open goes
    // to the chat open now.
    final conversationId = _recordingConversationId ??
        _conversationsProvider?.activeConversationId;
    _recordingTimer?.cancel();
    _recordingTimer = null;
    if (_waveformController.isAnimating) _waveformController.stop();

    String? path;
    final recorder = _audioRecorder;
    _audioRecorder = null;
    if (recorder != null) {
      // Best-effort teardown: if stop()/dispose() throws (hardware quirk), we
      // must still fall through so the finally resets _isStopping and the bar
      // doesn't wedge. A null path routes to the failed-to-read branch below.
      try {
        path = await recorder.stop();
      } catch (_) {}
      try {
        await recorder.dispose();
      } catch (_) {}
    }

    _setStateIfMounted(() => _isRecording = false);
    onRecordingStateChanged(false);

    final durationMs = _recordingStartTime != null
        ? DateTime.now().difference(_recordingStartTime!).inMilliseconds
        : 0;
    final durationSeconds = (durationMs + 999) ~/ 1000;
    _recordingStartTime = null;

    try {
      if (durationMs < kMinVoiceRecordingMs) {
        // Silent discard — too-short clips are accidental double-taps.
        if (!kIsWeb && path != null) {
          try {
            final file = File(path);
            if (await file.exists()) await file.delete();
          } catch (_) {}
        }
        _setStateIfMounted(() => _recordingPath = null);
        return;
      }

      if (testSkipHardware) {
        await onVoiceSent(
          duration: durationSeconds,
          conversationId: conversationId,
        );
        _setStateIfMounted(() => _recordingPath = null);
        return;
      }

      if (path == null) {
        _showNotSentSnackBar(l10n.snackbarFailedToReadRecording);
        _setStateIfMounted(() => _recordingPath = null);
        return;
      }

      if (kIsWeb) {
        try {
          final response = await http.get(Uri.parse(path));
          if (response.statusCode == 200) {
            await onVoiceSent(
              duration: durationSeconds,
              conversationId: conversationId,
              // A browser's MP4 recording claims only its first fragment's
              // length; Android's player reads that and shows 0:00/0:00.
              audioBytes: withFragmentedMp4Duration(response.bodyBytes),
            );
          } else {
            _showNotSentSnackBar(l10n.snackbarFailedToReadRecording);
          }
        } catch (e) {
          _showNotSentSnackBar(l10n.snackbarFailedToReadRecording);
          debugPrint('Read voice blob error: $e');
        }
      } else {
        final file = File(path);
        if (await file.exists()) {
          await onVoiceSent(
            duration: durationSeconds,
            conversationId: conversationId,
            localAudioPath: path,
          );
        } else {
          _showNotSentSnackBar(l10n.snackbarFailedToReadRecording);
        }
      }

      _setStateIfMounted(() => _recordingPath = null);
    } finally {
      // After the blob was read (sent, too short or failed alike).
      _releaseRecordingBlob(path);
      _isStopping = false;
    }
  }

  /// Public: tap trash. Discards the in-progress recording.
  ///
  /// [announce] false leaves the "canceled" notice to the caller: a discard
  /// while the app is away is announced on return ([_discardedWhileAway]).
  Future<void> cancelRecording({bool announce = true}) async {
    if (!_isRecording || _isStopping) return;
    if (_audioRecorder == null && !testSkipHardware) return;
    _isStopping = true;

    final canceledMessage =
        AppLocalizations.of(context).snackbarVoiceRecordingCanceled;
    final messaging = _messagingProvider ?? context.read<MessagingProvider>();
    final onRecordingStateChanged = widget.onRecordingStateChanged;
    messaging.setIsRecordingVoice(false);
    _emitRecordingVoiceToRecipient(false);
    _recordingTimer?.cancel();
    _recordingTimer = null;
    _recordingStartTime = null;
    if (_waveformController.isAnimating) _waveformController.stop();

    final recorder = _audioRecorder;
    _audioRecorder = null;
    try {
      if (recorder != null) {
        // Best-effort teardown — a throwing stop()/dispose() must not strand
        // _isStopping/_isRecording and wedge the recording bar.
        try {
          _releaseRecordingBlob(await recorder.stop());
        } catch (_) {}
        try {
          await recorder.dispose();
        } catch (_) {}
      }

      if (!kIsWeb && _recordingPath != null) {
        try {
          final file = File(_recordingPath!);
          if (await file.exists()) await file.delete();
        } catch (_) {}
      }

      _setStateIfMounted(() {
        _isRecording = false;
        _recordingPath = null;
      });
      onRecordingStateChanged(false);
      if (announce) _showNotSentSnackBar(canceledMessage);
    } finally {
      _isStopping = false;
    }
  }

  // ── helpers ──
  String _formatRecordingDuration(int seconds) {
    final minutes = seconds ~/ 60;
    final secs = seconds % 60;
    return '$minutes:${secs.toString().padLeft(2, '0')}';
  }

  // ── build (trailing-slot mic) ──
  @override
  Widget build(BuildContext context) {
    if (widget.isSendingVoice) {
      return const Padding(
        padding: EdgeInsets.all(12.0),
        child: SizedBox(
          width: 22,
          height: 22,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    }

    final isDark = RpgTheme.isDark(context);
    return SizedBox(
      width: 48,
      height: 48,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: widget.onMicTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Icon(
            Icons.mic_none,
            size: 22,
            color: isDark ? RpgTheme.mutedDark : RpgTheme.textSecondaryLight,
          ),
        ),
      ),
    );
  }

  // ── recording bar (called by ChatInputBar's Expanded slot) ──
  Widget buildRecordingBar(BuildContext context) {
    final isDark = RpgTheme.isDark(context);
    final fc = FireplaceColors.of(context);
    final l10n = AppLocalizations.of(context);

    return AnimatedBuilder(
      animation: _waveformController,
      builder: (context, _) {
        final sec = _recordingStartTime != null
            ? DateTime.now().difference(_recordingStartTime!).inSeconds
            : 0;
        return Semantics(
          label: l10n.voiceRecordingSemanticsLabel(
            _formatRecordingDuration(sec),
          ),
          child: Container(
            height: 48,
            padding: const EdgeInsets.only(left: 4, right: 16),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              border: Border.all(color: fc.tabBorder),
              color: fc.inputBg,
            ),
            child: Row(
              children: [
                Semantics(
                  button: true,
                  label: l10n.voiceRecordingDiscard,
                  child: IconButton(
                    onPressed: cancelRecording,
                    padding: EdgeInsets.zero,
                    constraints:
                        const BoxConstraints(minWidth: 44, minHeight: 44),
                    icon: const Icon(
                      Icons.delete_outline,
                      color: Colors.red,
                      size: 24,
                    ),
                  ),
                ),
                Container(
                  width: 12,
                  height: 12,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: Colors.red.withValues(
                      alpha: 0.7 + (_waveformController.value * 0.3),
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  _formatRecordingDuration(sec),
                  style: RpgTheme.bodyFont(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: isDark ? Colors.white : Colors.black87,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: RecordingWaveform(
                    progress: _waveformController.value,
                    color: (isDark ? Colors.white : Colors.black87)
                        .withValues(alpha: 0.45),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  // ── test hooks ──

  /// Widget tests: enter active recording without mic hardware.
  @visibleForTesting
  void simulateRecordingForTest({Duration elapsed = Duration.zero}) {
    _recordingStartTime = DateTime.now().subtract(elapsed);
    _recordingConversationId = _conversationsProvider?.activeConversationId;
    setState(() => _isRecording = true);
    widget.onRecordingStateChanged(true);
  }

  /// Widget tests: force the re-entrancy flag to assert the no-op guard.
  @visibleForTesting
  void debugSetStartingForTest(bool value) {
    _isStarting = value;
  }
}
