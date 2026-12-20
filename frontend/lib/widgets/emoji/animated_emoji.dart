import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lottie/lottie.dart';

import 'emoji_animations.dart';

/// An emoji glyph that plays its Noto animation once, Telegram-style.
///
/// Idle it IS [child] — the font glyph, laid out exactly as without
/// animation. A play draws the animation over the glyph's box (the glyph
/// hidden, its space kept) from the animation's `rest` frame round to it
/// again, then shows the glyph. No animation in the pack, or reduce motion
/// on: [child] alone, always.
class AnimatedEmoji extends StatefulWidget {
  const AnimatedEmoji({
    required this.emoji,
    required this.fontSize,
    required this.child,
    super.key,
    this.playOnMount = false,
    this.playOnceKey,
    this.trigger = 0,
    this.replayOnTap = false,
    this.animations,
  });

  final String emoji;

  /// The glyph's font size. Noto's line box is ascent 950 + descent 250 of
  /// 1024 units, and its art fills that box as the animation fills its
  /// square, so the animation is drawn `fontSize * 1200 / 1024` wide.
  final double fontSize;

  /// The glyph as the app draws it without animation.
  final Widget child;

  /// Play once when first built.
  final bool playOnMount;

  /// With [playOnMount]: play only the first time an [AnimatedEmoji] is built
  /// with this key in this app run, so a message scrolled out and back in, or
  /// rebuilt under a new list key, does not play again.
  final Object? playOnceKey;

  /// Every increase plays once (a reaction count that rose).
  final int trigger;

  /// A tap plays it again.
  final bool replayOnTap;

  /// The pack; null means [EmojiAnimations.app].
  final EmojiAnimations? animations;

  @override
  State<AnimatedEmoji> createState() => _AnimatedEmojiState();
}

class _AnimatedEmojiState extends State<AnimatedEmoji>
    with SingleTickerProviderStateMixin {
  static final Set<Object> _playedKeys = {};

  /// The art of a Noto glyph spans its 1200-unit line box (of 1024 per em).
  static const double _artScale = 1200 / 1024;

  AnimationController? _controller;
  Animation<double>? _progress;
  LottieComposition? _playing;
  bool _pending = false;

  EmojiAnimations get _pack => widget.animations ?? EmojiAnimations.app;

  @override
  void initState() {
    super.initState();
    final key = widget.playOnceKey;
    if (widget.playOnMount && (key == null || _playedKeys.add(key))) {
      _pending = true;
      // Reduce motion is read from the context, which initState cannot do.
      WidgetsBinding.instance.addPostFrameCallback((_) => _tryPlay());
    }
  }

  @override
  void didUpdateWidget(AnimatedEmoji oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.emoji != widget.emoji) _stop();
    if (oldWidget.animations != widget.animations) {
      (oldWidget.animations ?? EmojiAnimations.app).ready.removeListener(
        _onPackReady,
      );
    }
    if (widget.trigger > oldWidget.trigger) _play();
  }

  @override
  void dispose() {
    _pack.ready.removeListener(_onPackReady);
    _controller?.dispose();
    super.dispose();
  }

  void _play() {
    _pending = true;
    _tryPlay();
  }

  void _tryPlay() {
    if (!mounted || !_pending) return;
    if (MediaQuery.maybeDisableAnimationsOf(context) ?? false) {
      _pending = false;
      return;
    }
    if (!_pack.ready.value) {
      // The pack is read at boot; a play asked for before that waits for it.
      _pack.ready
        ..removeListener(_onPackReady)
        ..addListener(_onPackReady);
      return;
    }
    _pending = false;
    final composition = _pack.compositionFor(widget.emoji);
    if (composition == null) return;
    final rest = composition.getMarker('rest')?.start ?? 0;
    final controller = _controller ??= AnimationController(vsync: this)
      ..addStatusListener(_onStatus);
    setState(() {
      _playing = composition;
      _progress = controller.drive(_LoopFromRest(rest));
    });
    unawaited(
      (controller..duration = composition.duration).forward(from: 0),
    );
  }

  void _onPackReady() {
    _pack.ready.removeListener(_onPackReady);
    _tryPlay();
  }

  void _onStatus(AnimationStatus status) {
    if (status == AnimationStatus.completed && mounted) {
      setState(() => _playing = null);
    }
  }

  void _stop() {
    _pending = false;
    _controller?.stop();
    _playing = null;
  }

  @override
  Widget build(BuildContext context) {
    final playing = _playing;
    final side = widget.fontSize * _artScale;
    Widget result = Stack(
      alignment: Alignment.center,
      clipBehavior: Clip.none,
      children: [
        Visibility.maintain(visible: playing == null, child: widget.child),
        if (playing != null)
          Positioned.fill(
            child: OverflowBox(
              minWidth: side,
              maxWidth: side,
              minHeight: side,
              maxHeight: side,
              child: Lottie(
                composition: playing,
                controller: _progress,
                width: side,
                height: side,
                // Half the files' 60 fps: a one-shot play at glyph size
                // does not need more, and every frame is a vector repaint.
                frameRate: const FrameRate(30),
              ),
            ),
          ),
      ],
    );
    if (widget.replayOnTap) {
      result = GestureDetector(onTap: _play, child: result);
    }
    return result;
  }
}

/// Maps a play's 0→1 onto the animation from its `rest` frame, through the
/// end and the start (the files loop), back to `rest`.
class _LoopFromRest extends Animatable<double> {
  const _LoopFromRest(this.rest);

  final double rest;

  @override
  double transform(double t) => (rest + t) % 1.0;
}
