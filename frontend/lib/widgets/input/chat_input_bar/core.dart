part of '../chat_input_bar.dart';

/// State every other composer part reads: the text field, the staged
/// attachment, the recording and sending flags, the cached providers and the
/// keyboard collapse guard.
mixin _ComposerCore on State<ChatInputBar> {
  /// Another one for the text of another chat and for what comes after an edit
  /// (`_showTypedText`).
  var _controller = TextEditingController();
  final _focusNode = FocusNode();

  bool _showActionPanel = false;

  MessagingProvider? _messagingProvider;
  // Cached for _handleVoiceSent, which can run after this State is unmounted
  // (RecordingController.stopAndSend deliberately outlives a mid-stop teardown).
  ConversationsProvider? _conversationsProvider;

  /// The account this composer sends for: the one its chat was opened under
  /// (null while the list did not know it yet).
  int? _ownUserId;

  // Set true (with a 600ms auto-clear) whenever the composer initiates a send /
  // deliberate refocus that may briefly blur+restore the IME. Gates the viewport
  // keyboard-collapse debounce — see composer_keyboard_signals.dart.
  Timer? _collapseGuardTimer;

  // Recording state mirrored from RecordingController via callback
  bool _isRecording = false;
  bool _isSendingVoice = false;

  // GlobalKey to access RecordingControllerState.buildRecordingBar() + methods.
  final _recordingKey = GlobalKey<RecordingControllerState>();

  // Staged media: a pasted or keyboard-inserted image only (Clipboard Phase
  // 2); paperclip picks send immediately and never stage. Chip renders above
  // the input row; _sendStaged() drains it honoring the media-then-caption
  // ordering contract (spec §3).
  final _attachment = ComposerAttachmentController();
  bool _isSendingStagedMedia = false;

  void _requestComposerFocus() {
    if (!mounted || !_focusNode.canRequestFocus) return;
    _focusBox();
  }

  /// The box has got the focus, or a finger left the composer while the box has
  /// it. The tap behind it was mostly not on the box: on "Reply", on send, on an
  /// X beside it, or on what closed a page or a sheet over the chat, where
  /// Flutter itself gives the focus back. It still owes its late mousedown, see
  /// [keepMessageBoxFocus].
  void _keepHeldFocus() {
    if (_focusNode.hasFocus) keepMessageBoxFocus();
  }

  /// Gives the box the focus, which brings the keyboard; or brings the keyboard
  /// back to a box that has it. Never both at once, see [showSoftKeyboard].
  void _focusBox() {
    if (_focusNode.hasFocus) {
      keepMessageBoxFocus();
      showSoftKeyboard(context);
    } else {
      _focusNode.requestFocus();
    }
  }

  /// No other screen lies over this one. Several composers can be mounted, for
  /// the same chat too: only the one on top is what the person looks at.
  bool get _onTop => ModalRoute.of(context)?.isCurrent ?? true;

  /// A reply or an edit begins: focus in this very gesture (iOS Safari opens
  /// the keyboard in no other) and again after the frame, when the message menu
  /// is gone.
  void _onTargetPicked() {
    if (!_onTop) return;
    _requestComposerFocus();
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _requestComposerFocus(),
    );
  }

  /// Restores the composer after a transient surface such as User Card closes.
  void focusComposer() => _requestComposerFocus();

  /// True when the active chat is no longer [conversationId] — a send now
  /// would go to the wrong chat. Callers check `mounted` first.
  bool _chatSwitchedFrom(int? conversationId) =>
      context.read<ConversationsProvider>().activeConversationId !=
      conversationId;

  /// True when this composer's account has signed out: a send that outlived
  /// the screen would go out from whoever is signed in now. The chat does not
  /// tell, the one with the same friend has the same id in every account.
  bool get _accountLeft {
    final own = _ownUserId;
    return own != null && _conversationsProvider?.currentUserId != own;
  }

  // Tells [ChatComposerViewport] a refocus is imminent so it defers collapsing
  // the keyboard inset (preserves the send-bounce flash guard). Auto-clears so a
  // subsequent genuine dismiss collapses immediately (no laggy gap on hide).
  // NOTE 2026-07-07: the iOS `_sendJustFired` fast-refocus that this guard
  // masked was deleted after the device probe proved it unobservable — the
  // DOM focus guard (load-bearing, see composer_keyboard_signals.dart) holds
  // focus through send taps. The guard stays as cheap cover for the edit /
  // staged / action-toggle paths the probe did not isolate.
  void _armComposerCollapseGuard() {
    composerKeyboardCollapseGuard.value = true;
    _collapseGuardTimer?.cancel();
    _collapseGuardTimer = Timer(const Duration(milliseconds: 600), () {
      composerKeyboardCollapseGuard.value = false;
    });
  }
}
