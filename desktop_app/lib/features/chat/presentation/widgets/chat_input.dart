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
  final _attachmentMenuKey = GlobalKey<PopupMenuButtonState<VoidCallback>>();
  final _emojiMenu = MenuController();
  late bool _hasDraft;

  @override
  void initState() {
    super.initState();
    _hasDraft = widget.controller.text.trim().isNotEmpty;
    widget.controller.addListener(_onDraftChanged);
  }

  @override
  void didUpdateWidget(covariant ChatInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onDraftChanged);
      _hasDraft = widget.controller.text.trim().isNotEmpty;
      widget.controller.addListener(_onDraftChanged);
    }
    if (!widget.enabled && _emojiMenu.isOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !widget.enabled && _emojiMenu.isOpen) _emojiMenu.close();
      });
    }
  }

  void _onDraftChanged() {
    final hasDraft = widget.controller.text.trim().isNotEmpty;
    if (hasDraft != _hasDraft) setState(() => _hasDraft = hasDraft);
  }

  FocusNode get _effectiveFocusNode =>
      widget.focusNode ?? (_internalFocusNode ??= FocusNode());

  @override
  void dispose() {
    widget.controller.removeListener(_onDraftChanged);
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
    if (_emojiMenu.isOpen) _emojiMenu.close();
    widget.onSend();
    _effectiveFocusNode.requestFocus();
  }

  Widget _buildAttachmentMenu(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return PopupMenuButton<VoidCallback>(
      key: _attachmentMenuKey,
      tooltip: AppStrings.current('إضافة صور أو ملفات'),
      enabled: widget.enabled && !widget.isUploading,
      onSelected: (action) => action(),
      icon: const Icon(Icons.add_rounded, size: 22),
      position: PopupMenuPosition.over,
      color: colors.surfaceContainer,
      elevation: 3,
      menuPadding: const EdgeInsets.symmetric(vertical: 6),
      style: IconButton.styleFrom(
        backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
        foregroundColor: Theme.of(context).colorScheme.onSecondaryContainer,
      ),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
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
        if (_hasDraft && widget.onOpenQuickReplies != null)
          PopupMenuItem(
            value: widget.onOpenQuickReplies,
            child: const AppText('الردود السريعة'),
          ),
      ],
    );
  }

  Widget _buildAttachmentActions(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final reduceMotion = MediaQuery.disableAnimationsOf(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: 48,
          height: 48,
          child: Stack(
            fit: StackFit.expand,
            children: [
              ExcludeFocus(
                excluding: _hasDraft,
                child: ExcludeSemantics(
                  excluding: _hasDraft,
                  child: IgnorePointer(
                    ignoring: _hasDraft,
                    child: AnimatedOpacity(
                      opacity: _hasDraft ? 0 : 1,
                      duration: reduceMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 140),
                      curve: const Cubic(0.23, 1, 0.32, 1),
                      child: _buildAttachmentMenu(context),
                    ),
                  ),
                ),
              ),
              ExcludeFocus(
                excluding: !_hasDraft,
                child: ExcludeSemantics(
                  excluding: !_hasDraft,
                  child: IgnorePointer(
                    ignoring: !_hasDraft,
                    child: AnimatedOpacity(
                      opacity: _hasDraft ? 1 : 0,
                      duration: reduceMotion
                          ? Duration.zero
                          : const Duration(milliseconds: 140),
                      curve: const Cubic(0.23, 1, 0.32, 1),
                      child: GestureDetector(
                        onSecondaryTap: widget.enabled && !widget.isUploading
                            ? () => _attachmentMenuKey.currentState
                                  ?.showButtonMenu()
                            : null,
                        child: IconButton(
                          tooltip: AppStrings.current('إضافة صورة'),
                          onPressed: widget.enabled && !widget.isUploading
                              ? widget.onPickImage
                              : null,
                          style: IconButton.styleFrom(
                            backgroundColor: colors.secondaryContainer,
                            foregroundColor: colors.onSecondaryContainer,
                          ),
                          icon: const Icon(
                            Icons.photo_library_outlined,
                            size: 22,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
        if (!_hasDraft && widget.onOpenQuickReplies != null) ...[
          const SizedBox(width: 2),
          IconButton(
            tooltip: AppStrings.current('الردود السريعة والقوالب الجاهزة (/)'),
            onPressed: widget.enabled && !widget.isUploading
                ? widget.onOpenQuickReplies
                : null,
            icon: const Icon(Icons.bolt_rounded),
          ),
        ],
      ],
    );
  }

  Widget _buildEmojiButton(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return MenuAnchor(
      controller: _emojiMenu,
      useRootOverlay: true,
      style: const MenuStyle(
        alignment: AlignmentDirectional.bottomEnd,
        padding: WidgetStatePropertyAll(EdgeInsets.zero),
        minimumSize: WidgetStatePropertyAll(Size.zero),
      ),
      menuChildren: [
        Semantics(
          label: AppStrings.current('اختر إيموجي'),
          child: SizedBox(
            width: (size.width - 24).clamp(0.0, 340.0),
            height: (size.height - 96).clamp(0.0, 310.0),
            child: EmojiPickerPanel(
              onEmojiSelected: (emoji) {
                if (!widget.enabled) return;
                widget.controller.value = ChatInput.insertTextAtSelection(
                  widget.controller.value,
                  emoji.emoji,
                );
                widget.onChanged(widget.controller.text);
                _effectiveFocusNode.requestFocus();
              },
            ),
          ),
        ),
      ],
      builder: (context, menu, child) => IconButton(
        tooltip: AppStrings.current('إيموجي'),
        onPressed: widget.enabled
            ? () {
                if (menu.isOpen) {
                  menu.close();
                  _effectiveFocusNode.requestFocus();
                } else {
                  menu.open();
                }
              }
            : null,
        icon: const Icon(Icons.sentiment_satisfied_outlined, size: 22),
      ),
    );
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
                _buildAttachmentActions(context),
                const SizedBox(width: 6),
                Expanded(
                  key: const ValueKey('composer-editor'),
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
                            if (event.logicalKey == LogicalKeyboardKey.escape &&
                                _emojiMenu.isOpen) {
                              _emojiMenu.close();
                              return KeyEventResult.handled;
                            }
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
                                : AppStrings.current(
                                    'هذه المحادثة للقراءة فقط',
                                  ),
                            filled: true,
                            fillColor: colors.surface,
                            suffixIcon: _buildEmojiButton(context),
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
                GestureDetector(
                  onSecondaryTap:
                      (widget.enabled && _hasDraft) && !widget.isEditing
                      ? widget.onSendOptions
                      : null,
                  child: Tooltip(
                    message: AppStrings.current(
                      widget.isEditing ? 'حفظ التعديل' : 'إرسال الرسالة',
                    ),
                    child: FilledButton(
                      focusNode: _sendButtonFocusNode,
                      onPressed: (widget.enabled && _hasDraft)
                          ? _submitMessage
                          : null,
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
