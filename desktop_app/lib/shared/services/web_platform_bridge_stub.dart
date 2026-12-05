import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';

Future<String?> downloadBytes({
  required Uint8List bytes,
  required String fileName,
  String? mimeType,
  String? preferredDirectoryPath,
  String? targetFilePath,
}) async {
  if (targetFilePath != null && targetFilePath.trim().isNotEmpty) {
    final targetFile = File(targetFilePath.trim());
    await targetFile.parent.create(recursive: true);
    await targetFile.writeAsBytes(bytes, flush: true);
    return targetFile.path;
  }
  final targetFile = await _resolveDownloadFile(
    fileName,
    preferredDirectoryPath: preferredDirectoryPath,
  );
  await targetFile.parent.create(recursive: true);
  await targetFile.writeAsBytes(bytes, flush: true);
  return targetFile.path;
}

bool isElectron() => false;

bool usesSoftwareRendering() => false;

Future<String?> getElectronStorageRoot() async => null;

Future<void> initializeElectronStorage({
  String? preferredDirectoryPath,
}) async {}

Future<bool> appendElectronErrorLog({
  required String entry,
  String? preferredDirectoryPath,
}) async {
  return false;
}

Future<bool> electronFileExists(String filePath) async => false;

Future<bool> revealElectronLocalFile(String filePath) async => false;

Future<bool> openElectronLocalFile(String filePath) async => false;

Future<void> archiveElectronChatAttachment({
  required String messageId,
  required String sha256Hex,
  required String fileName,
  Uint8List? bytes,
  String? sourcePath,
  String? preferredDirectoryPath,
}) async {}

Future<String?> getElectronCachedAttachmentPath({
  required String messageId,
  required String fileName,
  String? preferredDirectoryPath,
  int? expectedSize,
}) async => null;

Future<String?> cacheElectronChatAttachment({
  required String messageId,
  required String fileName,
  required Uint8List bytes,
  String? preferredDirectoryPath,
  int? expectedSize,
}) async => null;

Future<Uint8List?> readElectronCachedChatAttachment({
  required String messageId,
  required String fileName,
  String? preferredDirectoryPath,
  int? expectedSize,
}) async => null;

Future<Uint8List?> readElectronArchivedChatAttachment({
  required String messageId,
  required String sha256Hex,
  String? preferredDirectoryPath,
}) async => null;

Future<bool> secureStoreSet(String key, String value) async => false;

Future<String?> secureStoreGet(String key) async => null;

Future<bool> secureStoreDelete(String key) async => false;

Future<void> electronDebugLog(
  String scope,
  String message, [
  Map<String, Object?>? details,
]) async {}

Future<void> setTaskbarBadgeCount(int count) async {}

void setElectronTrayActionHandler(void Function(String action)? handler) {}

Future<Map<String, dynamic>> getElectronDeviceInfo() async {
  throw UnsupportedError('Electron is not available on this platform.');
}

Future<List<Map<String, dynamic>>> getElectronPrinters() async {
  throw UnsupportedError('Electron is not available on this platform.');
}

Future<Map<String, dynamic>?> getElectronWindowState() async {
  return null;
}

Future<void> setElectronCompactWindowAllowed(bool allowed) async {}

Future<void> setElectronWindowLanguage(String language) async {}

Future<bool> setElectronWindowTheme(String mode) async => false;

Stream<dynamic>? get onWindowOnline => null;
Stream<dynamic>? get onWindowOffline => null;
bool isLocalNetworkOnline() => true;

Future<List<Map<String, dynamic>>?> pickElectronFiles({
  bool allowMultiple = true,
  bool isImageOnly = false,
  String? title,
}) async => null;

Future<bool> cancelElectronDownload(String transferId) async => false;

Future<String?> copyElectronAttachment({
  required String sourcePath,
  required String destinationPath,
  required bool uniqueName,
}) async => null;

Future<String?> pickElectronSavePath({
  required String defaultFileName,
  String? title,
}) async => null;

Future<String?> pickElectronDirectory({
  String? title,
  String? defaultPath,
}) async {
  return null;
}

Future<Uint8List> fetchElectronBytes({
  required String url,
  Map<String, String>? headers,
}) async {
  throw UnsupportedError('Electron is not available on this platform.');
}

Future<String> fetchElectronDataUri({
  required String url,
  Map<String, String>? headers,
  String? fallbackMimeType,
}) async {
  throw UnsupportedError('Electron is not available on this platform.');
}

Future<String> fetchElectronObjectUrl({
  required String url,
  Map<String, String>? headers,
  String? fallbackMimeType,
}) async {
  throw UnsupportedError('Electron is not available on this platform.');
}

void revokeObjectUrl(String url) {}

Future<void> openUrlInNewTab(String url) async {
  throw UnsupportedError('Browser windows are only available on web.');
}

Future<void> printUrl(
  String url, {
  String? printerName,
  String? jobId,
  bool? disableAdobeFallback,
}) async {
  throw UnsupportedError('Browser printing is only available on web.');
}

Future<Map<String, dynamic>> printBytes({
  required Uint8List bytes,
  required String fileName,
  String? mimeType,
  String? printerName,
  String? jobId,
  bool? disableAdobeFallback,
  bool showPrintDialog = false,
}) async {
  throw UnsupportedError('Browser printing is only available on web.');
}

Future<void> showBrowserNotification({
  required String title,
  required String body,
  bool silent = true,
  String? soundAssetPath,
  String? conversationId,
  String? recipientId,
}) async {}

bool isPageVisible() => false;

Future<bool> isElectronWindowForegroundVisible() async => false;

void showBrowserAttention(String title) {}

void clearBrowserAttention() {}

Future<void> playBrowserAudioAsset(String assetPath, {double volume = 1.0}) async {}

Future<void> playElectronAudioAsset(String assetPath) async {}

Future<Map<String, dynamic>> probeLanPeer(String targetIp) async {
  throw UnsupportedError('LAN browser probing is only available on web.');
}

Future<List<Map<String, dynamic>>> discoverElectronLanPeers() async {
  return const <Map<String, dynamic>>[];
}

Future<Map<String, dynamic>> requestLanTransfer({
  required String targetIp,
  required String fileName,
  required int fileSizeBytes,
  required String senderName,
  String? mimeType,
}) async {
  throw UnsupportedError('LAN browser transfers are only available on web.');
}

Future<Map<String, dynamic>> uploadLanTransferBytes({
  required String targetIp,
  required String transferId,
  required Uint8List bytes,
  String? uploadToken,
  void Function(int sent, int total)? onProgress,
}) async {
  throw UnsupportedError('LAN browser transfers are only available on web.');
}

Future<Map<String, dynamic>> pickAndSendElectronLanFile({
  required String targetIp,
  required String senderName,
  required int maxBytes,
  String? progressToken,
  String? senderBranchCode,
  String? receiverBranchCode,
}) async {
  throw UnsupportedError(
    'Electron LAN transfers are only available in Electron.',
  );
}

void setElectronLanTransferProgressHandler(
  void Function(Map<String, dynamic> progress)? handler,
) {}

void setElectronLanReceivePendingHandler(
  void Function(List<Map<String, dynamic>> requests)? handler,
) {}

Future<List<Map<String, dynamic>>>
getPendingElectronLanReceiveRequests() async {
  return const <Map<String, dynamic>>[];
}

Future<Map<String, dynamic>> openPendingElectronLanReceiveDialog([
  String? requestId,
]) async {
  throw UnsupportedError('Electron is not available on this platform.');
}

Future<Map<String, dynamic>> getElectronTransferCenterState() async {
  return const <String, dynamic>{};
}

Future<Map<String, dynamic>> updateElectronTransferPolicy(
  Map<String, dynamic> policy,
) async {
  throw UnsupportedError('Electron is not available on this platform.');
}

Future<Map<String, dynamic>> markElectronTransferNotificationsRead() async {
  return const <String, dynamic>{};
}

Future<Map<String, dynamic>> openElectronInboxFileLocation(
  String filePath,
) async {
  throw UnsupportedError('Electron is not available on this platform.');
}

void setElectronUpdaterProgressHandler(
  void Function(Map<String, dynamic> progress)? handler,
) {}

Future<Map<String, dynamic>> startElectronUpdate({
  required String downloadUrl,
  String? token,
  String? checksumSha256,
  String? fileName,
  String? silentInstallArgs,
  String? installerKind,
  String? branchCode,
  String? deviceUid,
}) async {
  throw UnsupportedError('Electron is not available on this platform.');
}

Future<Map<String, dynamic>> applyElectronUpdate([Map<String, dynamic>? options]) async {
  throw UnsupportedError('Electron is not available on this platform.');
}

Future<Map<String, dynamic>> getPreparedElectronUpdate([Map<String, dynamic>? options]) async {
  return const <String, dynamic>{'prepared': false};
}

Future<File> _resolveDownloadFile(
  String fileName, {
  String? preferredDirectoryPath,
}) async {
  final safeName = _sanitizeFileName(fileName);
  final localAppData = Platform.environment['LOCALAPPDATA']?.trim();
  final preferred = preferredDirectoryPath?.trim();
  final fallbackDirectory = preferred != null && preferred.isNotEmpty
      ? Directory(preferred)
      : localAppData != null && localAppData.isNotEmpty
      ? Directory(
          path.join(localAppData, 'iSmart Messenger', 'Storage', 'Documents'),
        )
      : Directory(
          path.join(
            (await getApplicationDocumentsDirectory()).path,
            'iSmart Messenger',
            'Storage',
            'Documents',
          ),
        );
  await fallbackDirectory.create(recursive: true);

  final baseName = path.basenameWithoutExtension(safeName);
  final extension = path.extension(safeName);
  var candidatePath = path.join(fallbackDirectory.path, '$baseName$extension');
  var counter = 1;
  while (await File(candidatePath).exists()) {
    candidatePath = path.join(
      fallbackDirectory.path,
      '$baseName ($counter)$extension',
    );
    counter += 1;
  }
  return File(candidatePath);
}

String _sanitizeFileName(String value) {
  final trimmed = value.trim();
  final safe = trimmed.replaceAll(RegExp(r'[\\/:*?"<>|]'), '_');
  if (safe.isEmpty) {
    return 'download.bin';
  }
  return safe;
}

Future<List<Map<String, dynamic>>> electronListOpenWindows() async =>
    const <Map<String, dynamic>>[];

Future<String?> electronCaptureWindow(int windowId) async => null;

Future<String?> electronCaptureScreen() async => null;

Future<bool> electronOpenRdp(String ip) async => false;

Future<bool> electronOpenPing(String ip) async => false;

Future<Map<String, dynamic>> electronProbePeerStatus(String ip) async =>
    const <String, dynamic>{
      'success': false,
      'message': 'Not supported on this platform.',
    };

Future<Map<String, dynamic>> electronGetStorageBreakdown({String? directoryPath}) async =>
    const <String, dynamic>{'success': false};

Future<bool> electronClearStorageCache({required String category, String? directoryPath}) async =>
    false;

Future<Map<String, dynamic>> electronReadClipboardFiles() async =>
    const <String, dynamic>{
      'success': false,
      'hasFiles': false,
      'files': <Map<String, dynamic>>[],
    };
Future<Map<String, dynamic>> uploadElectronChatAttachment({
  required String url,
  required String filePath,
  String? token,
  required String conversationId,
  String? content,
  String? replyToMessageId,
  String? fileName,
  Map<String, dynamic>? metadata,
  String? transferId,
  void Function(int sent, int total)? onProgress,
}) async => const <String, dynamic>{'success': false, 'error': 'Not supported'};

Future<Map<String, dynamic>> cancelElectronUpload(String transferId) async =>
    const <String, dynamic>{'success': false, 'error': 'Not supported'};

Future<Map<String, dynamic>> downloadElectronChatAttachment({
  required String url,
  required String destinationPath,
  bool uniqueName = false,
  String? token,
  String? transferId,
  void Function(int received, int total)? onProgress,
}) async => const <String, dynamic>{'success': false, 'error': 'Not supported'};

Future<String> calculateElectronFileSha256(String filePath) async => '';
