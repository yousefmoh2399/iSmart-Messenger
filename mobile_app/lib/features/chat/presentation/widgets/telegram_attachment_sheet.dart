import 'dart:typed_data';

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_app/core/localization/app_strings.dart';
import 'package:mobile_app/core/localization/app_text.dart';
import 'package:photo_manager/photo_manager.dart';

import 'attachment_bottom_sheet.dart';

/// Photos/videos picked in [TelegramAttachmentSheet] to send together, with
/// an optional caption for the group.
class AttachmentMediaSelection {
  const AttachmentMediaSelection({required this.paths, this.caption});

  final List<String> paths;
  final String? caption;
}

/// Opens the Telegram-style attachment sheet. It resolves to:
/// - [AttachmentMediaSelection] for one or more photos chosen in the grid,
/// - a `String` path when a single photo was tapped (open it in the editor),
/// - an [AttachmentBottomSheetResult] for the tools in the bottom bar.
Future<Object?> showTelegramAttachmentSheet(BuildContext context) {
  return showModalBottomSheet<Object?>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.35),
    builder: (_) => const TelegramAttachmentSheet(),
  );
}

class TelegramAttachmentSheet extends StatefulWidget {
  const TelegramAttachmentSheet({super.key});

  @override
  State<TelegramAttachmentSheet> createState() =>
      _TelegramAttachmentSheetState();
}

class _TelegramAttachmentSheetState extends State<TelegramAttachmentSheet> {
  static const _pageSize = 60;
  static const _maxSelection = 30;

  final _assets = <AssetEntity>[];
  final _selected = <AssetEntity>[];
  final _caption = TextEditingController();
  AssetPathEntity? _album;
  PermissionState? _permission;
  bool _loading = true;
  bool _hasMore = true;
  bool _resolving = false;
  int _page = 0;

  @override
  void initState() {
    super.initState();
    _init();
  }

  @override
  void dispose() {
    _caption.dispose();
    super.dispose();
  }

  Future<void> _init({bool request = false}) async {
    try {
      const option = PermissionRequestOption(
        androidPermission: AndroidPermission(
          type: RequestType.common,
          mediaLocation: false,
        ),
      );
      var permission = request
          ? await PhotoManager.requestPermissionExtend(requestOption: option)
          : await PhotoManager.getPermissionState(requestOption: option);
      if (!request && permission == PermissionState.notDetermined) {
        // First open: ask right away, the way Telegram does.
        permission =
            await PhotoManager.requestPermissionExtend(requestOption: option);
      }
      if (!mounted) return;
      setState(() => _permission = permission);
      if (!permission.hasAccess) {
        setState(() => _loading = false);
        return;
      }
      final paths = await PhotoManager.getAssetPathList(
        type: RequestType.common,
        onlyAll: true,
      );
      _album = paths.isEmpty ? null : paths.first;
      await _loadMore();
    } catch (_) {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _loadMore() async {
    final album = _album;
    if (album == null) {
      setState(() {
        _loading = false;
        _hasMore = false;
      });
      return;
    }
    final page = await album.getAssetListPaged(page: _page, size: _pageSize);
    if (!mounted) return;
    setState(() {
      _assets.addAll(page);
      _page++;
      _hasMore = page.length == _pageSize;
      _loading = false;
    });
  }

  bool _onScroll(ScrollNotification notification) {
    if (_hasMore &&
        !_loading &&
        notification.metrics.extentAfter < 600) {
      _loading = true;
      _loadMore();
    }
    return false;
  }

  void _toggle(AssetEntity asset) {
    HapticFeedback.selectionClick();
    setState(() {
      if (_selected.contains(asset)) {
        _selected.remove(asset);
      } else if (_selected.length < _maxSelection) {
        _selected.add(asset);
      }
    });
  }

  Future<String?> _pathOf(AssetEntity asset) async {
    final file = await asset.file;
    return file?.path;
  }

  Future<void> _openSingle(AssetEntity asset) async {
    if (_resolving) return;
    setState(() => _resolving = true);
    final path = await _pathOf(asset);
    if (!mounted) return;
    setState(() => _resolving = false);
    if (path != null) Navigator.pop(context, path);
  }

  Future<void> _sendSelection() async {
    if (_resolving || _selected.isEmpty) return;
    setState(() => _resolving = true);
    final paths = <String>[];
    for (final asset in _selected) {
      final path = await _pathOf(asset);
      if (path != null) paths.add(path);
    }
    if (!mounted) return;
    setState(() => _resolving = false);
    if (paths.isEmpty) return;
    final caption = _caption.text.trim();
    Navigator.pop(
      context,
      AttachmentMediaSelection(
        paths: paths,
        caption: caption.isEmpty ? null : caption,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final hasSelection = _selected.isNotEmpty;
    return DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.62,
      minChildSize: 0.35,
      maxChildSize: 1,
      snap: true,
      snapSizes: const [0.62],
      builder: (context, scrollController) => ClipRRect(
        borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
        child: Material(
          color: colors.surface,
          child: Column(
            children: [
              _SheetHeader(
                selectedCount: _selected.length,
                onClear: hasSelection
                    ? () => setState(() => _selected.clear())
                    : null,
                onClose: () => Navigator.pop(context),
              ),
              Expanded(
                child: NotificationListener<ScrollNotification>(
                  onNotification: _onScroll,
                  child: _buildGrid(context, scrollController),
                ),
              ),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 240),
                switchInCurve: Curves.easeOutCubic,
                switchOutCurve: Curves.easeInCubic,
                transitionBuilder: (child, animation) => SlideTransition(
                  position: Tween<Offset>(
                    begin: const Offset(0, 0.6),
                    end: Offset.zero,
                  ).animate(animation),
                  child: FadeTransition(opacity: animation, child: child),
                ),
                child: hasSelection
                    ? _CaptionBar(
                        key: const ValueKey('caption'),
                        controller: _caption,
                        count: _selected.length,
                        busy: _resolving,
                        onSend: _sendSelection,
                      )
                    : _ToolsBar(
                        key: const ValueKey('tools'),
                        onSelected: (result) => Navigator.pop(context, result),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildGrid(BuildContext context, ScrollController controller) {
    final permission = _permission;
    if (permission != null && !permission.hasAccess) {
      return ListView(
        controller: controller,
        padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
        children: [
          Icon(
            CupertinoIcons.photo_on_rectangle,
            size: 56,
            color: Theme.of(context).colorScheme.primary,
          ),
          const SizedBox(height: 14),
          const AppText(
            'اسمح بالوصول للصور عشان تختار وتبعت بسرعة من هنا',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 16),
          Center(
            child: FilledButton(
              onPressed: () async {
                if (permission == PermissionState.denied) {
                  await PhotoManager.openSetting();
                } else {
                  await _init(request: true);
                }
              },
              child: const AppText('السماح بالوصول'),
            ),
          ),
        ],
      );
    }
    if (_assets.isEmpty && _loading) {
      return const Center(child: CupertinoActivityIndicator());
    }
    return GridView.builder(
      controller: controller,
      padding: const EdgeInsets.all(2),
      gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        mainAxisSpacing: 2,
        crossAxisSpacing: 2,
      ),
      itemCount: _assets.length + 1,
      itemBuilder: (context, index) {
        if (index == 0) {
          return _CameraTile(
            onTap: () =>
                Navigator.pop(context, AttachmentBottomSheetResult.camera),
          );
        }
        final asset = _assets[index - 1];
        final order = _selected.indexOf(asset);
        return _MediaTile(
          key: ValueKey(asset.id),
          asset: asset,
          order: order < 0 ? null : order + 1,
          onTap: () => _selected.isNotEmpty ? _toggle(asset) : _openSingle(asset),
          onToggle: () => _toggle(asset),
        );
      },
    );
  }
}

class _SheetHeader extends StatelessWidget {
  const _SheetHeader({
    required this.selectedCount,
    required this.onClear,
    required this.onClose,
  });

  final int selectedCount;
  final VoidCallback? onClear;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Column(
      children: [
        const SizedBox(height: 6),
        Container(
          width: 36,
          height: 4,
          decoration: BoxDecoration(
            color: colors.onSurfaceVariant.withValues(alpha: 0.35),
            borderRadius: BorderRadius.circular(2),
          ),
        ),
        SizedBox(
          height: 48,
          child: Row(
            children: [
              IconButton(
                tooltip: AppStrings.current('إغلاق'),
                onPressed: onClose,
                icon: const Icon(Icons.close_rounded),
              ),
              Expanded(
                child: AnimatedSwitcher(
                  duration: const Duration(milliseconds: 180),
                  child: AppText(
                    selectedCount == 0
                        ? 'المعرض'
                        : 'تم تحديد $selectedCount',
                    key: ValueKey(selectedCount == 0),
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 48,
                child: onClear == null
                    ? null
                    : IconButton(
                        tooltip: AppStrings.current('إلغاء التحديد'),
                        onPressed: onClear,
                        icon: const Icon(Icons.deselect_rounded),
                      ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _CameraTile extends StatelessWidget {
  const _CameraTile({required this.onTap});

  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: const Color(0xFF1C1C1E),
      child: InkWell(
        onTap: onTap,
        child: const Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(CupertinoIcons.camera_fill, color: Colors.white, size: 30),
            SizedBox(height: 6),
            AppText(
              'الكاميرا',
              style: TextStyle(color: Colors.white, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}

class _MediaTile extends StatelessWidget {
  const _MediaTile({
    super.key,
    required this.asset,
    required this.order,
    required this.onTap,
    required this.onToggle,
  });

  final AssetEntity asset;
  final int? order;
  final VoidCallback onTap;
  final VoidCallback onToggle;

  String _duration(int seconds) {
    final m = seconds ~/ 60;
    final s = (seconds % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  @override
  Widget build(BuildContext context) {
    final selected = order != null;
    final accent = Theme.of(context).colorScheme.primary;
    return GestureDetector(
      onTap: onTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          ColoredBox(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            child: AnimatedScale(
              scale: selected ? 0.86 : 1,
              duration: const Duration(milliseconds: 200),
              curve: Curves.easeOutCubic,
              child: _Thumbnail(asset: asset),
            ),
          ),
          if (asset.type == AssetType.video)
            PositionedDirectional(
              start: 6,
              bottom: 5,
              child: Row(
                children: [
                  const Icon(
                    CupertinoIcons.video_camera_solid,
                    color: Colors.white,
                    size: 14,
                    shadows: [Shadow(blurRadius: 4)],
                  ),
                  const SizedBox(width: 3),
                  Text(
                    _duration(asset.duration),
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      shadows: [Shadow(blurRadius: 4)],
                    ),
                  ),
                ],
              ),
            ),
          PositionedDirectional(
            top: 0,
            end: 0,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: onToggle,
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 180),
                  curve: Curves.easeOutBack,
                  width: 24,
                  height: 24,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected
                        ? accent
                        : Colors.black.withValues(alpha: 0.18),
                    border: Border.all(color: Colors.white, width: 1.6),
                  ),
                  alignment: Alignment.center,
                  child: AnimatedSwitcher(
                    duration: const Duration(milliseconds: 160),
                    transitionBuilder: (child, animation) =>
                        ScaleTransition(scale: animation, child: child),
                    child: selected
                        ? Text(
                            '$order',
                            key: ValueKey(order),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Thumbnail extends StatefulWidget {
  const _Thumbnail({required this.asset});

  final AssetEntity asset;

  @override
  State<_Thumbnail> createState() => _ThumbnailState();
}

class _ThumbnailState extends State<_Thumbnail> {
  late final Future<Uint8List?> _bytes = widget.asset.thumbnailDataWithSize(
    const ThumbnailSize.square(240),
    quality: 80,
  );

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List?>(
      future: _bytes,
      builder: (context, snapshot) {
        final bytes = snapshot.data;
        return AnimatedOpacity(
          opacity: bytes == null ? 0 : 1,
          duration: const Duration(milliseconds: 150),
          child: bytes == null
              ? const SizedBox.expand()
              : Image.memory(bytes, fit: BoxFit.cover, gaplessPlayback: true),
        );
      },
    );
  }
}

class _ToolsBar extends StatelessWidget {
  const _ToolsBar({super.key, required this.onSelected});

  final ValueChanged<AttachmentBottomSheetResult> onSelected;

  @override
  Widget build(BuildContext context) {
    final tools = <(IconData, String, Color, AttachmentBottomSheetResult)>[
      (CupertinoIcons.photo_fill, 'المعرض', const Color(0xFF3390EC),
          AttachmentBottomSheetResult.image),
      (CupertinoIcons.doc_fill, 'ملف', const Color(0xFF29B6F6),
          AttachmentBottomSheetResult.file),
      (Icons.poll_rounded, 'استطلاع', const Color(0xFFF5A623),
          AttachmentBottomSheetResult.poll),
      (Icons.checklist_rounded, 'مهام', const Color(0xFF34C759),
          AttachmentBottomSheetResult.checklist),
      (Icons.sticky_note_2_rounded, 'ملصقات', const Color(0xFFFF5E8A),
          AttachmentBottomSheetResult.gif),
      (Icons.add_reaction_rounded, 'تفاعل', const Color(0xFFAF52DE),
          AttachmentBottomSheetResult.reaction),
    ];
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          top: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.4)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: SizedBox(
          height: 78,
          child: Row(
            children: [
              for (final (icon, label, color, result) in tools)
                Expanded(
                  child: InkWell(
                    onTap: () => onSelected(result),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          width: 44,
                          height: 44,
                          decoration: BoxDecoration(
                            color: color,
                            shape: BoxShape.circle,
                          ),
                          child: Icon(icon, color: Colors.white, size: 22),
                        ),
                        const SizedBox(height: 5),
                        AppText(
                          label,
                          maxLines: 1,
                          style: TextStyle(
                            fontSize: 11,
                            color: colors.onSurfaceVariant,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _CaptionBar extends StatelessWidget {
  const _CaptionBar({
    super.key,
    required this.controller,
    required this.count,
    required this.busy,
    required this.onSend,
  });

  final TextEditingController controller;
  final int count;
  final bool busy;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surface,
        border: Border(
          top: BorderSide(color: colors.outlineVariant.withValues(alpha: 0.4)),
        ),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: EdgeInsets.fromLTRB(
            10,
            8,
            10,
            8 + MediaQuery.viewInsetsOf(context).bottom,
          ),
          child: Row(
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  minLines: 1,
                  maxLines: 4,
                  textInputAction: TextInputAction.newline,
                  decoration: InputDecoration(
                    hintText: AppStrings.current('أضف تعليقاً...'),
                    isDense: true,
                    filled: true,
                    fillColor: colors.onSurface.withValues(alpha: 0.05),
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(20),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Badge(
                label: Text('$count'),
                backgroundColor: colors.surface,
                textColor: colors.primary,
                offset: const Offset(-2, -2),
                child: Material(
                  color: colors.primary,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: busy ? null : onSend,
                    child: SizedBox(
                      width: 46,
                      height: 46,
                      child: busy
                          ? const CupertinoActivityIndicator(color: Colors.white)
                          : Icon(
                              Icons.send_rounded,
                              color: colors.onPrimary,
                              textDirection: TextDirection.ltr,
                            ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
