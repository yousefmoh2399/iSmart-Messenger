import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lottie/lottie.dart';

import '../../features/chat/presentation/widgets/bundled_quick_emoji.dart';
import 'noto_emoji_cache.dart';

/// An emoji that moves, like the animated emoji of Telegram: the app's
/// bundled Lottie files first, then Google's free Noto animations (downloaded
/// once and cached), and the plain emoji whenever neither is available.
///
/// It plays once when it appears ([loop] keeps it going) and again on tap.
class AnimatedEmoji extends StatefulWidget {
  const AnimatedEmoji({
    super.key,
    required this.emoji,
    this.size = 32,
    this.loop = false,
    this.replayOnTap = true,
    this.download = true,
    this.burstOnTap = false,
  });

  final String emoji;
  final double size;
  final bool loop;
  final bool replayOnTap;

  /// Throw a short burst of small copies of the emoji on tap (Telegram's
  /// tap effect on big emoji).
  final bool burstOnTap;

  /// Whether an emoji that is not bundled may be fetched from Noto.
  final bool download;

  @override
  State<AnimatedEmoji> createState() => _AnimatedEmojiState();
}

class _AnimatedEmojiState extends State<AnimatedEmoji>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(vsync: this);
  Future<Uint8List?>? _remote;
  String? _asset;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(AnimatedEmoji oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.emoji != widget.emoji || oldWidget.download != widget.download) {
      _controller.reset();
      _resolve();
    }
  }

  void _resolve() {
    _asset = BundledQuickEmoji.getAssetForEmoji(widget.emoji);
    _remote = _asset == null && widget.download
        ? NotoEmojiCache.instance.load(widget.emoji)
        : null;
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool get _reduceMotion => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  void _onLoaded(LottieComposition composition) {
    _controller.duration = composition.duration;
    if (_reduceMotion) {
      _controller.value = 1;
    } else {
      _play();
    }
  }

  void _play() {
    if (widget.loop) {
      _controller.repeat();
    } else {
      _controller.forward(from: 0);
    }
  }

  Widget _lottie({String? asset, Uint8List? bytes}) {
    final size = widget.size;
    Widget fallback(BuildContext context, Object error, StackTrace? stack) =>
        _StaticEmoji(emoji: widget.emoji, size: size);
    return asset != null
        ? Lottie.asset(
            asset,
            controller: _controller,
            width: size,
            height: size,
            fit: BoxFit.contain,
            onLoaded: _onLoaded,
            errorBuilder: fallback,
          )
        : Lottie.memory(
            bytes!,
            controller: _controller,
            width: size,
            height: size,
            fit: BoxFit.contain,
            onLoaded: _onLoaded,
            errorBuilder: fallback,
          );
  }

  @override
  Widget build(BuildContext context) {
    Widget child;
    if (_asset != null) {
      child = _lottie(asset: _asset);
    } else if (_remote != null) {
      child = FutureBuilder<Uint8List?>(
        future: _remote,
        builder: (context, snapshot) {
          final bytes = snapshot.data;
          return AnimatedSwitcher(
            duration: const Duration(milliseconds: 160),
            child: bytes == null
                ? _StaticEmoji(
                    key: const ValueKey('static'),
                    emoji: widget.emoji,
                    size: widget.size,
                  )
                : KeyedSubtree(
                    key: const ValueKey('lottie'),
                    child: _lottie(bytes: bytes),
                  ),
          );
        },
      );
    } else {
      child = _StaticEmoji(emoji: widget.emoji, size: widget.size);
    }

    child = Semantics(
      label: widget.emoji,
      child: SizedBox.square(dimension: widget.size, child: child),
    );
    if (!widget.replayOnTap || widget.loop) return child;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: () {
        if (_controller.duration != null && !_controller.isAnimating) _play();
        if (widget.burstOnTap && !_reduceMotion) {
          HapticFeedback.lightImpact();
          EmojiBurst.show(context, widget.emoji);
        }
      },
      child: child,
    );
  }
}

class _StaticEmoji extends StatelessWidget {
  const _StaticEmoji({super.key, required this.emoji, required this.size});

  final String emoji;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Text(
        emoji,
        textAlign: TextAlign.center,
        textScaler: TextScaler.noScaling,
        style: TextStyle(fontSize: size * 0.8, height: 1.1),
      ),
    );
  }
}

/// A message made of 1–3 emoji only, shown large and animated without a
/// bubble, as Telegram and WhatsApp do.
class JumboEmojiMessage extends StatelessWidget {
  const JumboEmojiMessage({super.key, required this.emojis, this.download = true});

  final List<String> emojis;
  final bool download;

  static double sizeFor(int count) => switch (count) {
    1 => 112,
    2 => 84,
    _ => 64,
  };

  @override
  Widget build(BuildContext context) {
    final size = sizeFor(emojis.length);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final emoji in emojis)
          AnimatedEmoji(
            emoji: emoji,
            size: size,
            download: download,
            burstOnTap: true,
          ),
      ],
    );
  }
}

/// Reactions the user has just added on this device, so only those animate
/// (as in Telegram) and not every reaction scrolled into view.
class RecentReactions {
  RecentReactions._();

  static final Map<String, DateTime> _added = {};

  static String _key(String messageId, String emoji) =>
      '$messageId|${emoji.replaceAll('️', '')}';

  static void markAdded(String messageId, String emoji) {
    final now = DateTime.now();
    _added.removeWhere((_, at) => now.difference(at).inSeconds > 15);
    _added[_key(messageId, emoji)] = now;
  }

  /// True once for a reaction added in the last few seconds.
  static bool consume(String messageId, String emoji) {
    final at = _added.remove(_key(messageId, emoji));
    return at != null && DateTime.now().difference(at).inSeconds <= 15;
  }
}

/// Small copies of an emoji that fly up and out from a widget and fade.
class EmojiBurst extends StatefulWidget {
  const EmojiBurst._({required this.emoji, required this.origin, required this.onDone});

  final String emoji;
  final Offset origin;
  final VoidCallback onDone;

  static const _particles = 14;
  static int _active = 0;

  static void show(BuildContext context, String emoji) {
    final box = context.findRenderObject() as RenderBox?;
    final overlay = Overlay.maybeOf(context, rootOverlay: true);
    if (box == null || !box.hasSize || overlay == null || _active >= 3) return;
    final origin = box.localToGlobal(box.size.center(Offset.zero));
    late final OverlayEntry entry;
    _active++;
    entry = OverlayEntry(
      builder: (_) => EmojiBurst._(
        emoji: emoji,
        origin: origin,
        onDone: () {
          _active--;
          entry.remove();
        },
      ),
    );
    overlay.insert(entry);
  }

  @override
  State<EmojiBurst> createState() => _EmojiBurstState();
}

class _EmojiBurstState extends State<EmojiBurst>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1100),
  )..forward().whenComplete(widget.onDone);

  late final List<({double angle, double distance, double size, double spin})>
  _particles = () {
    final random = math.Random();
    return List.generate(EmojiBurst._particles, (index) {
      // Mostly upwards, fanned out to both sides.
      final angle = -math.pi / 2 + (random.nextDouble() - 0.5) * math.pi * 1.3;
      return (
        angle: angle,
        distance: 90 + random.nextDouble() * 140,
        size: 16 + random.nextDouble() * 16,
        spin: (random.nextDouble() - 0.5) * 1.6,
      );
    });
  }();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: AnimatedBuilder(
        animation: _controller,
        builder: (context, _) {
          final t = Curves.easeOutCubic.transform(_controller.value);
          final fade = 1 - Curves.easeIn.transform(_controller.value);
          return Stack(
            children: [
              for (final p in _particles)
                Positioned(
                  left: widget.origin.dx +
                      math.cos(p.angle) * p.distance * t -
                      p.size / 2,
                  top: widget.origin.dy +
                      math.sin(p.angle) * p.distance * t +
                      // a little gravity at the end
                      60 * _controller.value * _controller.value -
                      p.size / 2,
                  child: Opacity(
                    opacity: fade.clamp(0.0, 1.0),
                    child: Transform.rotate(
                      angle: p.spin * t,
                      child: Text(
                        widget.emoji,
                        textScaler: TextScaler.noScaling,
                        style: TextStyle(fontSize: p.size, height: 1),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
