import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_app/core/localization/app_strings.dart';
import 'package:mobile_app/core/localization/app_text.dart';

import '../../models/chat_models.dart';

/// Opens a Telegram-style photo viewer over the chat: every photo of the
/// conversation can be swiped through, a vertical swipe closes it while the
/// background fades, double-tap zooms, and a tap hides or shows the bars.
Future<void> showTelegramPhotoViewer({
  required BuildContext context,
  required List<ChatMessage> photos,
  required int initialIndex,
  required Widget Function(ChatMessage message) imageBuilder,
  required String Function(ChatMessage message) heroTagFor,
  required String Function(ChatMessage message) subtitleFor,
  void Function(ChatMessage message)? onDownload,
  void Function(ChatMessage message)? onForward,
}) {
  return Navigator.of(context).push(
    PageRouteBuilder<void>(
      opaque: false,
      barrierColor: Colors.transparent,
      transitionDuration: const Duration(milliseconds: 260),
      reverseTransitionDuration: const Duration(milliseconds: 220),
      pageBuilder: (_, animation, __) => FadeTransition(
        opacity: animation,
        child: TelegramPhotoViewer(
          photos: photos,
          initialIndex: initialIndex,
          imageBuilder: imageBuilder,
          heroTagFor: heroTagFor,
          subtitleFor: subtitleFor,
          onDownload: onDownload,
          onForward: onForward,
        ),
      ),
    ),
  );
}

class TelegramPhotoViewer extends StatefulWidget {
  const TelegramPhotoViewer({
    super.key,
    required this.photos,
    required this.initialIndex,
    required this.imageBuilder,
    required this.heroTagFor,
    required this.subtitleFor,
    this.onDownload,
    this.onForward,
  });

  final List<ChatMessage> photos;
  final int initialIndex;
  final Widget Function(ChatMessage message) imageBuilder;
  final String Function(ChatMessage message) heroTagFor;
  final String Function(ChatMessage message) subtitleFor;
  final void Function(ChatMessage message)? onDownload;
  final void Function(ChatMessage message)? onForward;

  @override
  State<TelegramPhotoViewer> createState() => _TelegramPhotoViewerState();
}

class _TelegramPhotoViewerState extends State<TelegramPhotoViewer> {
  late final PageController _pages = PageController(
    initialPage: widget.initialIndex,
  );
  late int _index = widget.initialIndex;
  bool _chrome = true;
  bool _zoomed = false;
  double _drag = 0;

  @override
  void dispose() {
    _pages.dispose();
    super.dispose();
  }

  ChatMessage get _current => widget.photos[_index];

  void _onDragEnd(DragEndDetails details) {
    final velocity = details.primaryVelocity ?? 0;
    if (_drag.abs() > 110 || velocity.abs() > 900) {
      Navigator.of(context).pop();
    } else {
      setState(() => _drag = 0);
    }
  }

  @override
  Widget build(BuildContext context) {
    final fade = (1 - _drag.abs() / 400).clamp(0.0, 1.0);
    final message = _current;
    final caption = message.content.trim();
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Scaffold(
        backgroundColor: Colors.black.withValues(alpha: fade),
        body: GestureDetector(
          onTap: () => setState(() => _chrome = !_chrome),
          onVerticalDragUpdate: _zoomed
              ? null
              : (details) => setState(() => _drag += details.delta.dy),
          onVerticalDragEnd: _zoomed ? null : _onDragEnd,
          child: Stack(
            children: [
              Positioned.fill(
                child: AnimatedContainer(
                  duration: _drag == 0
                      ? const Duration(milliseconds: 200)
                      : Duration.zero,
                  curve: Curves.easeOut,
                  transform: Matrix4.translationValues(0, _drag, 0),
                  child: PageView.builder(
                    controller: _pages,
                    physics: _zoomed
                        ? const NeverScrollableScrollPhysics()
                        : const BouncingScrollPhysics(),
                    itemCount: widget.photos.length,
                    onPageChanged: (index) => setState(() {
                      _index = index;
                      _zoomed = false;
                    }),
                    itemBuilder: (context, index) {
                      final photo = widget.photos[index];
                      return _ZoomablePhoto(
                        onZoomChanged: (zoomed) {
                          if (zoomed != _zoomed) {
                            setState(() => _zoomed = zoomed);
                          }
                        },
                        child: Hero(
                          tag: widget.heroTagFor(photo),
                          child: widget.imageBuilder(photo),
                        ),
                      );
                    },
                  ),
                ),
              ),
              _Bars(
                visible: _chrome && _drag == 0,
                title: message.sender?.displayName.isNotEmpty == true
                    ? message.sender!.displayName
                    : AppStrings.current('صورة'),
                subtitle: widget.subtitleFor(message),
                counter: widget.photos.length > 1
                    ? '${_index + 1} / ${widget.photos.length}'
                    : null,
                caption: caption.isEmpty ? null : caption,
                onClose: () => Navigator.of(context).pop(),
                onDownload: widget.onDownload == null ||
                        !message.attachmentDownloadAllowed
                    ? null
                    : () => widget.onDownload!(message),
                onForward: widget.onForward == null ||
                        !message.attachmentForwardAllowed
                    ? null
                    : () => widget.onForward!(message),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ZoomablePhoto extends StatefulWidget {
  const _ZoomablePhoto({required this.child, required this.onZoomChanged});

  final Widget child;
  final ValueChanged<bool> onZoomChanged;

  @override
  State<_ZoomablePhoto> createState() => _ZoomablePhotoState();
}

class _ZoomablePhotoState extends State<_ZoomablePhoto>
    with SingleTickerProviderStateMixin {
  final _transform = TransformationController();
  late final AnimationController _animation = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 220),
  );
  Offset _doubleTapAt = Offset.zero;
  bool _zoomed = false;

  @override
  void initState() {
    super.initState();
    _transform.addListener(() {
      final zoomed = _transform.value.getMaxScaleOnAxis() > 1.01;
      if (zoomed != _zoomed) {
        setState(() => _zoomed = zoomed);
        widget.onZoomChanged(zoomed);
      }
    });
  }

  @override
  void dispose() {
    _animation.dispose();
    _transform.dispose();
    super.dispose();
  }

  void _toggleZoom() {
    final begin = _transform.value.clone();
    final Matrix4 end;
    if (_zoomed) {
      end = Matrix4.identity();
    } else {
      const scale = 2.6;
      end = Matrix4.identity()
        ..translateByDouble(
          -_doubleTapAt.dx * (scale - 1),
          -_doubleTapAt.dy * (scale - 1),
          0,
          1,
        )
        ..scaleByDouble(scale, scale, 1, 1);
    }
    final tween = Matrix4Tween(begin: begin, end: end);
    final curve = CurvedAnimation(parent: _animation, curve: Curves.easeOutCubic);
    void tick() => _transform.value = tween.evaluate(curve);
    _animation
      ..removeListener(tick)
      ..addListener(tick)
      ..forward(from: 0).whenComplete(() => _animation.removeListener(tick));
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onDoubleTapDown: (details) => _doubleTapAt = details.localPosition,
      onDoubleTap: _toggleZoom,
      child: InteractiveViewer(
        transformationController: _transform,
        minScale: 1,
        maxScale: 5,
        panEnabled: _zoomed,
        child: Center(child: widget.child),
      ),
    );
  }
}

class _Bars extends StatelessWidget {
  const _Bars({
    required this.visible,
    required this.title,
    required this.subtitle,
    required this.counter,
    required this.caption,
    required this.onClose,
    required this.onDownload,
    required this.onForward,
  });

  final bool visible;
  final String title;
  final String subtitle;
  final String? counter;
  final String? caption;
  final VoidCallback onClose;
  final VoidCallback? onDownload;
  final VoidCallback? onForward;

  @override
  Widget build(BuildContext context) {
    const shade = [Color(0xB3000000), Color(0x00000000)];
    return IgnorePointer(
      ignoring: !visible,
      child: AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: const Duration(milliseconds: 180),
        child: Column(
          children: [
            DecoratedBox(
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: shade,
                ),
              ),
              child: SafeArea(
                bottom: false,
                child: Row(
                  children: [
                    IconButton(
                      tooltip: AppStrings.current('إغلاق'),
                      onPressed: onClose,
                      color: Colors.white,
                      icon: const BackButtonIcon(),
                    ),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AppText(
                            title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            subtitle,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    if (counter != null)
                      Padding(
                        padding: const EdgeInsetsDirectional.only(end: 16),
                        child: Text(
                          counter!,
                          textDirection: TextDirection.ltr,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const Spacer(),
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: shade,
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 24, 8, 6),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (caption != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Text(
                            caption!,
                            maxLines: 6,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              height: 1.4,
                            ),
                          ),
                        ),
                      Row(
                        children: [
                          if (onForward != null)
                            IconButton(
                              tooltip: AppStrings.current('إعادة توجيه'),
                              onPressed: onForward,
                              color: Colors.white,
                              icon: const Icon(CupertinoIcons.arrowshape_turn_up_right),
                            ),
                          const Spacer(),
                          if (onDownload != null)
                            IconButton(
                              tooltip: AppStrings.current('حفظ'),
                              onPressed: onDownload,
                              color: Colors.white,
                              icon: const Icon(CupertinoIcons.arrow_down_to_line),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
