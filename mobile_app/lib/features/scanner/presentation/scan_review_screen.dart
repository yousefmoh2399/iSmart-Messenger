import 'dart:io';
import 'package:mobile_app/core/localization/app_strings.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:mobile_app/core/localization/app_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../../shared/models/image_filter_type.dart';
import '../../../shared/models/scan_page.dart';
import '../../../shared/providers/providers.dart';
import '../data/native_scanner_bridge.dart';
import 'widgets/document_scanning_overlay.dart';
import 'widgets/quad_crop_editor.dart';

/// Screen for interactive review, manual quadrilateral cropping, filter selection, and rotation.
///
/// Execution pipeline:
/// - Preview: Fast native warp (maxSide 1600 with in-memory quarterTurns) -> filter.
/// - Rotation: Adjusts quarterTurns and re-generates preview without intermediate rotate files.
/// - Final save: Full-resolution warp(quarterTurns) -> filter (exactly 2 encodes, 0 separate rotateLeft passes).
class ScanReviewScreen extends ConsumerStatefulWidget {
  const ScanReviewScreen({
    super.key,
    required this.rawImagePath,
    required this.sessionId,
    this.pageId,
    this.initialCorners = const [],
    this.initialFilter = 'enhance',
    this.initialQuarterRotations = 0,
    this.imageWidth = 0,
    this.imageHeight = 0,
  });

  final String rawImagePath;
  final String sessionId;
  final String? pageId;
  final List<double> initialCorners; // 8 normalized coordinates
  final String initialFilter;
  final int initialQuarterRotations;
  final int imageWidth;
  final int imageHeight;

  @override
  ConsumerState<ScanReviewScreen> createState() => _ScanReviewScreenState();
}

class _ScanReviewScreenState extends ConsumerState<ScanReviewScreen> {
  late List<double> _corners;
  bool _isEditingCrop = false;
  late String _selectedFilter;
  late int _quarterRotations;

  bool _isBusy = false;
  String? _statusText;

  /// True while the first preview is being made: shows the scanning beam
  /// over the photo instead of a plain spinner.
  bool _showScanIntro = false;
  final Stopwatch _introClock = Stopwatch();
  static const _minIntro = Duration(milliseconds: 1700);

  String? _warpedPreviewPath;
  String? _currentPreviewPath;
  final Map<String, String> _filterCache = {};

  final Set<String> _tempFiles = {};
  int _previewToken = 0;

  final GlobalKey<State<QuadCropEditor>> _cropEditorKey = GlobalKey();

  static const List<({String key, String label, IconData icon})> _filters = [
    (key: 'enhance', label: 'توضيح', icon: Icons.auto_fix_high_rounded),
    (key: 'original', label: 'أصلي', icon: Icons.image_rounded),
    (key: 'lighten', label: 'تفتيح', icon: Icons.wb_sunny_rounded),
    (key: 'gray', label: 'رمادي', icon: Icons.filter_b_and_w_rounded),
    (key: 'eco', label: 'اقتصادي', icon: Icons.format_color_reset_rounded),
    (key: 'no_handwriting', label: 'بدون كتابة يد', icon: Icons.cleaning_services_rounded),
  ];

  @override
  void initState() {
    super.initState();
    _selectedFilter = widget.initialFilter;
    _quarterRotations = widget.initialQuarterRotations % 4;

    if (widget.initialCorners.length == 8) {
      _corners = List<double>.from(widget.initialCorners);
      _isEditingCrop = false;
      _showScanIntro = true;
      _introClock.start();
    } else {
      _corners = [0.05, 0.05, 0.95, 0.05, 0.95, 0.95, 0.05, 0.95];
      _isEditingCrop = true;
    }

    // Imported photos start in crop mode: warp only once the crop is confirmed,
    // so the scanning animation plays over the chosen page.
    if (!_isEditingCrop) _preparePreview();
  }

  @override
  void dispose() {
    _cleanupTempFiles();
    super.dispose();
  }

  void _cleanupTempFiles() {
    for (final path in _tempFiles) {
      try {
        final f = File(path);
        if (f.existsSync()) {
          f.deleteSync();
        }
      } catch (e) {
        debugPrint('[ScanReviewScreen] Error deleting temp file $path: $e');
      }
    }
    _tempFiles.clear();
  }

  /// Starts the scanning beam for the first preview of this page.
  void _startScanIntroIfFirst() {
    if (_currentPreviewPath != null || _showScanIntro) return;
    _showScanIntro = true;
    _introClock
      ..reset()
      ..start();
  }

  Future<void> _preparePreview() async {
    final token = ++_previewToken;
    setState(() {
      _isBusy = true;
      _statusText = 'جار تصحيح المنظور...';
    });

    try {
      final draftsDir = await ref.read(localDocumentStoreProvider).getDraftsDirectory();
      final tag = DateTime.now().millisecondsSinceEpoch;
      final warpedPath = '${draftsDir.path}/preview_warp_$tag.jpg';
      _tempFiles.add(warpedPath);

      // Fast native warp at max 1600px for instant preview with rotation in-memory
      await NativeScannerBridge.warp(
        path: widget.rawImagePath,
        corners: _corners,
        outPath: warpedPath,
        maxSide: 1600,
        quarterTurns: _quarterRotations,
      ).timeout(const Duration(seconds: 20));

      if (token != _previewToken || !mounted) return;

      _warpedPreviewPath = warpedPath;
      _filterCache.clear();

      await _applyFilter(_selectedFilter, parentToken: token);
    } catch (e) {
      if (token != _previewToken || !mounted) return;
      setState(() {
        _isBusy = false;
        _statusText = null;
        _showScanIntro = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: AppText('خطأ أثناء تجهيز المعاينة: $e')),
      );
    }
  }

  Future<void> _applyFilter(String filterKey, {int? parentToken}) async {
    final warped = _warpedPreviewPath;
    if (warped == null) return;

    if (_filterCache.containsKey(filterKey)) {
      setState(() {
        _selectedFilter = filterKey;
        _currentPreviewPath = _filterCache[filterKey];
        _isBusy = false;
        _statusText = null;
      });
      return;
    }

    final token = parentToken ?? ++_previewToken;
    setState(() {
      _isBusy = true;
      _statusText = 'جار تطبيق الفلتر...';
      _selectedFilter = filterKey;
    });

    try {
      final draftsDir = await ref.read(localDocumentStoreProvider).getDraftsDirectory();
      final tag = DateTime.now().millisecondsSinceEpoch;
      final filteredPath = '${draftsDir.path}/preview_${filterKey}_$tag.jpg';
      _tempFiles.add(filteredPath);

      await NativeScannerBridge.applyFilter(
        path: warped,
        filter: filterKey,
        outPath: filteredPath,
        maxSide: 1600,
      ).timeout(const Duration(seconds: 20));

      if (token != _previewToken || !mounted) return;

      _filterCache[filterKey] = filteredPath;
      await _finishScanIntro();
      if (token != _previewToken || !mounted) return;
      setState(() {
        _currentPreviewPath = filteredPath;
        _isBusy = false;
        _statusText = null;
      });
    } catch (e) {
      if (token != _previewToken || !mounted) return;
      setState(() {
        _isBusy = false;
        _statusText = null;
        _showScanIntro = false;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: AppText('خطأ أثناء تطبيق الفلتر: $e')),
      );
    }
  }

  /// Lets the scanning beam run for a moment even when processing is fast,
  /// then hands over to the clean page.
  Future<void> _finishScanIntro() async {
    if (!_showScanIntro) return;
    final remaining = _minIntro - _introClock.elapsed;
    if (remaining > Duration.zero) await Future<void>.delayed(remaining);
    if (!mounted) return;
    HapticFeedback.mediumImpact();
    setState(() => _showScanIntro = false);
  }

  Future<void> _rotateLeft() async {
    if (_isBusy) return;
    _quarterRotations = (_quarterRotations + 1) % 4;
    await _preparePreview();
  }

  Future<void> _confirmAndSave() async {
    setState(() {
      _isBusy = true;
      _statusText = 'جار حفظ المستند بجودة كاملة...';
    });

    final intermediateFiles = <String>[];
    try {
      final pageId = widget.pageId ?? const Uuid().v4();
      final draftsDir = await ref.read(localDocumentStoreProvider).getDraftsDirectory();
      final fullWarpPath = '${draftsDir.path}/full_warp_$pageId.jpg';
      final fullFilteredPath = '${draftsDir.path}/full_filtered_$pageId.jpg';
      intermediateFiles.addAll([fullWarpPath, fullFilteredPath]);

      // 1. Hardware-accelerated warp (+ in-memory rotation before single encode)
      // Capped at 2048px (200 DPI A4) so PdfBuilderService hits its 0ms fast path directly!
      await NativeScannerBridge.warp(
        path: widget.rawImagePath,
        corners: _corners,
        outPath: fullWarpPath,
        maxSide: 2048,
        quarterTurns: _quarterRotations,
      ).timeout(const Duration(seconds: 20));

      // 2. Native OpenCV filter directly on the rotated warped document
      await NativeScannerBridge.applyFilter(
        path: fullWarpPath,
        filter: _selectedFilter,
        outPath: fullFilteredPath,
        maxSide: 2048,
      ).timeout(const Duration(seconds: 20));

      // 3. Save directly into session files without memory overhead
      final savedPath = await ref.read(localDocumentStoreProvider).savePageFile(
        sessionId: widget.sessionId,
        pageId: pageId,
        sourcePath: fullFilteredPath,
      );

      // 5. Preserve raw capture inside session directory for non-destructive re-warps
      String preservedRawPath = widget.rawImagePath;
      if (!preservedRawPath.contains(widget.sessionId)) {
        preservedRawPath = await ref.read(localDocumentStoreProvider).importRawScanFile(
          sessionId: widget.sessionId,
          sourcePath: widget.rawImagePath,
        );
      }

      // Clean up intermediate full-res files immediately
      for (final p in intermediateFiles) {
        try {
          final f = File(p);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
      }

      if (!mounted) return;
      Navigator.of(context).pop(
        ScanPage(
          id: pageId,
          imagePath: savedPath,
          createdAt: DateTime.now(),
          originalPath: preservedRawPath,
          corners: _corners,
          filter: ImageFilterType.fromKey(_selectedFilter),
          quarterTurns: _quarterRotations,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isBusy = false;
        _statusText = null;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: AppText('خطأ أثناء حفظ الصفحة: $e')),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return Scaffold(
      backgroundColor: const Color(0xFF0F1115),
      appBar: AppBar(
        backgroundColor: const Color(0xFF16181F),
        foregroundColor: Colors.white,
        iconTheme: const IconThemeData(color: Colors.white),
        actionsIconTheme: const IconThemeData(color: Colors.white),
        elevation: 0,
        title: AppText(
          _isEditingCrop ? 'تحديد حدود المستند' : 'مراجعة المسح',
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 17),
        ),
        leading: IconButton(
          icon: const Icon(Icons.arrow_back_ios_new_rounded, size: 20),
          onPressed: () => Navigator.of(context).pop(),
        ),
        actions: [
          if (!_isEditingCrop)
            TextButton.icon(
              icon: const Icon(Icons.crop_rounded, size: 18),
              label: const AppText('تعديل الحواف'),
              style: TextButton.styleFrom(
                foregroundColor: Colors.white70,
                textStyle: const TextStyle(fontWeight: FontWeight.w600),
              ),
              onPressed: _isBusy
                  ? null
                  : () {
                      setState(() => _isEditingCrop = true);
                    },
            ),
          TextButton(
            onPressed: _isBusy
                ? null
                : () {
                    if (_isEditingCrop) {
                      setState(() {
                        _isEditingCrop = false;
                        _startScanIntroIfFirst();
                      });
                      _preparePreview();
                    } else {
                      _confirmAndSave();
                    }
                  },
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFF00E676),
              textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
            ),
            child: AppText(_isEditingCrop ? 'معاينة' : 'حفظ'),
          ),
        ],
      ),
      body: Stack(
        fit: StackFit.expand,
        children: [
          // Main Content View
          Column(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Center(
                    child: _showScanIntro
                        ? DocumentScanningOverlay(
                            imagePath: widget.rawImagePath,
                            corners: _corners,
                            imageWidth: widget.imageWidth,
                            imageHeight: widget.imageHeight,
                          )
                        : _isEditingCrop
                        ? QuadCropEditor(
                            key: _cropEditorKey,
                            imagePath: widget.rawImagePath,
                            initialCorners: _corners,
                            imageWidth: widget.imageWidth,
                            imageHeight: widget.imageHeight,
                            onCornersChanged: (newCorners) {
                              _corners = newCorners;
                            },
                          )
                        : _buildPreviewDisplay(),
                  ),
                ),
              ),

              // Bottom Control Panel
              if (_isEditingCrop) _buildCropToolbar() else _buildReviewToolbar(theme),
            ],
          ),

          // Loading Overlay
          if (_isBusy && !_showScanIntro)
            Container(
              color: Colors.black54,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E222D),
                    borderRadius: BorderRadius.circular(14),
                    boxShadow: const [
                      BoxShadow(color: Colors.black38, blurRadius: 16),
                    ],
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const CircularProgressIndicator(
                        valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF00E676)),
                        strokeWidth: 3,
                      ),
                      if (_statusText != null) ...[
                        const SizedBox(height: 14),
                        AppText(
                          _statusText!,
                          style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildPreviewDisplay() {
    final preview = _currentPreviewPath;
    if (preview == null) {
      return const Center(
        child: CircularProgressIndicator(
          valueColor: AlwaysStoppedAnimation<Color>(Color(0xFF00E676)),
        ),
      );
    }

    // The clean page "lands" after the scan: a quick fade and settle.
    return TweenAnimationBuilder<double>(
      key: ValueKey(preview),
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 420),
      curve: Curves.easeOutBack,
      builder: (context, t, child) => Opacity(
        opacity: t.clamp(0.0, 1.0),
        child: Transform.scale(scale: 0.94 + 0.06 * t, child: child),
      ),
      child: _previewImage(preview),
    );
  }

  Widget _previewImage(String preview) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: Image.file(
        File(preview),
        fit: BoxFit.contain,
        errorBuilder: (_, __, ___) => const Center(
          child: Icon(Icons.broken_image_rounded, size: 48, color: Colors.white38),
        ),
      ),
    );
  }

  Widget _buildCropToolbar() {
    final outlined = OutlinedButton.styleFrom(
      foregroundColor: Colors.white70,
      side: const BorderSide(color: Colors.white24),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    );
    return Container(
      color: const Color(0xFF16181F),
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      child: SafeArea(
        top: false,
        child: Row(
          children: [
            Expanded(
              flex: 4,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.auto_fix_high_rounded, size: 18),
                label: const AppText('تلقائي', maxLines: 1),
                style: outlined,
                onPressed: () {
                  setState(() {
                    _corners = List<double>.from(widget.initialCorners.length == 8
                        ? widget.initialCorners
                        : [0.05, 0.05, 0.95, 0.05, 0.95, 0.95, 0.05, 0.95]);
                  });
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 4,
              child: OutlinedButton.icon(
                icon: const Icon(Icons.fullscreen_rounded, size: 18),
                label: const AppText('كامل الصورة', maxLines: 1),
                style: outlined,
                onPressed: () {
                  setState(() {
                    _corners = [0.0, 0.0, 1.0, 0.0, 1.0, 1.0, 0.0, 1.0];
                  });
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 5,
              child: ElevatedButton.icon(
                icon: const Icon(Icons.document_scanner_rounded, size: 18),
                label: const AppText('مسح', maxLines: 1),
                style: ElevatedButton.styleFrom(
                  backgroundColor: const Color(0xFF00E676),
                  foregroundColor: Colors.black,
                  textStyle: const TextStyle(fontWeight: FontWeight.w800),
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 12),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                onPressed: _isBusy
                    ? null
                    : () {
                        setState(() {
                          _isEditingCrop = false;
                          _startScanIntroIfFirst();
                        });
                        _preparePreview();
                      },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildReviewToolbar(ThemeData theme) {
    return Container(
      color: const Color(0xFF16181F),
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: SafeArea(
        top: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Filter Pills Horizontal List
            SizedBox(
              height: 44,
              child: ListView.separated(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: _filters.length,
                separatorBuilder: (_, __) => const SizedBox(width: 8),
                itemBuilder: (context, index) {
                  final filter = _filters[index];
                  final isSelected = filter.key == _selectedFilter;

                  return InkWell(
                    borderRadius: BorderRadius.circular(22),
                    onTap: _isBusy ? null : () => _applyFilter(filter.key),
                    child: AnimatedContainer(
                      duration: const Duration(milliseconds: 180),
                      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                      decoration: BoxDecoration(
                        color: isSelected ? const Color(0xFF00E676) : const Color(0xFF222631),
                        borderRadius: BorderRadius.circular(22),
                        border: Border.all(
                          color: isSelected ? const Color(0xFF00E676) : Colors.white10,
                          width: 1.2,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            filter.icon,
                            size: 17,
                            color: isSelected ? Colors.black : Colors.white70,
                          ),
                          const SizedBox(width: 6),
                          AppText(
                            filter.label,
                            style: TextStyle(
                              color: isSelected ? Colors.black : Colors.white,
                              fontWeight: isSelected ? FontWeight.w800 : FontWeight.w500,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                  );
                },
              ),
            ),
            const SizedBox(height: 10),

            // Actions row: Rotate & Edit Crop
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  IconButton.filledTonal(
                    tooltip: AppStrings.current('تدوير 90 درجة'),
                    icon: const Icon(Icons.rotate_left_rounded, size: 22),
                    style: IconButton.styleFrom(
                      backgroundColor: const Color(0xFF222631),
                      foregroundColor: Colors.white,
                    ),
                    onPressed: _isBusy ? null : _rotateLeft,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: TextButton.icon(
                      icon: const Icon(Icons.crop_rounded, size: 20),
                      label: const AppText('إعادة القص', maxLines: 1),
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.white70,
                        backgroundColor: const Color(0xFF222631),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: _isBusy
                          ? null
                          : () {
                              setState(() => _isEditingCrop = true);
                            },
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton.icon(
                      icon: const Icon(Icons.done_all_rounded, size: 20),
                      label: const AppText('حفظ الصفحة', maxLines: 1),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: const Color(0xFF00E676),
                        foregroundColor: Colors.black,
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 12),
                        textStyle: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                      ),
                      onPressed: _isBusy ? null : _confirmAndSave,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
