import 'package:flutter/material.dart';
import 'package:mobile_app/core/localization/app_text.dart';
import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:any_link_preview/any_link_preview.dart';

final RegExp _linkPattern = RegExp(
  r'((?:https?:\/\/|www\.)[^\s<>()]+|(?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+[A-Za-z]{2,}(?:\/[^\s<>()]*)?)',
  caseSensitive: false,
);

final RegExp _mentionPattern = RegExp(r'@(?:all|[A-Za-z0-9_]+)');

class ChatLinkText extends StatelessWidget {
  const ChatLinkText({
    super.key,
    required this.text,
    required this.style,
    this.textAlign = TextAlign.start,
  });

  final String text;
  final TextStyle style;
  final TextAlign textAlign;

  List<InlineSpan> _parseMentions(String text, TextStyle style) {
    final spans = <InlineSpan>[];
    final matches = _mentionPattern.allMatches(text).toList();

    if (matches.isEmpty) {
      spans.add(TextSpan(text: text));
      return spans;
    }

    final mentionStyle = style.copyWith(
      color: const Color(0xFF2A8CFF),
      fontWeight: FontWeight.bold,
    );

    var cursor = 0;
    for (final match in matches) {
      if (match.start > cursor) {
        spans.add(TextSpan(text: text.substring(cursor, match.start)));
      }
      spans.add(TextSpan(text: match.group(0)!, style: mentionStyle));
      cursor = match.end;
    }

    if (cursor < text.length) {
      spans.add(TextSpan(text: text.substring(cursor)));
    }

    return spans;
  }

  @override
  Widget build(BuildContext context) {
    final maxWidth = MediaQuery.of(context).size.width * 0.75;
    final matches = _linkPattern.allMatches(text).toList();
    if (matches.isEmpty) {
      return Text.rich(
        TextSpan(style: style, children: _parseMentions(text, style)),
        textAlign: textAlign,
      );
    }

    final spans = <InlineSpan>[];
    var cursor = 0;
    for (final match in matches) {
      if (match.start > cursor) {
        spans.addAll(
          _parseMentions(text.substring(cursor, match.start), style),
        );
      }
      final rawLink = _trimTrailingPunctuation(match.group(0)!);
      final trailing = text.substring(match.start + rawLink.length, match.end);
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: _InlineLink(label: rawLink, style: style, maxWidth: maxWidth),
        ),
      );
      if (trailing.isNotEmpty) {
        spans.addAll(_parseMentions(trailing, style));
      }
      cursor = match.end;
    }
    if (cursor < text.length) {
      spans.addAll(_parseMentions(text.substring(cursor), style));
    }

    final textWidget = Text.rich(
      TextSpan(style: style, children: spans),
      textAlign: textAlign,
    );
    final uniqueLinks = matches
        .map((m) => _trimTrailingPunctuation(m.group(0)!))
        .toSet()
        .toList();

    return Column(
      crossAxisAlignment: textAlign == TextAlign.end
          ? CrossAxisAlignment.end
          : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        textWidget,
        if (uniqueLinks.isNotEmpty) const SizedBox(height: 8),
        for (final link in uniqueLinks)
          Padding(
            padding: const EdgeInsets.only(bottom: 8.0),
            child: _LinkPreviewCard(
              key: ValueKey(link),
              label: link,
              width: maxWidth,
            ),
          ),
      ],
    );
  }
}

class _LinkPreviewCard extends StatefulWidget {
  const _LinkPreviewCard({super.key, required this.label, required this.width});

  final String label;
  final double width;

  @override
  State<_LinkPreviewCard> createState() => _LinkPreviewCardState();
}

class _LinkPreviewCardState extends State<_LinkPreviewCard> {
  late final Uri? _uri = _linkUri(widget.label);
  late final Future<Metadata?>? _metadata = _uri == null
      ? null
      : AnyLinkPreview.getMetadata(
          link: _uri.toString(),
        ).timeout(const Duration(seconds: 6), onTimeout: () => null);

  @override
  Widget build(BuildContext context) {
    final uri = _uri;
    if (uri == null) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    return SizedBox(
      width: widget.width,
      height: 74,
      child: Material(
        color: colors.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => launchUrl(uri, mode: LaunchMode.externalApplication),
          child: FutureBuilder<Metadata?>(
            future: _metadata,
            builder: (context, snapshot) {
              final metadata = snapshot.data;
              final title = metadata?.title?.trim() ?? '';
              final description = metadata?.desc?.trim() ?? '';
              final image = uri.resolveUri(
                Uri.tryParse(metadata?.image ?? '') ?? Uri(),
              );
              return Row(
                children: [
                  SizedBox(
                    width: 64,
                    height: double.infinity,
                    child:
                        metadata?.image?.isNotEmpty == true &&
                            (image.scheme == 'https' || image.scheme == 'http')
                        ? CachedNetworkImage(
                            imageUrl: image.toString(),
                            fit: BoxFit.cover,
                            memCacheWidth: 192,
                            placeholder: (_, __) =>
                                const Icon(Icons.link_rounded),
                            errorWidget: (_, __, ___) =>
                                const Icon(Icons.link_rounded),
                          )
                        : const Icon(Icons.link_rounded),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsetsDirectional.fromSTEB(
                        2,
                        5,
                        10,
                        5,
                      ),
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          AppText(
                            title.isEmpty ? uri.host : title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: colors.onSurface,
                            ),
                          ),
                          AppText(
                            description.isEmpty ? uri.toString() : description,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 12,
                              color: colors.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}

class _InlineLink extends StatelessWidget {
  const _InlineLink({
    required this.label,
    required this.style,
    required this.maxWidth,
  });

  final String label;
  final TextStyle style;
  final double maxWidth;

  Future<void> _open() async {
    final uri = _linkUri(label);
    if (uri == null) {
      return;
    }
    await launchUrl(uri, mode: LaunchMode.externalApplication);
  }

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: label));
  }

  Future<void> _showMenu(BuildContext context, Offset position) async {
    final overlay = Overlay.of(context).context.findRenderObject() as RenderBox;
    final action = await showMenu<_LinkAction>(
      context: context,
      position: RelativeRect.fromRect(
        Rect.fromLTWH(position.dx, position.dy, 1, 1),
        Offset.zero & overlay.size,
      ),
      items: const [
        PopupMenuItem(
          value: _LinkAction.open,
          child: ListTile(
            dense: true,
            leading: Icon(Icons.open_in_browser_rounded),
            title: AppText('فتح الرابط'),
          ),
        ),
        PopupMenuItem(
          value: _LinkAction.copy,
          child: ListTile(
            dense: true,
            leading: Icon(Icons.content_copy_rounded),
            title: AppText('نسخ الرابط'),
          ),
        ),
      ],
    );
    if (action == _LinkAction.open) {
      await _open();
    } else if (action == _LinkAction.copy) {
      await _copy();
    }
  }

  @override
  Widget build(BuildContext context) {
    final linkStyle = style.copyWith(
      color: const Color(0xFF2A8CFF),
      decoration: TextDecoration.underline,
      decorationColor: const Color(0xFF2A8CFF),
      fontWeight: FontWeight.w700,
    );

    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: _open,
      onLongPressStart: (details) => _showMenu(context, details.globalPosition),
      onSecondaryTapDown: (details) =>
          _showMenu(context, details.globalPosition),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxWidth),
          child: AppText(label, style: linkStyle, softWrap: true),
        ),
      ),
    );
  }
}

enum _LinkAction { open, copy }

Uri? _linkUri(String value) {
  final raw = value.trim();
  if (raw.isEmpty) {
    return null;
  }
  return Uri.tryParse(raw.contains('://') ? raw : 'https://$raw');
}

String _trimTrailingPunctuation(String value) {
  return value.replaceFirst(RegExp(r'[.,;:!?،؛؟\]\)}]+$'), '');
}
