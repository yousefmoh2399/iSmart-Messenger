import 'dart:async';
import 'package:mobile_app/core/localization/app_strings.dart';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/cupertino.dart';
import 'package:mobile_app/core/localization/app_text.dart';
import 'package:flutter/material.dart';
import 'dart:math';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:open_filex/open_filex.dart';
import 'package:path/path.dart' as p;
import 'package:share_plus/share_plus.dart';

import 'package:uuid/uuid.dart';

import '../../../core/utils/formatters.dart';
import '../../../core/utils/share_origin.dart';
import '../../../shared/models/document_folder.dart';
import '../../../shared/models/remote_document.dart';
import '../../../shared/providers/providers.dart';
import '../../../shared/services/document_folder_service.dart';
import '../../../shared/services/remote_desktop_file_service.dart';
import '../../../shared/services/remote_print_service.dart';
import '../../../shared/widgets/app_loading_placeholders.dart';
import '../../../shared/widgets/shimmer_skeleton.dart';
import '../../chat/models/chat_models.dart';
import '../../../shared/models/pending_upload.dart';
import 'upload_summary_screen.dart';

class MyFilesScreen extends ConsumerStatefulWidget {
  const MyFilesScreen({super.key, this.launchDesktopSendPickerOnOpen = false});

  final bool launchDesktopSendPickerOnOpen;

  @override
  ConsumerState<MyFilesScreen> createState() => _MyFilesScreenState();
}

class _PrinterSelectionResult {
  const _PrinterSelectionResult({
    required this.confirmed,
    required this.printerName,
  });

  final bool confirmed;
  final String? printerName;
}

enum _DocumentMenuAction {
  open,
  print,
  sendToDesktop,
  sendToChat,
  share,
  rename,
  moveToFolder,
  removeFromFolder,
  delete,
}

enum _PendingMenuAction {
  upload,
  print,
  sendToDesktop,
  sendToChat,
  share,
  open,
  moveToFolder,
  removeFromFolder,
  delete,
}

class _MyFilesScreenState extends ConsumerState<MyFilesScreen> {
  final _searchController = TextEditingController();
  bool _isDownloading = false;
  double _downloadProgress = 0;
  String? _downloadingFileName;
  bool _isPrinting = false;
  String? _printingFileName;
  final Set<String> _printingItemIds = <String>{};
  final Map<String, String> _itemIdToClientRequestId = <String, String>{};
  bool _isSendingToDesktop = false;
  String? _sendingFileName;
  double _desktopSendProgress = 0;
  String? _desktopSendStageMessage;
  bool _isSendingToChat = false;
  String? _sendingChatFileName;

  // ── View mode ──────────────────────────────────────────────────────────────
  /// true = grid (2 cols), false = list
  bool _isGridView = false;

  // ── Folder navigation ──────────────────────────────────────────────────────
  /// null = root (no folder selected)
  String? _currentFolderId;
  int _selectedFilterIndex = 0; // 0: الكل, 1: المجلدات, 2: PDF, 3: صور, 4: محلية

  // ── Drag-to-folder selection ──────────────────────────────────────────────


  void _goBack() {
    if (_currentFolderId == null) return;
    final folders = ref.read(documentFoldersProvider).valueOrNull ?? [];
    final currentFolder = folders.where((f) => f.id == _currentFolderId).firstOrNull;
    setState(() {
      _currentFolderId = currentFolder?.parentId;
    });
  }

  @override
  void initState() {
    super.initState();
    // تحديث قائمة الملفات بسلاسة عند كل دخول للشاشة
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        ref.read(remoteDocumentsControllerProvider.notifier).refresh();
      }
    });
    if (widget.launchDesktopSendPickerOnOpen) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _sendLocalFileToDesktop();
        }
      });
    }
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  List<RemoteDocument> _filter(List<RemoteDocument> documents) {
    final query = _searchController.text.trim().toLowerCase();
    if (query.isEmpty) return documents;
    return documents
        .where((document) => document.fileName.toLowerCase().contains(query))
        .toList();
  }

  // ── Folder management ──────────────────────────────────────────────────────

  Future<void> _createFolder() async {
    final controller = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const AppText('فولدر جديد'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration:  InputDecoration(
            hintText: AppStrings.current('اسم الفولدر'),
            prefixIcon: Icon(Icons.folder_outlined),
          ),
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const AppText('إلغاء'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(ctx, controller.text.trim()),
            child: const AppText('إنشاء'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    if (!mounted) return;
    final color = Colors.primaries[Random().nextInt(Colors.primaries.length)].value;
    await ref.read(documentFoldersProvider.notifier).createFolder(name, parentId: _currentFolderId, colorValue: color);
  }

  Future<void> _renameFolder(DocumentFolder folder) async {
    final controller = TextEditingController(text: folder.name);
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const AppText('إعادة تسمية الفولدر'),
        content: TextField(
          controller: controller,
          autofocus: true,
          decoration:  InputDecoration(hintText: AppStrings.current('اسم الفولدر')),
          textInputAction: TextInputAction.done,
          onSubmitted: (v) => Navigator.pop(ctx, v.trim()),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const AppText('إلغاء'),
          ),
          FilledButton(
            onPressed: () =>
                Navigator.pop(ctx, controller.text.trim()),
            child: const AppText('حفظ'),
          ),
        ],
      ),
    );
    if (name == null || name.isEmpty) return;
    if (!mounted) return;
    await ref
        .read(documentFoldersProvider.notifier)
        .renameFolder(folder.id, name);
  }

  Future<void> _deleteFolder(DocumentFolder folder) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const AppText('حذف الفولدر'),
        content: AppText(
          'سيتم حذف الفولدر «${folder.name}» والملفات ستعود للقائمة الرئيسية.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const AppText('إلغاء'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
                backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const AppText('حذف'),
          ),
        ],
      ),
    );
    if (confirm != true) return;
    if (!mounted) return;
    await ref
        .read(documentFoldersProvider.notifier)
        .deleteFolder(folder.id);
    if (mounted && _currentFolderId == folder.id) {
      setState(() => _currentFolderId = null);
    }
  }

  /// Shows a bottom-sheet picker for the user to choose a target folder,
  /// then moves [documentId] into that folder.
  Future<void> _showMoveFolderPicker(String documentId) async {
    final folders =
        ref.read(documentFoldersProvider).valueOrNull ?? [];
    if (folders.isEmpty) {
      // No folders yet — offer to create one first
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: const AppText('أنشئ فولدراً أولاً باستخدام زر +'),
          action: SnackBarAction(
            label: 'إنشاء',
            onPressed: () async {
              await _createFolder();
              if (mounted) {
                await Future.delayed(const Duration(milliseconds: 300));
                if (mounted) _showMoveFolderPicker(documentId);
              }
            },
          ),
        ),
      );
      return;
    }

    final targetFolderId = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Padding(
              padding: EdgeInsets.fromLTRB(16, 4, 16, 12),
              child: AppText(
                'اختر الفولدر',
                style: TextStyle(
                    fontWeight: FontWeight.w800, fontSize: 16),
              ),
            ),
            ...folders.map(
              (f) => ListTile(
                leading: const Icon(Icons.folder_rounded,
                    color: Color(0xFFF59E0B)),
                title: AppText(f.name),
                subtitle: AppText('${f.documentIds.length} ملف'),
                onTap: () => Navigator.pop(ctx, f.id),
              ),
            ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
    if (targetFolderId == null) return;
    if (!mounted) return;
    await ref
        .read(documentFoldersProvider.notifier)
        .moveDocumentToFolder(documentId, targetFolderId);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: AppText('تم نقل الملف إلى الفولدر')),
      );
    }
  }

  Future<void> _removeDocumentFromFolder(String documentId) async {
    await ref
        .read(documentFoldersProvider.notifier)
        .removeDocumentFromFolder(documentId);
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: AppText('تم نقل الملف إلى الرئيسية')),
      );
    }
  }

  Future<void> _renameDocument(RemoteDocument document) async {
    final controller = TextEditingController(text: document.fileName);
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const AppText('إعادة تسمية الملف'),
        content: TextField(
          controller: controller,
          decoration:  InputDecoration(labelText: AppStrings.current('اسم الملف')),
          autofocus: true,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const AppText('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, controller.text.trim()),
            child: const AppText('حفظ'),
          ),
        ],
      ),
    );

    if (result == null || result.isEmpty) return;
    if (!mounted) return;

    try {
      final repository = ref.read(documentRepositoryProvider);
      final controller = ref.read(remoteDocumentsControllerProvider.notifier);
      await repository.renameDocument(document.id, result);
      if (!mounted) return;
      await controller.refresh();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: AppText('تم تحديث اسم الملف')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: AppText(error.toString())));
      }
    }
  }

  Future<void> _deleteDocument(RemoteDocument document) async {
    final shouldDelete =
        await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const AppText('حذف الملف'),
            content: AppText('هل تريد حذف "${document.fileName}" نهائيًا؟'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const AppText('إلغاء'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const AppText('حذف'),
              ),
            ],
          ),
        ) ??
        false;

    if (!shouldDelete) return;
    if (!mounted) return;

    try {
      final repository = ref.read(documentRepositoryProvider);
      final controller = ref.read(remoteDocumentsControllerProvider.notifier);
      await repository.deleteDocument(document.id);
      if (!mounted) return;
      await controller.refresh();
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: AppText('تم حذف الملف')));
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: AppText(error.toString())));
      }
    }
  }

  Future<void> _downloadAndOpen(RemoteDocument document) async {
    try {
      if (mounted) {
        setState(() {
          _isDownloading = true;
          _downloadProgress = 0;
          _downloadingFileName = document.fileName;
        });
      }
      final localPath = await ref
          .read(documentRepositoryProvider)
          .downloadDocument(
            document,
            onProgress: (received, total) {
              if (!mounted) return;
              setState(() {
                _downloadProgress = total <= 0
                    ? 0
                    : (received / total).clamp(0, 1).toDouble();
              });
            },
          );
      await OpenFilex.open(localPath);
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: AppText(error.toString())));
      }
    } finally {
      if (mounted) {
        setState(() {
          _isDownloading = false;
          _downloadProgress = 0;
          _downloadingFileName = null;
        });
      }
    }
  }

  Future<_PrinterSelectionResult> _pickPrinterName(
    RemotePrintCatalog catalog,
  ) async {
    final prefs = ref.read(userPreferencesControllerProvider).valueOrNull;
    String? selected = prefs?.preferredPrinterName ?? catalog.defaultPrinter;
    final resolved = await showModalBottomSheet<_PrinterSelectionResult>(
      isScrollControlled: true,
      context: context,
      showDragHandle: true,
      builder: (context) => StatefulBuilder(
        builder: (context, setModalState) => SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const AppText(
                    'اختيار الطابعة',
                    style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                  ),
                  const SizedBox(height: 10),
                  RadioListTile<String?>(
                    value: null,
                    groupValue: selected,
                    title: const AppText('الطابعة الافتراضية'),
                    onChanged: (value) => setModalState(() => selected = value),
                  ),
                  ...catalog.printers.map(
                    (printer) => RadioListTile<String?>(
                      value: printer,
                      groupValue: selected,
                      title: AppText(printer),
                      onChanged: (value) =>
                          setModalState(() => selected = value),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: OutlinedButton(
                          onPressed: () => Navigator.of(context).pop(
                            const _PrinterSelectionResult(
                              confirmed: false,
                              printerName: null,
                            ),
                          ),
                          child: const AppText('إلغاء'),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: FilledButton(
                          onPressed: () => Navigator.of(context).pop(
                            _PrinterSelectionResult(
                              confirmed: true,
                              printerName: selected,
                            ),
                          ),
                          child: const AppText('تأكيد'),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    final result =
        resolved ??
        const _PrinterSelectionResult(confirmed: false, printerName: null);
    if (result.confirmed) {
      await ref
          .read(userPreferencesControllerProvider.notifier)
          .setPreferredPrinterName(result.printerName);
    }
    return result;
  }

  Future<void> _printDocument(RemoteDocument document) async {
    final itemId = document.id;
    if (_printingItemIds.contains(itemId)) {
      return;
    }

    setState(() {
      _isPrinting = true;
      _printingFileName = document.fileName;
      _printingItemIds.add(itemId);
    });

    final clientRequestId = _itemIdToClientRequestId.putIfAbsent(
      itemId,
      () => const Uuid().v4(),
    );

    try {
      final printService = ref.read(remotePrintServiceProvider);
      final catalog = await printService.fetchCatalog();
      if (!catalog.hasDesktop) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText('لا يوجد تطبيق كمبيوتر متصل بنفس الحساب للطباعة.'),
          ),
        );
        return;
      }

      final selection = await _pickPrinterName(catalog);
      if (!mounted) return;
      if (!selection.confirmed) return;

      final localPath = await ref
          .read(documentRepositoryProvider)
          .downloadDocument(document);
      final result = await printService.requestPrintFromLocalFile(
        filePath: localPath,
        fileName: document.fileName,
        mimeType: document.mimeType,
        preferredPrinterName: selection.printerName,
        source: 'mobile_my_files',
        clientRequestId: clientRequestId,
      );

      if (result.success) {
        _itemIdToClientRequestId.remove(itemId);
      }

      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText(result.message)));
    } finally {
      if (mounted) {
        setState(() {
          _isPrinting = false;
          _printingFileName = null;
          _printingItemIds.remove(itemId);
        });
      }
    }
  }

  Future<void> _printPendingUpload(PendingUpload upload) async {
    final itemId = upload.id;
    if (_printingItemIds.contains(itemId)) {
      return;
    }

    setState(() {
      _isPrinting = true;
      _printingFileName = upload.fileName;
      _printingItemIds.add(itemId);
    });

    final clientRequestId = _itemIdToClientRequestId.putIfAbsent(
      itemId,
      () => const Uuid().v4(),
    );

    try {
      final printService = ref.read(remotePrintServiceProvider);
      final catalog = await printService.fetchCatalog();
      if (!catalog.hasDesktop) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText('لا يوجد تطبيق كمبيوتر متصل بنفس الحساب للطباعة.'),
          ),
        );
        return;
      }

      final selection = await _pickPrinterName(catalog);
      if (!mounted) return;
      if (!selection.confirmed) return;
      final result = await printService.requestPrintFromLocalFile(
        filePath: upload.filePath,
        fileName: upload.fileName,
        mimeType: 'application/pdf',
        preferredPrinterName: selection.printerName,
        source: 'mobile_my_files_pending',
        clientRequestId: clientRequestId,
      );

      if (result.success) {
        _itemIdToClientRequestId.remove(itemId);
      }

      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText(result.message)));
    } finally {
      if (mounted) {
        setState(() {
          _isPrinting = false;
          _printingFileName = null;
          _printingItemIds.remove(itemId);
        });
      }
    }
  }

  Future<void> _printLocalFileFromDevice() async {
    final pick = await FilePicker.platform.pickFiles(
      allowMultiple: false,
      withData: false,
    );
    final localPath = pick?.files.single.path;
    if (localPath == null || localPath.isEmpty) {
      return;
    }

    final itemId = localPath;
    if (_printingItemIds.contains(itemId)) {
      return;
    }

    final fileName = p.basename(localPath);
    setState(() {
      _isPrinting = true;
      _printingFileName = fileName;
      _printingItemIds.add(itemId);
    });

    final clientRequestId = _itemIdToClientRequestId.putIfAbsent(
      itemId,
      () => const Uuid().v4(),
    );

    try {
      final printService = ref.read(remotePrintServiceProvider);
      final catalog = await printService.fetchCatalog();
      if (!catalog.hasDesktop) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText('لا يوجد تطبيق كمبيوتر متصل بنفس الحساب للطباعة.'),
          ),
        );
        return;
      }

      final selection = await _pickPrinterName(catalog);
      if (!mounted) return;
      if (!selection.confirmed) return;
      final result = await printService.requestPrintFromLocalFile(
        filePath: localPath,
        fileName: fileName,
        preferredPrinterName: selection.printerName,
        source: 'mobile_device_file',
        clientRequestId: clientRequestId,
      );

      if (result.success) {
        _itemIdToClientRequestId.remove(itemId);
      }

      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText(result.message)));
    } finally {
      if (mounted) {
        setState(() {
          _isPrinting = false;
          _printingFileName = null;
          _printingItemIds.remove(itemId);
        });
      }
    }
  }

  Future<void> _sendLocalFileToDesktop() async {
    final pick = await FilePicker.platform.pickFiles(
      allowMultiple: false,
      withData: false,
    );
    final localPath = pick?.files.single.path;
    if (localPath == null || localPath.isEmpty) {
      return;
    }

    final fileName = p.basename(localPath);
    setState(() {
      _isSendingToDesktop = true;
      _sendingFileName = fileName;
      _desktopSendProgress = 0.05;
      _desktopSendStageMessage = 'جاري التجهيز...';
    });
    try {
      final desktopFileService = ref.read(remoteDesktopFileServiceProvider);
      final authUser = ref.read(authControllerProvider).valueOrNull;
      final maxInlineBytes = authUser?.role == 'admin'
          ? kAdminInlineFileSaveBytes
          : kMaxInlineFileSaveBytes;
      final status = await desktopFileService.fetchStatus();
      if (!status.hasDesktop) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText('لا يوجد تطبيق كمبيوتر متصل بنفس الحساب حاليًا.'),
          ),
        );
        return;
      }

      setState(() {
        _desktopSendStageMessage = 'جاري إرسال الملف إلى الكمبيوتر...';
      });
      final result = await desktopFileService.requestSaveFromLocalFile(
        filePath: localPath,
        fileName: fileName,
        source: 'mobile_device_file_transfer',
        maxInlineFileBytes: maxInlineBytes,
        onProgress: (progress) {
          if (!mounted) {
            return;
          }
          setState(() {
            _desktopSendProgress = progress.progress;
            _desktopSendStageMessage = _resolveDesktopStageMessage(progress);
          });
        },
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText(result.message)));
    } finally {
      if (mounted) {
        setState(() {
          _isSendingToDesktop = false;
          _sendingFileName = null;
          _desktopSendProgress = 0;
          _desktopSendStageMessage = null;
        });
      }
    }
  }

  Future<void> _sendDocumentToDesktop(RemoteDocument document) async {
    setState(() {
      _isSendingToDesktop = true;
      _sendingFileName = document.fileName;
      _desktopSendProgress = 0.10;
      _desktopSendStageMessage = 'جاري التحقق...';
    });
    try {
      final desktopFileService = ref.read(remoteDesktopFileServiceProvider);
      final status = await desktopFileService.fetchStatus();
      if (!status.hasDesktop) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText('لا يوجد تطبيق كمبيوتر متصل بنفس الحساب حاليًا.'),
          ),
        );
        return;
      }

      setState(() {
        _desktopSendStageMessage = 'جاري إرسال الملف إلى الكمبيوتر...';
      });
      final localPath = await ref
          .read(documentRepositoryProvider)
          .downloadDocument(document);
      final result = await desktopFileService.requestSaveFromLocalFile(
        filePath: localPath,
        fileName: document.fileName,
        mimeType: document.mimeType,
        source: 'mobile_cloud_file_transfer',
        onProgress: (progress) {
          if (!mounted) {
            return;
          }
          setState(() {
            _desktopSendProgress = progress.progress;
            _desktopSendStageMessage = _resolveDesktopStageMessage(progress);
          });
        },
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText(result.message)));
    } finally {
      if (mounted) {
        setState(() {
          _isSendingToDesktop = false;
          _sendingFileName = null;
          _desktopSendProgress = 0;
          _desktopSendStageMessage = null;
        });
      }
    }
  }

  Future<void> _sendPendingToDesktop(PendingUpload upload) async {
    setState(() {
      _isSendingToDesktop = true;
      _sendingFileName = upload.fileName;
      _desktopSendProgress = 0.05;
      _desktopSendStageMessage = 'جاري التحقق...';
    });
    try {
      final desktopFileService = ref.read(remoteDesktopFileServiceProvider);
      final authUser = ref.read(authControllerProvider).valueOrNull;
      final maxInlineBytes = authUser?.role == 'admin'
          ? kAdminInlineFileSaveBytes
          : kMaxInlineFileSaveBytes;
      final status = await desktopFileService.fetchStatus();
      if (!status.hasDesktop) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: AppText('لا يوجد تطبيق كمبيوتر متصل بنفس الحساب حاليًا.'),
          ),
        );
        return;
      }

      setState(() {
        _desktopSendStageMessage = 'جاري تجهيز الملف...';
      });
      final result = await desktopFileService.requestSaveFromLocalFile(
        filePath: upload.filePath,
        fileName: upload.fileName,
        mimeType: 'application/pdf',
        source: 'mobile_my_files_pending_transfer',
        maxInlineFileBytes: maxInlineBytes,
        onProgress: (progress) {
          if (!mounted) {
            return;
          }
          setState(() {
            _desktopSendProgress = progress.progress;
            _desktopSendStageMessage = _resolveDesktopStageMessage(progress);
          });
        },
      );
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: AppText(result.message)));
    } finally {
      if (mounted) {
        setState(() {
          _isSendingToDesktop = false;
          _sendingFileName = null;
          _desktopSendProgress = 0;
          _desktopSendStageMessage = null;
        });
      }
    }
  }

  String _resolveDesktopStageMessage(RemoteDesktopTransferProgress progress) {
    switch (progress.stage) {
      case 'validating':
        return 'جاري تجهيز الملف...';
      case 'reading':
        return 'جاري قراءة الملف...';
      case 'encoding':
        return 'جاري تجهيز الملف للإرسال...';
      case 'uploading':
        return progress.message.trim().isNotEmpty
            ? progress.message
            : 'جاري رفع الملف للسيرفر...';
      case 'sending':
        return 'جاري إرسال الطلب إلى الكمبيوتر...';
      case 'waiting_desktop':
        return 'تم الإرسال، جاري انتظار الكمبيوتر...';
      case 'completed':
        return 'تم حفظ الملف على الكمبيوتر.';
      case 'failed':
        return 'تعذر إكمال الإرسال.';
      default:
        return progress.message.trim().isEmpty
            ? 'جاري الإرسال...'
            : progress.message;
    }
  }

  Future<ChatConversation?> _pickConversationForSend() async {
    final overview = ref.read(chatOverviewControllerProvider).valueOrNull;
    if (overview == null || overview.conversations.isEmpty) {
      return null;
    }
    final authUserId = ref.read(authControllerProvider).valueOrNull?.id ?? '';
    final conversations = [...overview.conversations]
      ..sort((a, b) {
        if (a.isPinned != b.isPinned) {
          return a.isPinned ? -1 : 1;
        }
        final aDate = a.lastMessage?.createdAt ?? a.updatedAt;
        final bDate = b.lastMessage?.createdAt ?? b.updatedAt;
        return bDate.compareTo(aDate);
      });

    return showModalBottomSheet<ChatConversation>(
      isScrollControlled: true,
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: SizedBox(
          height: 520,
          child: Column(
            children: [
              const Padding(
                padding: EdgeInsets.fromLTRB(16, 8, 16, 8),
                child: AppText(
                  'اختر المحادثة',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                ),
              ),
              const Divider(height: 1),
              Expanded(
                child: ListView.builder(
                  itemCount: conversations.length,
                  itemBuilder: (context, index) {
                    final conversation = conversations[index];
                    return ListTile(
                      leading: Icon(
                        conversation.type == 'direct'
                            ? Icons.person_outline
                            : Icons.groups_outlined,
                      ),
                      title: AppText(conversation.displayTitle(authUserId)),
                      subtitle: AppText(
                        conversation.type == 'direct'
                            ? 'محادثة مباشرة'
                            : 'مجموعة/غرفة',
                      ),
                      onTap: () => Navigator.of(context).pop(conversation),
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

  Future<void> _sendDocumentToChat(RemoteDocument document) async {
    final target = await _pickConversationForSend();
    if (target == null) {
      return;
    }
    setState(() {
      _isSendingToChat = true;
      _sendingChatFileName = document.fileName;
    });
    try {
      final localPath = await ref
          .read(documentRepositoryProvider)
          .downloadDocument(document);
      await ref
          .read(conversationMessagesControllerProvider(target.id).notifier)
          .sendFile(localPath, customFileName: document.fileName);
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: AppText(
            'تم إرسال ${document.fileName} إلى ${target.displayTitle(ref.read(authControllerProvider).valueOrNull?.id ?? '')}',
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: AppText(error.toString())));
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSendingToChat = false;
          _sendingChatFileName = null;
        });
      }
    }
  }

  Future<void> _sendPendingToChat(PendingUpload upload) async {
    final target = await _pickConversationForSend();
    if (target == null) {
      return;
    }
    setState(() {
      _isSendingToChat = true;
      _sendingChatFileName = upload.fileName;
    });
    try {
      await ref
          .read(conversationMessagesControllerProvider(target.id).notifier)
          .sendFile(upload.filePath, customFileName: upload.fileName);
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: AppText(
            'تم إرسال ${upload.fileName} إلى ${target.displayTitle(ref.read(authControllerProvider).valueOrNull?.id ?? '')}',
          ),
        ),
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: AppText(error.toString())));
      }
    } finally {
      if (mounted) {
        setState(() {
          _isSendingToChat = false;
          _sendingChatFileName = null;
        });
      }
    }
  }

  Future<void> _uploadPendingUpload(PendingUpload upload) async {
    try {
      await ref.read(documentRepositoryProvider).uploadPendingDocument(upload);
      await ref
          .read(pendingUploadsControllerProvider.notifier)
          .removeById(upload.id);
      await ref.read(remoteDocumentsControllerProvider.notifier).refresh();
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: AppText('تم الرفع بنجاح')));
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: AppText(error.toString())));
      }
    }
  }

  Future<void> _deletePendingUpload(PendingUpload upload) async {
    final shouldDelete =
        await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: const AppText('حذف الملف المحلي'),
            content: AppText('هل تريد حذف "${upload.fileName}" من الموبايل؟'),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const AppText('إلغاء'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const AppText('حذف'),
              ),
            ],
          ),
        ) ??
        false;

    if (!shouldDelete) return;
    await ref
        .read(pendingUploadsControllerProvider.notifier)
        .removeById(upload.id);
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: AppText('تم حذف الملف المحلي')));
  }

  Future<void> _shareDocument(RemoteDocument document) async {
    try {
      final shareOrigin = resolveSharePositionOrigin(context);
      final localPath = await ref
          .read(documentRepositoryProvider)
          .downloadDocument(document);
      final xFile = XFile(localPath, mimeType: 'application/pdf');
      await Share.shareXFiles(
        [xFile],
        text: document.fileName,
        sharePositionOrigin: shareOrigin,
      );
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: AppText(error.toString())));
      }
    }
  }

  Future<void> _sharePendingUpload(PendingUpload upload) async {
    try {
      final shareOrigin = resolveSharePositionOrigin(context);
      final file = File(upload.filePath);
      if (await file.exists()) {
        final xFile = XFile(upload.filePath, mimeType: 'application/pdf');
        await Share.shareXFiles(
          [xFile],
          text: upload.fileName,
          sharePositionOrigin: shareOrigin,
        );
      } else {
        throw Exception('الملف غير موجود.');
      }
    } catch (error) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(SnackBar(content: AppText(error.toString())));
      }
    }
  }

  Future<void> _handleDocumentMenuAction(
    _DocumentMenuAction action,
    RemoteDocument document,
  ) async {
    switch (action) {
      case _DocumentMenuAction.open:
        await _downloadAndOpen(document);
        return;
      case _DocumentMenuAction.print:
        await _printDocument(document);
        return;
      case _DocumentMenuAction.sendToDesktop:
        await _sendDocumentToDesktop(document);
        return;
      case _DocumentMenuAction.sendToChat:
        await _sendDocumentToChat(document);
        return;
      case _DocumentMenuAction.share:
        await _shareDocument(document);
        return;
      case _DocumentMenuAction.rename:
        await _renameDocument(document);
        return;
      case _DocumentMenuAction.moveToFolder:
        await _showMoveFolderPicker(document.id);
        return;
      case _DocumentMenuAction.removeFromFolder:
        await _removeDocumentFromFolder(document.id);
        return;
      case _DocumentMenuAction.delete:
        await _deleteDocument(document);
        return;
    }
  }

  Future<void> _handlePendingMenuAction(
    _PendingMenuAction action,
    PendingUpload upload,
  ) async {
    switch (action) {
      case _PendingMenuAction.upload:
        await _uploadPendingUpload(upload);
        return;
      case _PendingMenuAction.print:
        await _printPendingUpload(upload);
        return;
      case _PendingMenuAction.sendToDesktop:
        await _sendPendingToDesktop(upload);
        return;
      case _PendingMenuAction.sendToChat:
        await _sendPendingToChat(upload);
        return;
      case _PendingMenuAction.share:
        await _sharePendingUpload(upload);
        return;
      case _PendingMenuAction.open:
        try {
          final file = File(upload.filePath);
          if (!await file.exists()) {
            if (!mounted) return;
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                behavior: SnackBarBehavior.floating,
                content: AppText('الملف غير موجود على مساحة التخزين المحلية.'),
              ),
            );
            return;
          }
          final result = await OpenFilex.open(upload.filePath);
          if (result.type != ResultType.done && mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                behavior: SnackBarBehavior.floating,
                content: AppText('تعذر فتح الملف، تأكد من تثبيت تطبيق يدعم هذا الملف على هاتفك.'),
              ),
            );
          }
        } catch (e) {
          if (!mounted) return;
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              behavior: SnackBarBehavior.floating,
              content: AppText('حدث خطأ أثناء فتح الملف: $e'),
            ),
          );
        }
        return;
      case _PendingMenuAction.moveToFolder:
        await _showMoveFolderPicker(upload.id);
        return;
      case _PendingMenuAction.removeFromFolder:
        await _removeDocumentFromFolder(upload.id);
        return;
      case _PendingMenuAction.delete:
        await _deletePendingUpload(upload);
        return;
    }
  }

  Widget _buildMetaChip(
    BuildContext context, {
    required IconData icon,
    required String label,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: colorScheme.surfaceContainerHighest.withValues(alpha: 0.55),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 14, color: colorScheme.primary),
          const SizedBox(width: 6),
          AppText(
            label,
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(fontWeight: FontWeight.w700),
          ),
        ],
      ),
    );
  }

  Widget _buildDragFeedbackPill(BuildContext context, String fileName) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    return Material(
      elevation: 8,
      borderRadius: BorderRadius.circular(14),
      color: isDark ? const Color(0xFF2C2C2E) : Colors.white,
      child: Container(
        width: 240,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(14),
          border: Border.all(
            color: theme.colorScheme.primary.withValues(alpha: 0.5),
            width: 1.5,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.picture_as_pdf_rounded,
              color: Color(0xFFDC2626),
              size: 24,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: AppText(
                fileName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildPendingCard(
    BuildContext context,
    PendingUpload pendingUpload, {
    bool isInFolder = false,
  }) {
    final colorScheme = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;

    final bodyContent = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () {
          Navigator.of(context).push(
            MaterialPageRoute(
              builder: (_) => UploadSummaryScreen(pendingUpload: pendingUpload),
            ),
          );
        },
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 14, 8, 14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: colorScheme.primary.withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  Icons.phone_iphone_rounded,
                  color: colorScheme.primary,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppText(
                      pendingUpload.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Theme.of(context).textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        Icon(
                          Icons.pages_outlined,
                          size: 14,
                          color: colorScheme.primary,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: AppText(
                            'محلي - ${pendingUpload.pageCount} صفحة • ${formatFileSize(pendingUpload.fileSize)}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(
                                  color: colorScheme.primary,
                                  fontWeight: FontWeight.w600,
                                ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: isDark
            ? colorScheme.primary.withValues(alpha: 0.1)
            : colorScheme.primaryContainer.withValues(alpha: 0.3),
        border: Border(
          bottom: BorderSide(
            color: isDark
                ? Colors.white.withValues(alpha: 0.05)
                : const Color(0xFFF1F5F9),
          ),
          left: BorderSide(color: colorScheme.primary, width: 4),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: LongPressDraggable<String>(
              delay: const Duration(milliseconds: 450),
              hapticFeedbackOnStart: true,
              data: pendingUpload.id,
              feedback: _buildDragFeedbackPill(context, pendingUpload.fileName),
              childWhenDragging: Opacity(opacity: 0.35, child: bodyContent),
              child: bodyContent,
            ),
          ),
          PopupMenuButton<_PendingMenuAction>(
            icon: Icon(
              Icons.more_horiz,
              color: Theme.of(context).colorScheme.onSurfaceVariant,
            ),
            tooltip: AppStrings.current('الخيارات'),
            onSelected: (action) {
              unawaited(_handlePendingMenuAction(action, pendingUpload));
            },
            itemBuilder: (context) => [
              const PopupMenuItem(
                value: _PendingMenuAction.open,
                child: AppText('فتح محليًا'),
              ),
              const PopupMenuItem(
                value: _PendingMenuAction.upload,
                child: AppText('رفع للسيرفر'),
              ),
              const PopupMenuItem(
                value: _PendingMenuAction.print,
                child: AppText('طباعة'),
              ),
              const PopupMenuItem(
                value: _PendingMenuAction.sendToDesktop,
                child: AppText('إرسال للكمبيوتر'),
              ),
              const PopupMenuItem(
                value: _PendingMenuAction.sendToChat,
                child: AppText('إرسال للشات'),
              ),
              const PopupMenuItem(
                value: _PendingMenuAction.share,
                child: AppText('مشاركة / حفظ في الهاتف'),
              ),
              if (isInFolder)
                const PopupMenuItem(
                  value: _PendingMenuAction.removeFromFolder,
                  child: AppText('إزالة من الفولدر'),
                )
              else
                const PopupMenuItem(
                  value: _PendingMenuAction.moveToFolder,
                  child: AppText('نقل إلى فولدر'),
                ),
              const PopupMenuItem(
                value: _PendingMenuAction.delete,
                child: AppText('حذف', style: TextStyle(color: Colors.red)),
              ),
            ],
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  /// Build a menu for a document — shows "نقل لفولدر" or "إزالة من الفولدر"
  /// depending on whether the document is already in a folder.
  List<PopupMenuEntry<_DocumentMenuAction>> _buildDocumentMenuItems(
      bool isInFolder) {
    return [
      const PopupMenuItem(
        value: _DocumentMenuAction.open,
        child: ListTile(
          dense: true,
          leading: Icon(Icons.open_in_new_rounded, size: 20),
          title: AppText('فتح الملف'),
          contentPadding: EdgeInsets.zero,
        ),
      ),
      const PopupMenuItem(
        value: _DocumentMenuAction.print,
        child: ListTile(
          dense: true,
          leading: Icon(Icons.print_outlined, size: 20),
          title: AppText('طباعة'),
          contentPadding: EdgeInsets.zero,
        ),
      ),
      const PopupMenuItem(
        value: _DocumentMenuAction.sendToDesktop,
        child: ListTile(
          dense: true,
          leading: Icon(Icons.computer_rounded, size: 20),
          title: AppText('إرسال للكمبيوتر'),
          contentPadding: EdgeInsets.zero,
        ),
      ),
      const PopupMenuItem(
        value: _DocumentMenuAction.sendToChat,
        child: ListTile(
          dense: true,
          leading: Icon(Icons.chat_bubble_outline, size: 20),
          title: AppText('إرسال للشات'),
          contentPadding: EdgeInsets.zero,
        ),
      ),
      const PopupMenuItem(
        value: _DocumentMenuAction.share,
        child: ListTile(
          dense: true,
          leading: Icon(Icons.share_outlined, size: 20),
          title: AppText('مشاركة / حفظ في الهاتف'),
          contentPadding: EdgeInsets.zero,
        ),
      ),
      const PopupMenuItem(
        value: _DocumentMenuAction.rename,
        child: ListTile(
          dense: true,
          leading: Icon(Icons.drive_file_rename_outline, size: 20),
          title: AppText('إعادة تسمية'),
          contentPadding: EdgeInsets.zero,
        ),
      ),
      if (isInFolder)
        const PopupMenuItem(
          value: _DocumentMenuAction.removeFromFolder,
          child: ListTile(
            dense: true,
            leading: Icon(Icons.folder_off_outlined, size: 20),
            title: AppText('إزالة من الفولدر'),
            contentPadding: EdgeInsets.zero,
          ),
        )
      else
        const PopupMenuItem(
          value: _DocumentMenuAction.moveToFolder,
          child: ListTile(
            dense: true,
            leading: Icon(Icons.drive_file_move_outline, size: 20),
            title: AppText('نقل إلى فولدر'),
            contentPadding: EdgeInsets.zero,
          ),
        ),
      const PopupMenuDivider(),
      const PopupMenuItem(
        value: _DocumentMenuAction.delete,
        child: ListTile(
          dense: true,
          leading: Icon(Icons.delete_outline, size: 20, color: Colors.red),
          title: AppText('حذف', style: TextStyle(color: Colors.red)),
          contentPadding: EdgeInsets.zero,
        ),
      ),
    ];
  }

  /// List-mode document card
  Widget _buildDocumentCard(BuildContext context, RemoteDocument document,
      {bool isInFolder = false}) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    final mainContent = Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: () => _downloadAndOpen(document),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 8, 12),
          child: Row(
            children: [
              Container(
                width: 48,
                height: 48,
                decoration: BoxDecoration(
                  color: isDark
                      ? const Color(0xFF2C2C2E)
                      : const Color(0xFFF2F2F7),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.picture_as_pdf_rounded,
                  color: Color(0xFFDC2626),
                  size: 28,
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    AppText(
                      document.fileName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                        color: isDark ? Colors.white : Colors.black,
                      ),
                    ),
                    const SizedBox(height: 4),
                    AppText(
                      '${formatDate(document.createdAt)} • ${formatFileSize(document.fileSize)} • ${document.pageCount} صفحة',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );

    return Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1C1C1E) : Colors.white,
        border: Border(
          bottom: BorderSide(
            color: colorScheme.outlineVariant.withValues(alpha: 0.5),
            width: 0.5,
          ),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: LongPressDraggable<String>(
              delay: const Duration(milliseconds: 450),
              hapticFeedbackOnStart: true,
              data: document.id,
              feedback: _buildDragFeedbackPill(context, document.fileName),
              childWhenDragging: Opacity(
                opacity: 0.3,
                child: mainContent,
              ),
              child: mainContent,
            ),
          ),
          PopupMenuButton<_DocumentMenuAction>(
            icon: Icon(
              Icons.more_horiz,
              color: theme.colorScheme.onSurfaceVariant,
            ),
            tooltip: AppStrings.current('الخيارات'),
            onSelected: (action) {
              unawaited(_handleDocumentMenuAction(action, document));
            },
            itemBuilder: (_) => _buildDocumentMenuItems(isInFolder),
          ),
          const SizedBox(width: 4),
        ],
      ),
    );
  }

  /// Grid-mode document card
  Widget _buildDocumentGridCard(BuildContext context, RemoteDocument document,
      {bool isInFolder = false}) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    final cardBody = Container(
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF1C1C1E) : Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isDark
              ? Colors.white.withValues(alpha: 0.07)
              : const Color(0xFFE2E8F0),
        ),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => _downloadAndOpen(document),
          child: Padding(
            padding: const EdgeInsets.only(bottom: 28),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const SizedBox(height: 12),
                Container(
                  width: 56,
                  height: 56,
                  decoration: BoxDecoration(
                    color: const Color(0xFFDC2626).withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: const Icon(
                    Icons.picture_as_pdf_rounded,
                    color: Color(0xFFDC2626),
                    size: 34,
                  ),
                ),
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: AppText(
                    document.fileName,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: isDark ? Colors.white : Colors.black,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                AppText(
                  formatFileSize(document.fileSize),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontSize: 11,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    return Stack(
      children: [
        Positioned.fill(
          child: LongPressDraggable<String>(
            delay: const Duration(milliseconds: 450),
            hapticFeedbackOnStart: true,
            data: document.id,
            feedback: _buildDragFeedbackPill(context, document.fileName),
            childWhenDragging: Opacity(
              opacity: 0.3,
              child: cardBody,
            ),
            child: cardBody,
          ),
        ),
        Positioned(
          bottom: 2,
          left: 0,
          right: 0,
          child: Center(
            child: PopupMenuButton<_DocumentMenuAction>(
              icon: Icon(
                Icons.more_horiz,
                size: 18,
                color: theme.colorScheme.onSurfaceVariant,
              ),
              tooltip: AppStrings.current('الخيارات'),
              onSelected: (action) {
                unawaited(_handleDocumentMenuAction(action, document));
              },
              itemBuilder: (_) => _buildDocumentMenuItems(isInFolder),
            ),
          ),
        ),
      ],
    );
  }

  /// Folder card shown in root view
  Widget _buildFolderCard(BuildContext context, DocumentFolder folder,
      List<RemoteDocument> allDocs) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final docCount = folder.documentIds.length;

    return DragTarget<String>(
      onWillAcceptWithDetails: (details) =>
          !folder.documentIds.contains(details.data),
      onAcceptWithDetails: (details) async {
        await ref
            .read(documentFoldersProvider.notifier)
            .moveDocumentToFolder(details.data, folder.id);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
                content:
                    AppText('تم نقل الملف إلى ${folder.name} بنجاح')),
          );
        }
      },
      builder: (context, candidateData, rejectedData) {
        final isHovered = candidateData.isNotEmpty;
        return InkWell(
          borderRadius: BorderRadius.circular(14),
          onTap: () => setState(() => _currentFolderId = folder.id),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 100),
            decoration: BoxDecoration(
              color: isHovered
                  ? theme.colorScheme.primaryContainer
                  : (isDark ? const Color(0xFF1C1C1E) : Colors.white),
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isHovered
                    ? theme.colorScheme.primary
                    : (isDark
                        ? Colors.white.withValues(alpha: 0.07)
                        : const Color(0xFFE2E8F0)),
                width: isHovered ? 2 : 1,
              ),
            ),
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const SizedBox(height: 12),
                Stack(
                  alignment: Alignment.center,
                  children: [
                    Icon(
                      isHovered
                          ? Icons.folder_open_rounded
                          : Icons.folder_rounded,
                      size: 56,
                      color: const Color(0xFFF59E0B),
                    ),
                    if (docCount > 0)
                      Positioned(
                        bottom: 4,
                        right: 4,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 5, vertical: 1),
                          decoration: BoxDecoration(
                            color: theme.colorScheme.primary,
                            borderRadius: BorderRadius.circular(99),
                          ),
                          child: AppText(
                            '$docCount',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w800,
                            ),
                          ),
                        ),
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: AppText(
                    folder.name,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      fontWeight: FontWeight.w700,
                      color: isDark ? Colors.white : Colors.black,
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                AppText(
                  '$docCount ملف',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: theme.colorScheme.onSurfaceVariant,
                    fontSize: 11,
                  ),
                ),
                const SizedBox(height: 4),
                PopupMenuButton<String>(
                  icon: Icon(
                    Icons.more_horiz,
                    size: 18,
                    color: theme.colorScheme.onSurfaceVariant,
                  ),
                  tooltip: AppStrings.current('خيارات الفولدر'),
                  onSelected: (action) {
                    if (action == 'rename') {
                      unawaited(_renameFolder(folder));
                    } else if (action == 'delete') {
                      unawaited(_deleteFolder(folder));
                    }
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                      value: 'rename',
                      child: ListTile(
                        dense: true,
                        leading:
                            Icon(Icons.drive_file_rename_outline, size: 20),
                        title: AppText('إعادة تسمية'),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                    const PopupMenuDivider(),
                    const PopupMenuItem(
                      value: 'delete',
                      child: ListTile(
                        dense: true,
                        leading: Icon(Icons.delete_outline,
                            size: 20, color: Colors.red),
                        title: AppText('حذف الفولدر',
                            style: TextStyle(color: Colors.red)),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }


  /// List-mode folder row shown in root list view
  Widget _buildFolderListTile(BuildContext context, DocumentFolder folder) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;
    final docCount = folder.documentIds.length;

    return DragTarget<String>(
      onWillAcceptWithDetails: (details) =>
          !folder.documentIds.contains(details.data),
      onAcceptWithDetails: (details) async {
        await ref
            .read(documentFoldersProvider.notifier)
            .moveDocumentToFolder(details.data, folder.id);
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
                content:
                    AppText('تم نقل الملف إلى ${folder.name} بنجاح')),
          );
        }
      },
      builder: (context, candidateData, rejectedData) {
        final isHovered = candidateData.isNotEmpty;
        return InkWell(
          onTap: () => setState(() => _currentFolderId = folder.id),
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 100),
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            decoration: BoxDecoration(
              color: isHovered
                  ? theme.colorScheme.primaryContainer
                  : (isDark ? const Color(0xFF1C1C1E) : Colors.white),
              border: Border(
                bottom: BorderSide(
                  color: isHovered
                      ? theme.colorScheme.primary
                      : theme.colorScheme.outlineVariant
                          .withValues(alpha: 0.5),
                  width: isHovered ? 2 : 0.5,
                ),
              ),
            ),
            child: Row(
              children: [
                Icon(
                  isHovered
                      ? Icons.folder_open_rounded
                      : Icons.folder_rounded,
                  size: 44,
                  color: const Color(0xFFF59E0B),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      AppText(
                        folder.name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          fontSize: 15,
                          color: isDark ? Colors.white : Colors.black,
                        ),
                      ),
                      AppText(
                        '$docCount ملف',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ],
                  ),
                ),
                PopupMenuButton<String>(
                  icon: Icon(Icons.more_horiz,
                      color: theme.colorScheme.onSurfaceVariant),
                  tooltip: AppStrings.current('خيارات الفولدر'),
                  onSelected: (action) {
                    if (action == 'rename') unawaited(_renameFolder(folder));
                    if (action == 'delete') unawaited(_deleteFolder(folder));
                  },
                  itemBuilder: (_) => [
                    const PopupMenuItem(
                      value: 'rename',
                      child: AppText('إعادة تسمية الفولدر'),
                    ),
                    const PopupMenuItem(
                      value: 'delete',
                      child: AppText('حذف الفولدر',
                          style: TextStyle(color: Colors.red)),
                    ),
                  ],
                ),
                const Icon(Icons.chevron_right_rounded, size: 20),
              ],
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final documentsState = ref.watch(remoteDocumentsControllerProvider);
    final pendingState   = ref.watch(pendingUploadsControllerProvider);
    final foldersState   = ref.watch(documentFoldersProvider);
    final colorScheme    = Theme.of(context).colorScheme;
    final isDark         = Theme.of(context).brightness == Brightness.dark;

    final allFolders  = foldersState.valueOrNull ?? <DocumentFolder>[];
    final remoteDocs  = documentsState.valueOrNull ?? <RemoteDocument>[];
    final pendingDocs = pendingState.valueOrNull ?? <PendingUpload>[];

    // IDs that are inside any folder
    final visibleFolders = allFolders.where((f) => f.parentId == _currentFolderId).toList();
    final allFolderDocIds = <String>{
      for (final f in allFolders) ...f.documentIds,
    };

    Future<void> refreshDocuments() async {
      await Future.wait([
        ref.read(remoteDocumentsControllerProvider.notifier).refresh(),
        ref.read(pendingUploadsControllerProvider.notifier).refresh(),
        ref.read(documentFoldersProvider.notifier).reload(),
      ]);
    }

    // ── Banners ──────────────────────────────────────────────────────────────
    final banners = <Widget>[
      if (_isDownloading)
        AppDownloadProgressBanner(
          fileName: _downloadingFileName,
          progress: _downloadProgress,
        ),
      if (_isPrinting)
        Container(
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(16, 10, 16, 2),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(children: [
                Icon(Icons.print_rounded, size: 18, color: colorScheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: AppText(
                    'جار إرسال ${_printingFileName ?? AppStrings.current('الملف')} للطباعة...',
                    maxLines: 1, overflow: TextOverflow.ellipsis,
                  ),
                ),
              ]),
              const SizedBox(height: 8),
              const LinearProgressIndicator(minHeight: 3),
            ],
          ),
        ),
      if (_isSendingToDesktop)
        Container(
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(16, 10, 16, 2),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            AppText('إرسال ${_sendingFileName ?? AppStrings.current('الملف')} إلى الكمبيوتر',
                maxLines: 1, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              value: _desktopSendProgress <= 0
                  ? null
                  : _desktopSendProgress.clamp(0, 1).toDouble(),
            ),
            const SizedBox(height: 8),
            Row(children: [
              Expanded(child: AppText(
                _desktopSendStageMessage ?? 'جاري الإرسال...',
                maxLines: 1, overflow: TextOverflow.ellipsis,
              )),
              const SizedBox(width: 12),
              AppText(
                '${(_desktopSendProgress * 100).clamp(0, 100).toStringAsFixed(0)}%',
                style: Theme.of(context).textTheme.labelLarge,
              ),
            ]),
          ]),
        ),
      if (_isSendingToChat)
        Container(
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(16, 10, 16, 2),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Icon(Icons.send_rounded, size: 18, color: colorScheme.primary),
              const SizedBox(width: 10),
              Expanded(child: AppText(
                'جار إرسال ${_sendingChatFileName ?? AppStrings.current('الملف')} إلى الشات...',
                maxLines: 1, overflow: TextOverflow.ellipsis,
              )),
            ]),
            const SizedBox(height: 8),
            const LinearProgressIndicator(minHeight: 3),
          ]),
        ),
    ];

    // ── Apple Top Control Bar (Search + Categories + Quick Actions) ─────────
    final searchField = Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
      child: Container(
        height: 44,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: isDark ? const Color(0xFF1C1C1E) : const Color(0xFFE5E5EA),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Row(
          children: [
            Icon(
              CupertinoIcons.search,
              size: 18,
              color: isDark ? Colors.white54 : const Color(0xFF8E8E93),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: TextField(
                controller: _searchController,
                onChanged: (_) => setState(() {}),
                style: TextStyle(
                  fontSize: 14,
                  color: isDark ? Colors.white : Colors.black87,
                ),
                decoration: InputDecoration(
                  hintText: AppStrings.current('البحث في الملفات والمجلدات...'),
                  hintStyle: TextStyle(
                    fontSize: 13,
                    color: isDark ? Colors.white38 : const Color(0xFF8E8E93),
                  ),
                  border: InputBorder.none,
                  isDense: true,
                  contentPadding: EdgeInsets.zero,
                ),
              ),
            ),
            if (_searchController.text.trim().isNotEmpty)
              GestureDetector(
                onTap: () {
                  _searchController.clear();
                  setState(() {});
                },
                child: Container(
                  padding: const EdgeInsets.all(2),
                  decoration: BoxDecoration(
                    color: isDark ? Colors.white24 : Colors.black26,
                    shape: BoxShape.circle,
                  ),
                  child: const Icon(Icons.close_rounded, size: 14, color: Colors.white),
                ),
              ),
          ],
        ),
      ),
    );

    // ── Category Filter Pills ──────────────────────────────────────────────
    final filterChips = [
      {'label': 'الكل', 'icon': CupertinoIcons.square_grid_2x2},
      {'label': 'المجلدات (${visibleFolders.length})', 'icon': CupertinoIcons.folder_fill},
      {'label': 'مستندات PDF', 'icon': CupertinoIcons.doc_text_fill},
      {'label': 'الصور', 'icon': CupertinoIcons.photo_fill},
      {'label': 'المحلية (${pendingDocs.length})', 'icon': CupertinoIcons.archivebox_fill},
    ];

    final categoryFilterBar = SizedBox(
      height: 38,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 16),
        itemCount: filterChips.length,
        separatorBuilder: (_, __) => const SizedBox(width: 8),
        itemBuilder: (context, idx) {
          final isSelected = _selectedFilterIndex == idx;
          final chip = filterChips[idx];
          return GestureDetector(
            onTap: () => setState(() => _selectedFilterIndex = idx),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 180),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: isSelected
                    ? const Color(0xFF007AFF)
                    : (isDark ? const Color(0xFF1C1C1E) : Colors.white),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(
                  color: isSelected
                      ? const Color(0xFF007AFF)
                      : (isDark
                          ? Colors.white.withValues(alpha: 0.08)
                          : Colors.black.withValues(alpha: 0.08)),
                  width: 0.5,
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    chip['icon'] as IconData,
                    size: 14,
                    color: isSelected
                        ? Colors.white
                        : (isDark ? Colors.white70 : const Color(0xFF6E6E73)),
                  ),
                  const SizedBox(width: 6),
                  AppText(
                    chip['label'] as String,
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: isSelected ? FontWeight.w700 : FontWeight.w500,
                      color: isSelected
                          ? Colors.white
                          : (isDark ? Colors.white : const Color(0xFF1C1C1E)),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    );

    // ── Compact Quick Action Bar ───────────────────────────────────────────
    final currentFolder = _currentFolderId == null
        ? null
        : allFolders.where((f) => f.id == _currentFolderId).firstOrNull;

    final actionToolbar = Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Row(
        children: [
          // Folder breadcrumb or root label
          if (currentFolder != null) ...[
            GestureDetector(
              onTap: _goBack,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.arrow_back_ios_new_rounded, size: 13, color: Color(0xFF007AFF)),
                  const SizedBox(width: 4),
                  const AppText(
                    'رجوع',
                    style: TextStyle(color: Color(0xFF007AFF), fontWeight: FontWeight.w700, fontSize: 13),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Icon(Icons.chevron_left_rounded, size: 16, color: isDark ? Colors.white38 : Colors.black38),
            const SizedBox(width: 4),
            Icon(CupertinoIcons.folder_fill, size: 16, color: const Color(0xFFF59E0B)),
            const SizedBox(width: 6),
            Expanded(
              child: AppText(
                currentFolder.name,
                style: const TextStyle(fontWeight: FontWeight.w800, fontSize: 14),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ] else
            Expanded(
              child: Row(
                children: [
                  AppText(
                    'كافة المستندات',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      fontSize: 14,
                      color: isDark ? Colors.white : const Color(0xFF0F172A),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: AppText(
                      '${remoteDocs.length + pendingDocs.length}',
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w700,
                        color: isDark ? Colors.white70 : Colors.black87,
                      ),
                    ),
                  ),
                ],
              ),
            ),

          // Action 1: Send to Desktop
          Tooltip(
            message: AppStrings.current('إرسال ملف إلى الكمبيوتر'),
            child: InkWell(
              onTap: _sendLocalFileToDesktop,
              borderRadius: BorderRadius.circular(8),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF1C1C1E) : Colors.white,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: isDark ? Colors.white.withValues(alpha: 0.08) : Colors.black.withValues(alpha: 0.08),
                    width: 0.5,
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(CupertinoIcons.device_laptop, size: 14, color: const Color(0xFF5856D6)),
                    const SizedBox(width: 5),
                    const AppText('للكمبيوتر', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600)),
                  ],
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),

          // Action 2: View toggle (Grid / List)
          Container(
            decoration: BoxDecoration(
              color: isDark ? const Color(0xFF1C1C1E) : const Color(0xFFE5E5EA),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _ViewToggleButton(
                  icon: CupertinoIcons.list_bullet,
                  selected: !_isGridView,
                  onTap: () => setState(() => _isGridView = false),
                ),
                _ViewToggleButton(
                  icon: CupertinoIcons.square_grid_2x2,
                  selected: _isGridView,
                  onTap: () => setState(() => _isGridView = true),
                ),
              ],
            ),
          ),
        ],
      ),
    );

    // ── Build Content ──────────────────────────────────────────────────────
    Widget buildContent() {
      final isLoading = documentsState.isLoading || pendingState.isLoading;
      if (isLoading &&
          documentsState.valueOrNull == null &&
          pendingState.valueOrNull == null) {
        return ListView(
          padding: const EdgeInsets.only(bottom: 80),
          children: [
            searchField,
            const SizedBox(height: 8),
            categoryFilterBar,
            actionToolbar,
            ...banners,
            ...List.generate(5, (_) => Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
              child: Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: isDark ? const Color(0xFF1C1C1E) : Colors.white,
                  borderRadius: BorderRadius.circular(16),
                ),
                child: const Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ShimmerSkeleton(width: 180, height: 14),
                    SizedBox(height: 10),
                    ShimmerSkeleton(width: 240, height: 12),
                  ],
                ),
              ),
            )),
          ],
        );
      }

      if (documentsState.hasError && !documentsState.hasValue) {
        return ListView(
          padding: const EdgeInsets.only(bottom: 80),
          children: [
            searchField,
            const SizedBox(height: 8),
            categoryFilterBar,
            actionToolbar,
            ...banners,
            Padding(
              padding: const EdgeInsets.all(40),
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      CupertinoIcons.folder_badge_minus,
                      size: 48,
                      color: isDark ? Colors.white38 : Colors.black38,
                    ),
                    const SizedBox(height: 12),
                    const AppText('تعذر تحميل الملفات', style: TextStyle(fontWeight: FontWeight.w700)),
                    const SizedBox(height: 12),
                    FilledButton.tonalIcon(
                      onPressed: refreshDocuments,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const AppText('إعادة المحاولة'),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      }

      final query = _searchController.text.trim().toLowerCase();
      final isInsideFolder = _currentFolderId != null && currentFolder != null;

      // Filter base
      List<RemoteDocument> filteredRemote;
      List<PendingUpload> filteredPending;
      List<DocumentFolder> filteredFolders;

      if (query.isNotEmpty) {
        filteredRemote = remoteDocs.where((d) => d.fileName.toLowerCase().contains(query)).toList();
        filteredPending = pendingDocs.where((d) => d.fileName.toLowerCase().contains(query)).toList();
        filteredFolders = allFolders.where((f) => f.name.toLowerCase().contains(query)).toList();
      } else if (isInsideFolder) {
        final folderDocIds = currentFolder.documentIds.toSet();
        filteredRemote = remoteDocs.where((d) => folderDocIds.contains(d.id)).toList();
        filteredPending = pendingDocs.where((d) => folderDocIds.contains(d.id)).toList();
        filteredFolders = allFolders.where((f) => f.parentId == _currentFolderId).toList();
      } else {
        filteredRemote = remoteDocs.where((d) => !allFolderDocIds.contains(d.id)).toList();
        filteredPending = pendingDocs.where((d) => !allFolderDocIds.contains(d.id)).toList();
        filteredFolders = allFolders.where((f) => f.parentId == null).toList();
      }

      // Apply category filter
      if (_selectedFilterIndex == 1) {
        // Folders only
        filteredRemote = [];
        filteredPending = [];
      } else if (_selectedFilterIndex == 2) {
        // PDF only
        filteredFolders = [];
        filteredRemote = filteredRemote.where((d) => d.fileName.toLowerCase().endsWith('.pdf') || d.mimeType.contains('pdf')).toList();
        filteredPending = filteredPending.where((d) => d.fileName.toLowerCase().endsWith('.pdf')).toList();
      } else if (_selectedFilterIndex == 3) {
        // Images only
        filteredFolders = [];
        final imageExts = ['.png', '.jpg', '.jpeg', '.webp', '.heic'];
        filteredRemote = filteredRemote.where((d) => imageExts.any((ext) => d.fileName.toLowerCase().endsWith(ext)) || d.mimeType.contains('image')).toList();
        filteredPending = filteredPending.where((d) => imageExts.any((ext) => d.fileName.toLowerCase().endsWith(ext))).toList();
      } else if (_selectedFilterIndex == 4) {
        // Local only
        filteredFolders = [];
        filteredRemote = [];
      }

      final merged = <dynamic>[...filteredPending, ...filteredRemote];
      merged.sort((a, b) {
        final aDate = a is PendingUpload ? a.createdAt : (a as RemoteDocument).createdAt;
        final bDate = b is PendingUpload ? b.createdAt : (b as RemoteDocument).createdAt;
        return bDate.compareTo(aDate);
      });

      final isEmpty = filteredFolders.isEmpty && merged.isEmpty;

      return RefreshIndicator(
        onRefresh: refreshDocuments,
        child: _isGridView
            ? CustomScrollView(
                slivers: [
                  SliverToBoxAdapter(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        searchField,
                        const SizedBox(height: 8),
                        categoryFilterBar,
                        actionToolbar,
                        ...banners,
                      ],
                    ),
                  ),
                  if (isEmpty)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.all(50),
                        child: Center(
                          child: Column(
                            children: [
                              Icon(
                                CupertinoIcons.tray,
                                size: 48,
                                color: isDark ? Colors.white30 : const Color(0xFFC7C7CC),
                              ),
                              const SizedBox(height: 12),
                              AppText(
                                'لا توجد مستندات تطابق الفلتر المحدد',
                                style: TextStyle(
                                  color: isDark ? Colors.white54 : const Color(0xFF8E8E93),
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    )
                  else
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 4, 16, 100),
                      sliver: SliverGrid(
                        delegate: SliverChildBuilderDelegate(
                          (ctx, i) {
                            if (i < filteredFolders.length) {
                              return _buildFolderCard(ctx, filteredFolders[i], remoteDocs);
                            }
                            final doc = merged[i - filteredFolders.length];
                            if (doc is PendingUpload) {
                              return _buildPendingCard(ctx, doc, isInFolder: isInsideFolder);
                            }
                            return _buildDocumentGridCard(ctx, doc as RemoteDocument, isInFolder: isInsideFolder);
                          },
                          childCount: filteredFolders.length + merged.length,
                        ),
                        gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                          crossAxisCount: 2,
                          crossAxisSpacing: 10,
                          mainAxisSpacing: 10,
                          childAspectRatio: 0.88,
                        ),
                      ),
                    ),
                ],
              )
            : ListView(
                padding: const EdgeInsets.only(bottom: 100),
                children: [
                  searchField,
                  const SizedBox(height: 8),
                  categoryFilterBar,
                  actionToolbar,
                  ...banners,

                  if (isEmpty)
                    Padding(
                      padding: const EdgeInsets.all(60),
                      child: Center(
                        child: Column(
                          children: [
                            Icon(
                              CupertinoIcons.tray,
                              size: 48,
                              color: isDark ? Colors.white30 : const Color(0xFFC7C7CC),
                            ),
                            const SizedBox(height: 12),
                            AppText(
                              'لا توجد مستندات في هذا العرض',
                              style: TextStyle(
                                color: isDark ? Colors.white54 : const Color(0xFF8E8E93),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else ...[
                    // ── Folders Section ──
                    if (filteredFolders.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 6),
                        child: AppText(
                          'المجلدات (${filteredFolders.length})',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: isDark ? Colors.white54 : const Color(0xFF6E6E73),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Container(
                          clipBehavior: Clip.antiAlias,
                          decoration: BoxDecoration(
                            color: isDark ? const Color(0xFF1C1C1E) : Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: isDark ? Colors.white.withValues(alpha: 0.08) : Colors.black.withValues(alpha: 0.06),
                              width: 0.5,
                            ),
                          ),
                          child: Column(
                            children: List.generate(filteredFolders.length, (idx) {
                              final f = filteredFolders[idx];
                              final isLast = idx == filteredFolders.length - 1;
                              return Column(
                                children: [
                                  _buildFolderListTile(context, f),
                                  if (!isLast)
                                    Padding(
                                      padding: const EdgeInsetsDirectional.only(start: 64.0),
                                      child: Divider(
                                        height: 0.5,
                                        thickness: 0.5,
                                        color: isDark ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA),
                                      ),
                                    ),
                                ],
                              );
                            }),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                    ],

                    // ── Files Section ──
                    if (merged.isNotEmpty) ...[
                      Padding(
                        padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
                        child: AppText(
                          'المستندات والملفات (${merged.length})',
                          style: TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w700,
                            color: isDark ? Colors.white54 : const Color(0xFF6E6E73),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Container(
                          clipBehavior: Clip.antiAlias,
                          decoration: BoxDecoration(
                            color: isDark ? const Color(0xFF1C1C1E) : Colors.white,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: isDark ? Colors.white.withValues(alpha: 0.08) : Colors.black.withValues(alpha: 0.06),
                              width: 0.5,
                            ),
                          ),
                          child: Column(
                            children: List.generate(merged.length, (idx) {
                              final doc = merged[idx];
                              final isLast = idx == merged.length - 1;
                              Widget card = doc is PendingUpload
                                  ? _buildPendingCard(context, doc, isInFolder: isInsideFolder)
                                  : _buildDocumentCard(context, doc as RemoteDocument, isInFolder: isInsideFolder);

                              return Column(
                                children: [
                                  card,
                                  if (!isLast)
                                    Padding(
                                      padding: const EdgeInsetsDirectional.only(start: 64.0),
                                      child: Divider(
                                        height: 0.5,
                                        thickness: 0.5,
                                        color: isDark ? const Color(0xFF2C2C2E) : const Color(0xFFE5E5EA),
                                      ),
                                    ),
                                ],
                              );
                            }),
                          ),
                        ),
                      ),
                    ],

                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                      child: Center(
                        child: TextButton.icon(
                          onPressed: () => ref.read(remoteDocumentsControllerProvider.notifier).loadMore(),
                          icon: const Icon(Icons.expand_more_rounded, size: 18),
                          label: const AppText('تحميل المزيد من الملفات القديمة'),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
      );
    }

    // ── AppBar title ──────────────────────────────────────────────────────────
    final appBarTitle = currentFolder != null
        ? AppText(currentFolder.name)
        : const AppText('الملفات');

    return Scaffold(
      appBar: AppBar(
        title: appBarTitle,
        leading: currentFolder != null
            ? IconButton(
                icon: const Icon(Icons.arrow_back_ios_new_rounded),
                tooltip: AppStrings.current('رجوع للمجلد الرئيسي'),
                onPressed: _goBack,
              )
            : (Navigator.canPop(context)
                ? IconButton(
                    icon: const Icon(Icons.arrow_back_ios_new_rounded),
                    tooltip: AppStrings.current('رجوع'),
                    onPressed: () => Navigator.of(context).pop(),
                  )
                : null),
        actions: [
          IconButton(
            tooltip: AppStrings.current('طباعة ملف من الجهاز'),
            onPressed: _printLocalFileFromDevice,
            icon: const Icon(Icons.print_outlined),
          ),
          IconButton(
            onPressed: refreshDocuments,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        heroTag: 'create_folder_fab',
        tooltip: AppStrings.current('فولدر جديد'),
        onPressed: _createFolder,
        child: const Icon(Icons.create_new_folder_rounded),
      ),
      body: Stack(
        children: [
          buildContent(),
          // Desktop-send overlay
          if (_isSendingToDesktop)
            Positioned.fill(
              child: IgnorePointer(
                child: ColoredBox(
                  color: Colors.black.withValues(alpha: 0.18),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 340),
                      child: Card(
                        child: Padding(
                          padding: const EdgeInsets.all(20),
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(children: [
                                Icon(Icons.computer_rounded,
                                    color: colorScheme.primary),
                                const SizedBox(width: 10),
                                Expanded(child: AppText(
                                  'إرسال ${_sendingFileName ?? AppStrings.current('الملف')} إلى الكمبيوتر',
                                  maxLines: 2, overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.titleMedium
                                      ?.copyWith(fontWeight: FontWeight.w700),
                                )),
                              ]),
                              const SizedBox(height: 16),
                              LinearProgressIndicator(
                                value: _desktopSendProgress <= 0
                                    ? null
                                    : _desktopSendProgress.clamp(0, 1).toDouble(),
                                minHeight: 8,
                                borderRadius: BorderRadius.circular(999),
                              ),
                              const SizedBox(height: 12),
                              Row(children: [
                                Expanded(child: AppText(
                                  _desktopSendStageMessage ?? 'جاري الإرسال...',
                                  maxLines: 2, overflow: TextOverflow.ellipsis,
                                  style: Theme.of(context).textTheme.bodyMedium,
                                )),
                                const SizedBox(width: 12),
                                AppText(
                                  '${(_desktopSendProgress * 100).clamp(0, 100).toStringAsFixed(0)}%',
                                  style: Theme.of(context).textTheme.titleMedium
                                      ?.copyWith(fontWeight: FontWeight.w800),
                                ),
                              ]),
                            ],
                          ),
                        ),
                      ),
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

// ─── Helper widget: view toggle button ───────────────────────────────────────

class _ViewToggleButton extends StatelessWidget {
  const _ViewToggleButton({
    required this.icon,
    required this.selected,
    required this.onTap,
  });

  final IconData icon;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        padding: const EdgeInsets.all(7),
        decoration: BoxDecoration(
          color: selected ? colorScheme.primary : Colors.transparent,
          borderRadius: BorderRadius.circular(8),
        ),
        child: Icon(
          icon,
          size: 18,
          color: selected ? Colors.white : colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
