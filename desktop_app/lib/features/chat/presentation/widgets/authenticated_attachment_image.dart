import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/foundation.dart';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../../../shared/providers/providers.dart';
import '../../../../shared/widgets/app_loading_placeholders.dart';
import '../../models/chat_models.dart';

class AuthenticatedAttachmentImage extends ConsumerStatefulWidget {
  const AuthenticatedAttachmentImage({
    super.key,
    required this.message,
    this.fit = BoxFit.cover,
    this.width,
    this.height,
    this.placeholder,
    this.errorFallback,
  });

  final ChatMessage message;
  final BoxFit fit;
  final double? width;
  final double? height;
  final Widget? placeholder;
  final Widget? errorFallback;

  @override
  ConsumerState<AuthenticatedAttachmentImage> createState() =>
      _AuthenticatedAttachmentImageState();
}

class _AuthenticatedAttachmentImageState
    extends ConsumerState<AuthenticatedAttachmentImage> {
  late Future<Uint8List> _bytesFuture;

  @override
  void initState() {
    super.initState();
    _bytesFuture = _loadBytes();
  }

  @override
  void didUpdateWidget(covariant AuthenticatedAttachmentImage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.message.id != widget.message.id ||
        oldWidget.message.fileUrl != widget.message.fileUrl ||
        oldWidget.message.fileName != widget.message.fileName ||
        oldWidget.message.metadata?['localFilePath'] != widget.message.metadata?['localFilePath']) {
      _bytesFuture = _loadBytes();
    }
  }

  Future<Uint8List> _loadBytes() {
    final localPath = widget.message.metadata?['localFilePath']?.toString();
    if (localPath != null && localPath.isNotEmpty && !kIsWeb) {
      try {
        final f = File(localPath);
        if (f.existsSync()) {
          return f.readAsBytes();
        }
      } catch (_) {}
    }
    return ref
        .read(chatRepositoryProvider)
        .fetchAttachmentPreviewBytes(widget.message);
  }

  @override
  Widget build(BuildContext context) {
    Widget loadingPlaceholder() =>
        widget.placeholder ??
        AppMediaLoadingPlaceholder(
          width: widget.width,
          height: widget.height,
          borderRadius: 12,
        );

    Widget errorPlaceholder() =>
        widget.errorFallback ??
        Container(
          color: const Color(0xFFF0F4F9),
          alignment: Alignment.center,
          child: const Icon(Icons.broken_image_outlined),
        );

    return FutureBuilder<Uint8List>(
      future: _bytesFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return SizedBox(
            width: widget.width,
            height: widget.height,
            child: loadingPlaceholder(),
          );
        }
        final bytes = snapshot.data;
        if (bytes == null || bytes.isEmpty) {
          return SizedBox(
            width: widget.width,
            height: widget.height,
            child: errorPlaceholder(),
          );
        }
        if (_isSvgMessage(widget.message, bytes)) {
          return SvgPicture.memory(
            bytes,
            width: widget.width,
            height: widget.height,
            fit: widget.fit,
            placeholderBuilder: (_) => SizedBox(
              width: widget.width,
              height: widget.height,
              child: loadingPlaceholder(),
            ),
          );
        }
        final isAnimated = _isAnimated(widget.message, bytes);
        final dpr = MediaQuery.devicePixelRatioOf(context).clamp(1.0, 2.0);
        final targetW = isAnimated
            ? null
            : (widget.width != null ? (widget.width! * dpr).round() : 800);
        final targetH = isAnimated
            ? null
            : (widget.height != null ? (widget.height! * dpr).round() : null);
        return Image.memory(
          bytes,
          width: widget.width,
          height: widget.height,
          cacheWidth: targetW,
          cacheHeight: targetH,
          fit: widget.fit,
          gaplessPlayback: true,
          errorBuilder: (_, __, ___) => SizedBox(
            width: widget.width,
            height: widget.height,
            child: errorPlaceholder(),
          ),
        );
      },
    );
  }

  bool _isAnimated(ChatMessage message, Uint8List bytes) {
    if (message.isStickerMessage) {
      return true;
    }
    final mime = message.mimeType?.toLowerCase().trim() ?? '';
    final name = message.fileName?.toLowerCase().trim() ?? '';
    if (mime == 'image/gif' ||
        mime == 'image/webp' ||
        name.endsWith('.gif') ||
        name.endsWith('.webp')) {
      return true;
    }
    if (bytes.length >= 3 &&
        bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46) {
      return true;
    }
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    return false;
  }

  bool _isSvgMessage(ChatMessage message, Uint8List bytes) {
    final mime = message.mimeType?.toLowerCase().trim() ?? '';
    final name = message.fileName?.toLowerCase().trim() ?? '';
    if (mime == 'image/svg+xml' || name.endsWith('.svg')) {
      return true;
    }
    final sample = String.fromCharCodes(bytes.take(256)).toLowerCase();
    return sample.contains('<svg');
  }
}
