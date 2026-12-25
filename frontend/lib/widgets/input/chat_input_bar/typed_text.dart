part of '../chat_input_bar.dart';

/// The field shows what stands typed in its chat
/// (`ConversationsProvider.typedText`): the chat's own text or, while one of
/// its messages is edited, the words of that edit. Every change is kept there
/// as it is typed, and shown again when the chat is opened, when the pane comes
/// back to it, and when an edit begins or ends.
mixin _ComposerTypedText on _ComposerCore {
  /// The message that was edited here when the field was last filled.
  int? _editedId;

  /// The field's text as last seen or put there here. A caret that moves is no
  /// news, and neither is a text the app gives back: nobody is typing.
  String _seenText = '';

  Timer? _typingDebounceTimer;

  void _onFieldChanged() {
    final text = _controller.text;
    if (text == _seenText) return;
    _seenText = text;
    if (!_accountLeft) {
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

  /// Puts what stands typed in this chat into the field. The text of
  /// [otherChat] and the chat's own after an edit get a controller of their
  /// own: the undo history stays with the last one, so that Ctrl+Z brings back
  /// neither the words of the other chat nor those of the edit.
  void _showTypedText({bool otherChat = false}) {
    final convs = _conversationsProvider;
    final text = convs?.typedText(widget.conversationId) ?? '';
    final editedId = convs?.editedIn(widget.conversationId)?.id;
    final another = otherChat || editedId != _editedId;
    _editedId = editedId;
    if (!another && _controller.text == text) return;
    _seenText = text;
    final value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    if (editedId != null && !otherChat) {
      _controller.value = value;
      return;
    }
    final last = _controller;
    _controller = TextEditingController.fromValue(value)
      ..addListener(_onFieldChanged);
    setState(() {});
    // The field lets go of it in this frame.
    WidgetsBinding.instance.addPostFrameCallback((_) => last.dispose());
  }

  /// What stands typed changed without this field: an edit began or ended, the
  /// chat was cleared, the account left, or a caption came back.
  void _onConversationsChanged() {
    if (mounted) _showTypedText();
  }
}
