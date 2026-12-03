import 'package:flutter/material.dart';
import 'package:desktop_app/core/localization/app_strings.dart';
import 'package:desktop_app/core/localization/app_text.dart';
import 'package:flutter/services.dart';

import 'chat_text_field_paste_menu.dart';
import 'emoji_picker_panel.dart';

class ChatInput extends StatefulWidget {
  const ChatInput({
    super.key,
    required this.controller,
    this.focusNode,
    required this.onChanged,
    required this.onSend,
    required this.onSendOptions,
    required this.onAttachFile,
    required this.onPickImage,
    required this.onSendScreenshot,
    required this.onOpenReactionPicker,
    this.onSendPoll,
    this.onSendChecklist,
    this.onSendGif,
    this.onOpenQuickReplies,
    this.onPasteFromClipboard,
    this.isEditing = false,
    this.isUploading = false,
    this.uploadProgress = 0,
    this.uploadLabel,
    this.enabled = true,
    this.enterSendsMessage = true,
  });

  final TextEditingController controller;
  final FocusNode? focusNode;
  final ValueChanged<String> onChanged;
  final VoidCallback onSend;
  final VoidCallback onSendOptions;
  final VoidCallback onAttachFile;
  final VoidCallback onPickImage;
  final VoidCallback onSendScreenshot;
  final VoidCallback onOpenReactionPicker;
  final VoidCallback? onSendPoll;
  final VoidCallback? onSendChecklist;
  final VoidCallback? onSendGif;
  final VoidCallback? onOpenQuickReplies;
  final Future<bool> Function()? onPasteFromClipboard;
  final bool isEditing;
  final bool isUploading;
  final double uploadProgress;
  final String? uploadLabel;
  final bool enabled;
  final bool enterSendsMessage;

  static TextEditingValue insertTextAtSelection(
    TextEditingValue value,
    String textToInsert,
  ) {
    final text = value.text;
    final selection = value.selection;

    int start = selection.isValid ? selection.baseOffset : -1;
    int end = selection.isValid ? selection.extentOffset : -1;

    if (start > end) {
      final temp = start;
      start = end;
      end = temp;
    }

    if (start == -1 || end == -1) {
      start = text.length;
      end = text.length;
    }

    final newText = text.replaceRange(start, end, textToInsert);
    return TextEditingValue(
      text: newText,
      selection: TextSelection.collapsed(offset: start + textToInsert.length),
    );
  }

  @override
  State<ChatInput> createState() => _ChatInputState();
}

class _ChatInputState extends State<ChatInput> {
  FocusNode? _internalFocusNode;
  final FocusNode _sendButtonFocusNode = FocusNode(
    canRequestFocus: false,
    skipTraversal: true,
  );
  bool _actionsExpanded = false;

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_internalFocusNode ??= FocusNode());

  @override
  void dispose() {
    _internalFocusNode?.dispose();
    _sendButtonFocusNode.dispose();
    super.dispose();
  }

  Future<void> _handleCustomPasteShortcut() async {
    if (!widget.enabled) return;
    if (widget.onPasteFromClipboard != null) {
      final handledAsFile = await widget.onPasteFromClipboard!();
      if (handledAsFile || !mounted) {
        return;
      }
    }
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text;
    if (text == null || text.isEmpty || !mounted) {
      return;
    }
    widget.controller.value = ChatInput.insertTextAtSelection(
      widget.controller.value,
      text,
    );
    widget.onChanged(widget.controller.text);
  }

  void _submitMessage() {
    if (!widget.enabled) return;
    final text = widget.controller.text.trim();
    if (text.isEmpty) return;
    widget.onSend();
    _effectiveFocusNode.requestFocus();
  }

  void _toggleActions() {
    if (!widget.enabled) {
      return;
    }
    setState(() {
      _actionsExpanded = !_actionsExpanded;
    });
  }

  void _runAction(VoidCallback callback) {
    callback();
    if (_actionsExpanded) {
      setState(() {
        _actionsExpanded = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 14),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surface,
        border: Border(
          top: BorderSide(
            color: Theme.of(context).dividerColor.withValues(alpha: 0.38),
          ),
        ),
      ),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
        decoration: BoxDecoration(
          color: Theme.of(
            context,
          ).colorScheme.surfaceContainerHighest.withValues(alpha: 0.46),
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: Theme.of(context).dividerColor.withValues(alpha: 0.25),
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.isUploading)
              Padding(
                padding: const EdgeInsets.fromLTRB(6, 2, 6, 10),
                child: Row(
                  children: [
                    SizedBox(
                      width: 40,
                      height: 40,
                      child: Stack(
                        alignment: Alignment.center,
                        children: [
                          SizedBox.expand(
                            child: CircularProgressIndicator(
                              strokeWidth: 2.8,
                              value: widget.uploadProgress <= 0
                                  ? null
                                  : widget.uploadProgress,
                              color: const Color(0xFF3390EC),
                              backgroundColor: Theme.of(
                                context,
                              ).colorScheme.surfaceContainerHighest,
                            ),
                          ),
                          Icon(
                            Icons.upload_rounded,
                            size: 18,
                            color: Theme.of(
                              context,
                            ).colorScheme.onSurfaceVariant,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AppText(
                            widget.uploadLabel ?? 'مرفق',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                          const SizedBox(height: 6),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(999),
                            child: LinearProgressIndicator(
                              minHeight: 3,
                              value: widget.uploadProgress <= 0
                                  ? null
                                  : widget.uploadProgress,
                              backgroundColor: Theme.of(
                                context,
                              ).colorScheme.surfaceContainerHighest,
                              color: const Color(0xFF3390EC),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    AppText(
                      '${(widget.uploadProgress * 100).clamp(0, 100).toStringAsFixed(0)}%',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 12,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            Row(
              children: [
                PopupMenuButton<VoidCallback>(
                  tooltip: AppStrings.current('إضافة صور أو ملفات'),
                  enabled: widget.enabled && !widget.isUploading,
                  onSelected: (action) => action(),
                  icon: const Icon(Icons.add_rounded, size: 22),
                  position: PopupMenuPosition.over,
                  color: colors.surfaceContainer,
                  elevation: 3,
                  menuPadding: const EdgeInsets.symmetric(vertical: 6),
                  style: IconButton.styleFrom(
                    backgroundColor: Theme.of(
                      context,
                    ).colorScheme.secondaryContainer,
                    foregroundColor: Theme.of(
                      context,
                    ).colorScheme.onSecondaryContainer,
                  ),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                  itemBuilder: (context) => [
                    PopupMenuItem(
                      value: widget.onPickImage,
                      child: const Row(
                        children: [
                          Icon(Icons.photo_library_outlined),
                          SizedBox(width: 12),
                          AppText('صور'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: widget.onAttachFile,
                      child: const Row(
                        children: [
                          Icon(Icons.description_outlined),
                          SizedBox(width: 12),
                          AppText('ملفات'),
                        ],
                      ),
                    ),
                    PopupMenuItem(
                      value: widget.onSendScreenshot,
                      child: const Row(
                        children: [
                          Icon(Icons.screenshot_monitor_rounded),
                          SizedBox(width: 12),
                          AppText('لقطة شاشة'),
                        ],
                      ),
                    ),
                    // PopupMenuItem(
                    //   value: widget.onOpenReactionPicker,
                    //   child: const Row(
                    //     children: [Icon(Icons.add_reaction_rounded), SizedBox(width: 12), AppText('رياكت')],
                    //   ),
                    // ),
                    if (widget.onSendPoll != null)
                      PopupMenuItem(
                        value: widget.onSendPoll,
                        child: const Row(
                          children: [
                            Icon(Icons.poll_rounded),
                            SizedBox(width: 12),
                            AppText('استطلاع رأي'),
                          ],
                        ),
                      ),
                    if (widget.onSendChecklist != null)
                      PopupMenuItem(
                        value: widget.onSendChecklist,
                        child: const Row(
                          children: [
                            Icon(Icons.checklist_rounded),
                            SizedBox(width: 12),
                            AppText('قائمة مهام'),
                          ],
                        ),
                      ),
                    if (widget.onSendGif != null)
                      PopupMenuItem(
                        value: widget.onSendGif,
                        child: const Row(
                          children: [
                            Icon(Icons.sticky_note_2_rounded),
                            SizedBox(width: 12),
                            AppText('ملصقات'),
                          ],
                        ),
                      ),
                  ],
                ),
                const SizedBox(width: 2),
                IconButton(
                  tooltip: AppStrings.current('إيموجي'),
                  onPressed: widget.enabled && !widget.isUploading
                      ? () {
                          showDialog(
                            context: context,
                            builder: (dialogContext) => Dialog(
                              clipBehavior: Clip.antiAlias,
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: SizedBox(
                                width: 380,
                                height: 440,
                                child: Column(
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        14,
                                        10,
                                        4,
                                        4,
                                      ),
                                      child: Row(
                                        children: [
                                          Expanded(
                                            child: AppText(
                                              'اختر إيموجي',
                                              style: Theme.of(context)
                                                  .textTheme
                                                  .titleLarge
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w800,
                                                  ),
                                            ),
                                          ),
                                          IconButton(
                                            tooltip: AppStrings.current('إغلاق'),
                                            onPressed: () => Navigator.of(
                                              dialogContext,
                                            ).pop(),
                                            icon: const Icon(
                                              Icons.close_rounded,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    const Divider(height: 1),
                                    Expanded(
                                      child: EmojiPickerPanel(
                                        onEmojiSelected: (emoji) {
                                          widget.controller.value =
                                              ChatInput.insertTextAtSelection(
                                                widget.controller.value,
                                                emoji.emoji,
                                              );
                                          widget.onChanged(
                                            widget.controller.text,
                                          );
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        }
                      : null,
                  icon: const Icon(Icons.sentiment_satisfied_outlined),
                ),
                if (widget.onOpenQuickReplies != null) ...[
                  const SizedBox(width: 2),
                  IconButton(
                    tooltip: AppStrings.current('الردود السريعة والقوالب الجاهزة (/)'),
                    onPressed: widget.enabled && !widget.isUploading
                        ? widget.onOpenQuickReplies
                        : null,
                    icon: const Icon(Icons.bolt_rounded),
                  ),
                ],
                const SizedBox(width: 6),
                Expanded(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 140),
                    child: ChatTextFieldPasteMenu(
                      controller: widget.controller,
                      enabled: widget.enabled,
                      onPasteFromClipboard: widget.onPasteFromClipboard,
                      child: Focus(
                        onKeyEvent: (node, event) {
                          if (event is KeyDownEvent ||
                              event is KeyRepeatEvent) {
                            final isControlOrMeta =
                                HardwareKeyboard.instance.isControlPressed ||
                                HardwareKeyboard.instance.isMetaPressed;
                            final isShiftOnly =
                                HardwareKeyboard.instance.isShiftPressed &&
                                !isControlOrMeta &&
                                !HardwareKeyboard.instance.isAltPressed;
                            final isPasteShortcut =
                                (isControlOrMeta &&
                                    !HardwareKeyboard.instance.isAltPressed &&
                                    event.logicalKey ==
                                        LogicalKeyboardKey.keyV) ||
                                (isShiftOnly &&
                                    event.logicalKey ==
                                        LogicalKeyboardKey.insert);
                            if (isPasteShortcut &&
                                widget.enabled &&
                                widget.onPasteFromClipboard != null) {
                              if (event is KeyDownEvent) {
                                _handleCustomPasteShortcut();
                              }
                              return KeyEventResult.handled;
                            }
                          }
                          if (event is KeyDownEvent) {
                            final isEnter =
                                event.logicalKey == LogicalKeyboardKey.enter ||
                                event.logicalKey ==
                                    LogicalKeyboardKey.numpadEnter;
                            if (isEnter) {
                              final isShift =
                                  HardwareKeyboard.instance.isShiftPressed ||
                                  HardwareKeyboard.instance.isAltPressed;
                              final isControlOrMeta =
                                  HardwareKeyboard.instance.isControlPressed ||
                                  HardwareKeyboard.instance.isMetaPressed;
                              if (isShift) {
                                final val = widget.controller.value;
                                widget.controller.value =
                                    ChatInput.insertTextAtSelection(val, '\n');
                                widget.onChanged(widget.controller.text);
                                return KeyEventResult.handled;
                              } else if ((isControlOrMeta ||
                                      widget.enterSendsMessage) &&
                                  widget.enabled) {
                                _submitMessage();
                                return KeyEventResult.handled;
                              }
                            }
                          }
                          return KeyEventResult.ignored;
                        },
                        child: TextField(
                          controller: widget.controller,
                          focusNode: _effectiveFocusNode,
                          enabled: widget.enabled,
                          onChanged: widget.onChanged,
                          keyboardType: TextInputType.multiline,
                          maxLines: null,
                          textAlignVertical: TextAlignVertical.center,
                          textInputAction: widget.enterSendsMessage
                              ? TextInputAction.send
                              : TextInputAction.newline,
                          onSubmitted:
                              widget.enterSendsMessage && widget.enabled
                              ? (_) => _submitMessage()
                              : null,
                          decoration: InputDecoration(
                            hintText: widget.enabled
                                ? (widget.isEditing
                                      ? AppStrings.current('عدّل الرسالة...')
                                      : AppStrings.current('اكتب رسالة...'))
                                : AppStrings.current('هذه المحادثة للقراءة فقط'),
                            filled: true,
                            fillColor: colors.surface,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 11,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: widget.controller,
                  builder: (context, value, _) {
                    final canSend =
                        widget.enabled && value.text.trim().isNotEmpty;
                    return GestureDetector(
                      onSecondaryTap: canSend && !widget.isEditing
                          ? widget.onSendOptions
                          : null,
                      child: Tooltip(
                        message: AppStrings.current(widget.isEditing
                            ? 'حفظ التعديل'
                            : 'إرسال الرسالة'),
                        child: FilledButton(
                          focusNode: _sendButtonFocusNode,
                          onPressed: canSend ? _submitMessage : null,
                          style: FilledButton.styleFrom(
                            minimumSize: const Size(44, 44),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                            padding: EdgeInsets.zero,
                          ),
                          child: Icon(
                            widget.isEditing
                                ? Icons.check_rounded
                                : Icons.send_rounded,
                            size: 20,
                            textDirection: Directionality.of(context),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionChipButton extends StatelessWidget {
  const _ActionChipButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return TextButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: AppText(label),
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        backgroundColor: Theme.of(
          context,
        ).colorScheme.surface.withValues(alpha: 0.92),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(999)),
      ),
    );
  }
}
