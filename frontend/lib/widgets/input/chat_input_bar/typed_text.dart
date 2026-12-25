part of '../chat_input_bar.dart';

/// The chat's own text in the field. It is kept with its chat as it is typed
/// (`ConversationsProvider.typedText`) and stands there again when the chat is
/// opened, when the pane comes back to it, and when an edit ends. While a
/// message is edited the field holds the EDIT, which is never kept.
mixin _ComposerTypedText on _ComposerCore {
  /// The message whose text the field took over, until its edit ends.
  MessageModel? _lastEditingMessage;

  /// The field's text as last seen or put there here. A caret that moves is no
  /// news, and neither is a text the app gives back: nobody is typing.
  String _seenText = '';

  /// The message that is edited in THIS chat. When the pane changes its chat,
  /// the target of the last one stands until the new rows are read.
  MessageModel? _editTarget(MessagingProvider messaging) {
    final editing = messaging.editingMessage;
    return editing?.conversationId == widget.conversationId ? editing : null;
  }

  Timer? _typingDebounceTimer;

  void _onFieldChanged() {
    final text = _controller.text;
    if (text == _seenText) return;
    _seenText = text;
    if (_lastEditingMessage == null && !_accountLeft) {
      _conversationsProvider?.keepTypedText(widget.conversationId, text);
    }
    if (text.trim().isEmpty) return;
    _typingDebounceTimer?.cancel();
    _typingDebounceTimer = Timer(const Duration(milliseconds: 300), () {
      if (mounted && !_chatSwitchedFrom(widget.conversationId)) {
        context.read<MessagingProvider>().emitTyping();
      }
    });
  }

  /// Puts the chat's own text into the field, on a controller of its own: the
  /// undo history stays with the last one, so that Ctrl+Z brings back neither
  /// the words of an edit nor, after [otherChat], those of another chat.
  void _showTypedText({bool otherChat = false}) {
    final text =
        _conversationsProvider?.typedText(widget.conversationId) ?? '';
    if (!otherChat && _controller.text == text) return;
    final last = _controller;
    _seenText = text;
    _controller = TextEditingController.fromValue(
      TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      ),
    )..addListener(_onFieldChanged);
    setState(() {});
    // The field lets go of it in this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => last.dispose());
  }

  /// The kept text changed without this field: its chat was cleared, the
  /// account left, or a caption came back.
  void _onConversationsChanged() {
    if (mounted && _lastEditingMessage == null) _showTypedText();
  }
}
