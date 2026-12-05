import 'package:desktop_drop/desktop_drop.dart';
import 'package:desktop_app/core/localization/app_strings.dart';
import 'package:flutter/material.dart';
import 'package:desktop_app/core/localization/app_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../shared/providers/providers.dart';
import '../../../../shared/widgets/safe_network_avatar.dart';
import '../../models/chat_models.dart';
import '../chat_appearance.dart';
import 'chat_ui_helpers.dart';

class ChatListItem extends ConsumerStatefulWidget {
  const ChatListItem({
    super.key,
    required this.conversation,
    required this.currentUserId,
    this.typingPreviewText,
    this.unreadBadgeColor,
    required this.selected,
    required this.onTap,
    required this.onTogglePin,
    required this.onToggleMute,
    required this.onToggleArchive,
    required this.onToggleFavorite,
    required this.onDeleteConversation,
  });

  final ChatConversation conversation;
  final String currentUserId;
  final String? typingPreviewText;
  final Color? unreadBadgeColor;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onTogglePin;
  final VoidCallback onToggleMute;
  final VoidCallback onToggleArchive;
  final VoidCallback onToggleFavorite;
  final VoidCallback onDeleteConversation;

  @override
  ConsumerState<ChatListItem> createState() => _ChatListItemState();
}

class _ChatListItemState extends ConsumerState<ChatListItem> {
  bool _isHovered = false;

  @override
  Widget build(BuildContext context) {
    final livePresence = ref.watch(chatPresenceAvailableProvider);
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;
    final unreadColor = widget.unreadBadgeColor ?? () {
      final prefs = ref.watch(authControllerProvider).valueOrNull?.chatPreferences;
      final hex = prefs?.unreadBadgeColorHex.trim().isNotEmpty == true
          ? prefs!.unreadBadgeColorHex
          : prefs?.customTheme.unreadBadgeColorHex;
      if (hex != null && hex.trim().isNotEmpty) {
        try {
          return ChatAppearanceCatalog.colorFromHex(hex);
        } catch (_) {}
      }
      return const Color(0xFFE53935);
    }();
    final peer = widget.conversation.type == 'direct'
        ? widget.conversation.members
              .where((entry) => entry.id != widget.currentUserId)
              .cast<ChatDirectoryUser?>()
              .firstWhere((_) => true, orElse: () => null)
        : null;
    final accent = conversationTypeAccent(widget.conversation.type);
    final title = widget.conversation.displayTitle(widget.currentUserId);
    final preview =
        (livePresence ? widget.typingPreviewText : null) ?? _previewText(widget.conversation, widget.currentUserId);
    final avatarLabel = (peer?.displayName ?? title).trim();
    final String tooltipMessage = (peer?.jobTitle.trim().isNotEmpty == true)
        ? '$title\n💼 ${peer!.jobTitle.trim()}'
        : (peer != null && peer.branchCode.isNotEmpty
            ? '$title • فرع ${peer.branchCode}'
            : title);
    final onSurfaceVariant = colorScheme.onSurfaceVariant;
    final selectionColor = colorScheme.primary.withValues(alpha: 0.14);
    final hoverColor = colorScheme.onSurface.withValues(alpha: 0.04);
    final inactiveColor = colorScheme.surfaceContainerHighest;
    final isTypingPreview = livePresence && widget.typingPreviewText != null;

    final lastMessage = widget.conversation.lastMessage;
    final myId = widget.currentUserId.trim();
    bool isMyLastMessage = false;

    if (!isTypingPreview && lastMessage != null) {
      if (widget.conversation.isSelfChat(myId)) {
        isMyLastMessage = true;
      } else if (lastMessage.status == 'pending' ||
          (lastMessage.id != null && lastMessage.id!.startsWith('temp_'))) {
        isMyLastMessage = true;
      } else {
        final senderId = (lastMessage.senderId ?? '').trim();
        if (myId.isNotEmpty && senderId.isNotEmpty && senderId == myId) {
          isMyLastMessage = true;
        } else if (widget.conversation.type == 'direct') {
          final others = widget.conversation.members
              .where((m) => m.id.trim() != myId)
              .toList();
          if (others.length == 1) {
            final peerId = others.first.id.trim();
            if (peerId.isNotEmpty && senderId.isNotEmpty) {
              isMyLastMessage = senderId != peerId;
            }
          }
        }
      }
    }

    Widget? statusIcon;
    if (isMyLastMessage && lastMessage != null) {
      if (lastMessage.status == 'pending' ||
          (lastMessage.id != null && lastMessage.id!.startsWith('temp_'))) {
        statusIcon = const Icon(
          Icons.access_time_rounded,
          size: 13.5,
          color: Color(0xFF8696A0),
        );
      } else if (lastMessage.status == 'failed') {
        statusIcon = const Icon(
          Icons.error_outline_rounded,
          size: 14.5,
          color: Color(0xFFEF4444),
        );
      } else if (lastMessage.isSeenByAny(myId) ||
          widget.conversation.isSelfChat(myId)) {
        statusIcon = const Icon(
          Icons.done_all_rounded,
          size: 15.5,
          color: Color(0xFF53BDEB),
        );
      } else if (lastMessage.isDeliveredToAny(myId)) {
        statusIcon = const Icon(
          Icons.done_all_rounded,
          size: 15.5,
          color: Color(0xFF8696A0),
        );
      } else {
        statusIcon = const Icon(
          Icons.done_rounded,
          size: 15.5,
          color: Color(0xFF8696A0),
        );
      }
    }

    return RepaintBoundary(
      child: LayoutBuilder(
        builder: (context, constraints) {
        final isNarrow = constraints.maxWidth < 320;
        final avatarRadius = isNarrow ? 20.0 : 24.0;
        final horizontalPadding = isNarrow ? 8.0 : 12.0;
        final gap = isNarrow ? 8.0 : 12.0;

        return DropTarget(
          onDragDone: (details) {
            if (details.files.isNotEmpty) {
              widget.onTap(); // Select the conversation
              ProviderScope.containerOf(context, listen: false)
                  .read(pendingChatDropFilesProvider.notifier)
                  .state = {
                'conversationId': widget.conversation.id,
                'files': details.files,
              };
            }
          },
          child: Draggable<ChatConversation>(
          data: widget.conversation,
          feedback: Material(
            elevation: 8,
            borderRadius: BorderRadius.circular(12),
            child: Container(
              width: 250,
              padding: const EdgeInsets.symmetric(vertical: 12, horizontal: 16),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surface,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: accent.withValues(alpha: 0.2),
                    child: Icon(Icons.forum, color: accent),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: AppText(
                      title,
                      style: const TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 16,
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
            ),
          ),
          child: Material(
            color: Colors.transparent,
            child: MouseRegion(
              onEnter: (_) => setState(() => _isHovered = true),
              onExit: (_) => setState(() => _isHovered = false),
              child: InkWell(
                borderRadius: BorderRadius.circular(16),
                onTap: widget.onTap,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 160),
                  curve: Curves.easeOutCubic,
                  padding: EdgeInsets.symmetric(
                    horizontal: horizontalPadding,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: widget.selected
                        ? selectionColor
                        : (_isHovered ? hoverColor : Colors.transparent),
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    children: [
                      Stack(
                        children: [
                          SafeNetworkAvatar(
                            radius: avatarRadius,
                            backgroundColor: accent.withValues(alpha: 0.16),
                            imageUrl: (widget.conversation.type == 'direct' ? peer?.avatarUrl : widget.conversation.avatarUrl) ?? widget.conversation.avatarUrl ?? peer?.avatarUrl,
                            fallbackText: avatarLabel.isEmpty
                                ? '?'
                                : avatarLabel.substring(0, 1).toUpperCase(),
                            fallbackTextStyle: TextStyle(
                              color: accent,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                          if (peer != null)
                            Positioned(
                              bottom: 2,
                              left: 2,
                              child: Container(
                                width: 10,
                                height: 10,
                                decoration: BoxDecoration(
                                  color: presenceColor(peer.presenceStatus, live: livePresence),
                                  borderRadius: BorderRadius.circular(999),
                                  border: Border.all(
                                    color: colorScheme.surface,
                                    width: 2,
                                  ),
                                ),
                              ),
                            ),
                        ],
                      ),
                      SizedBox(width: gap),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Expanded(
                                  child: Tooltip(
                                    message: tooltipMessage,
                                    waitDuration: const Duration(milliseconds: 250),
                                    showDuration: const Duration(seconds: 4),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    decoration: BoxDecoration(
                                      color: const Color(0xFF1C1C1E).withValues(alpha: 0.94),
                                      borderRadius: BorderRadius.circular(8),
                                      border: Border.all(
                                        color: Colors.white.withValues(alpha: 0.15),
                                        width: 0.8,
                                      ),
                                    ),
                                    textStyle: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                      fontWeight: FontWeight.w600,
                                      fontFamily: 'NotoSans',
                                      fontFamilyFallback: [
                                        'NotoSansArabic',
                                        'Segoe UI Emoji',
                                        'Segoe UI Symbol',
                                        'Apple Color Emoji',
                                        'Segoe UI',
                                        'Tahoma',
                                        'Arial',
                                      ],
                                    ),
                                    child: AppText(
                                      title,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: Theme.of(context)
                                          .textTheme
                                          .titleSmall
                                          ?.copyWith(
                                            fontWeight: FontWeight.w700,
                                          ),
                                    ),
                                  ),
                                ),
                                if (widget.conversation.isPinned)
                                  Padding(
                                    padding: EdgeInsets.only(left: 4),
                                    child: Icon(
                                      Icons.push_pin_rounded,
                                      size: 14,
                                      color: colorScheme.primary,
                                    ),
                                  ),
                                if (widget.conversation.isFavorite)
                                  const Padding(
                                    padding: EdgeInsets.only(left: 4),
                                    child: Icon(
                                      Icons.star_rounded,
                                      size: 14,
                                      color: Color(0xFFFFC107),
                                    ),
                                  ),
                                if (widget.conversation.isCurrentlyMuted)
                                  const Padding(
                                    padding: EdgeInsets.only(left: 4),
                                    child: Icon(
                                      Icons.volume_off_rounded,
                                      size: 14,
                                      color: Color(0xFF748494),
                                    ),
                                  ),
                                if (!widget.conversation.isActive)
                                  Container(
                                    margin: const EdgeInsets.only(left: 6),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 6,
                                      vertical: 2,
                                    ),
                                    decoration: BoxDecoration(
                                      color: inactiveColor,
                                      borderRadius: BorderRadius.circular(999),
                                    ),
                                    child: const AppText(
                                      'معطلة',
                                      style: TextStyle(
                                        color: Color(0xFF64748B),
                                        fontSize: 10,
                                        fontWeight: FontWeight.w700,
                                      ),
                                    ),
                                  ),
                                if (!isNarrow) ...[
                                  const SizedBox(width: 6),
                                  AppText(
                                    formatConversationTime(widget.conversation),
                                    style: Theme.of(context)
                                        .textTheme
                                        .labelSmall
                                        ?.copyWith(
                                          color: widget.conversation.unreadCount > 0
                                              ? (isDark
                                                  ? unreadColor.withValues(alpha: 0.95)
                                                  : unreadColor)
                                              : onSurfaceVariant,
                                          fontWeight: widget.conversation.unreadCount > 0
                                              ? FontWeight.w700
                                              : FontWeight.w600,
                                        ),
                                  ),
                                ],
                              ],
                            ),
                            const SizedBox(height: 4),
                            Row(
                              children: [
                                if (statusIcon != null) ...[
                                  statusIcon,
                                  const SizedBox(width: 4),
                                ],
                                Expanded(
                                  child: AppText(
                                    preview,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: Theme.of(context).textTheme.bodySmall
                                        ?.copyWith(
                                          color: isTypingPreview
                                              ? colorScheme.primary
                                              : widget.conversation.unreadCount > 0
                                              ? (isDark
                                                  ? unreadColor.withValues(alpha: 0.95)
                                                  : unreadColor)
                                              : widget.conversation.isActive
                                              ? onSurfaceVariant
                                              : onSurfaceVariant.withValues(
                                                  alpha: 0.68,
                                                ),
                                          fontWeight: (isTypingPreview || widget.conversation.unreadCount > 0)
                                              ? FontWeight.w700
                                              : FontWeight.w500,
                                        ),
                                  ),
                                ),
                                if (widget.conversation.unreadCount > 0)
                                  Container(
                                    margin: const EdgeInsets.only(left: 6),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 7,
                                      vertical: 3,
                                    ),
                                    decoration: BoxDecoration(
                                      color: unreadColor,
                                      borderRadius: BorderRadius.circular(999),
                                      boxShadow: [
                                        BoxShadow(
                                          color: unreadColor.withValues(alpha: 0.35),
                                          blurRadius: 4,
                                          offset: const Offset(0, 1),
                                        ),
                                      ],
                                    ),
                                    child: AppText(
                                      '${widget.conversation.unreadCount}',
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelSmall
                                          ?.copyWith(
                                            color: Colors.white,
                                            fontWeight: FontWeight.w800,
                                          ),
                                    ),
                                  ),
                              ],
                            ),
                            if (peer != null) ...[
                              const SizedBox(height: 3),
                              AppText(
                                formatPresenceLabel(peer, live: livePresence),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: Theme.of(context).textTheme.labelSmall
                                    ?.copyWith(
                                      color: presenceColor(peer.presenceStatus, live: livePresence),
                                    ),
                              ),
                            ],
                          ],
                        ),
                      ),
                      SizedBox(width: isNarrow ? 2 : 4),
                      PopupMenuButton<String>(
                        tooltip: AppStrings.current('خيارات المحادثة'),
                        padding: EdgeInsets.zero,
                        constraints: const BoxConstraints(
                          minWidth: 30,
                          minHeight: 30,
                        ),
                        onSelected: (value) {
                          switch (value) {
                            case 'pin':
                              widget.onTogglePin();
                              break;
                            case 'mute':
                              widget.onToggleMute();
                              break;
                            case 'archive':
                              widget.onToggleArchive();
                              break;
                            case 'favorite':
                              widget.onToggleFavorite();
                              break;
                            case 'delete':
                              widget.onDeleteConversation();
                              break;
                          }
                        },
                        itemBuilder: (context) => [
                          PopupMenuItem(
                            value: 'pin',
                            child: AppText(
                              widget.conversation.isPinned
                                  ? 'إزالة التثبيت'
                                  : 'تثبيت المحادثة',
                            ),
                          ),
                          PopupMenuItem(
                            value: 'mute',
                            child: AppText(
                              widget.conversation.isCurrentlyMuted
                                  ? 'إلغاء الكتم'
                                  : 'كتم المحادثة',
                            ),
                          ),
                          PopupMenuItem(
                            value: 'archive',
                            child: AppText(
                              widget.conversation.isArchived
                                  ? 'إلغاء الأرشفة'
                                  : 'أرشفة المحادثة',
                            ),
                          ),
                          PopupMenuItem(
                            value: 'favorite',
                            child: AppText(
                              widget.conversation.isFavorite
                                  ? 'إزالة من المفضلة'
                                  : 'إضافة إلى المفضلة',
                            ),
                          ),
                          const PopupMenuDivider(),
                          const PopupMenuItem(
                            value: 'delete',
                            child: AppText('مسح/مغادرة/حذف'),
                          ),
                        ],
                        icon: Icon(
                          Icons.more_horiz_rounded,
                          size: isNarrow ? 16 : 18,
                          color: colorScheme.onSurfaceVariant,
                        ),
                        // End of PopupMenuButton
                      ),
                      // End of Draggable
                    ],
                  ),
                ),
              ),
            ),
          ),
        
        ));
      },
      ),
    );
  }
}

String _previewText(ChatConversation conversation, [String? currentUserId]) {
  final lastMessage = conversation.lastMessage;
  if (lastMessage == null) {
    return 'ابدأ المحادثة الآن';
  }

  final body = lastMessage.content.isNotEmpty
      ? lastMessage.content
      : switch (lastMessage.messageType) {
          'poll' => '📊 استطلاع رأي',
          'checklist' => '✅ قائمة مهام',
          'image' => '📷 صورة',
          'pdf' => '📄 ملف PDF',
          'audio' => '🎙 ملاحظة صوتية',
          'file' => '📎 ملف مرفق',
          'gif' => '🎞 GIF',
          'system' => 'رسالة النظام',
          _ => 'رسالة',
        };

  final cleanBody = body.replaceAll(RegExp(r'[\r\n]+'), ' ');

  final isMe = currentUserId != null &&
      lastMessage.senderId != null &&
      lastMessage.senderId == currentUserId;

  if (conversation.type == 'direct' ||
      lastMessage.senderName.trim().isEmpty ||
      isMe) {
    return cleanBody;
  }

  return '${lastMessage.senderName}: $cleanBody';
}
