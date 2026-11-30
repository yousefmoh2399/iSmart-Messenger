import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:gal/gal.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/chat_models.dart';

Future<String> saveAttachmentForMobile({
  required ChatMessage message,
  required String localPath,
}) async {
  final sourceFile = File(localPath);
  if (!sourceFile.existsSync()) {
    throw Exception('الملف غير متوفر محليًا');
  }

  final isVideo = (message.mimeType?.startsWith('video/') ?? false) ||
      ['.mp4', '.mov', '.avi', '.mkv'].contains(
        p.extension(message.fileName ?? localPath).toLowerCase(),
      );

  // 1. Photos -> Mobile Gallery / Studio (album: iSmart Messenger)
  if (message.isImageMessage) {
    try {
      await Gal.putImage(localPath, album: 'iSmart Messenger');
      return 'معرض الصور (iSmart Messenger)';
    } catch (e) {
      debugPrint('[Gal] Save image to gallery error: $e');
    }
  }

  // 2. Videos -> Mobile Gallery / Studio (album: iSmart Messenger)
  if (isVideo) {
    try {
      await Gal.putVideo(localPath, album: 'iSmart Messenger');
      return 'معرض الفيديوهات (iSmart Messenger)';
    } catch (e) {
      debugPrint('[Gal] Save video to gallery error: $e');
    }
  }

  final fileName = pathSafeAttachmentName(message.fileName ?? localPath);
  await for (final directory in _downloadDirectories()) {
    try {
      await directory.create(recursive: true);
      final saved = await _copyUnique(sourceFile, directory, fileName);
      if (Platform.isAndroid) await _scanMediaFile(saved.path);
      return saved.path;
    } on FileSystemException {
      // Android may expose a directory that scoped storage makes read-only.
    }
  }
  throw const FileSystemException('تعذّر حفظ الملف في مجلد التنزيلات.');
}

String pathSafeAttachmentName(String value) {
  final cleaned = p.basename(value).replaceAll(RegExp(r'[<>:"/\\|?*\x00-\x1f]'), '_').trim();
  return cleaned.isEmpty || cleaned == '.' || cleaned == '..' ? 'attachment' : cleaned;
}

Future<void> _scanMediaFile(String filePath) async {
  if (!Platform.isAndroid) return;
  try {
    const channel = MethodChannel('ismart/doc_scanner');
    await channel.invokeMethod<bool>('scanMediaFile', {'path': filePath});
  } catch (_) {}
}

Stream<Directory> _downloadDirectories() async* {
  if (Platform.isAndroid) {
    yield Directory('/storage/emulated/0/Download/iSmart Messenger');
    try {
      final locations = await getExternalStorageDirectories(type: StorageDirectory.downloads);
      if (locations != null && locations.isNotEmpty) {
        yield Directory(p.join(locations.first.path, 'iSmart Messenger'));
      }
    } catch (_) {}
  }
  final documents = await getApplicationDocumentsDirectory();
  yield Directory(p.join(documents.path, 'iSmart Messenger', 'Downloads'));
}

Future<File> _copyUnique(File source, Directory directory, String name) async {
  final stem = p.basenameWithoutExtension(name);
  final extension = p.extension(name);
  var index = 0;
  while (true) {
    final fileName = index == 0 ? name : '$stem ($index)$extension';
    final target = File(p.join(directory.path, fileName));
    try {
      await target.create(exclusive: true);
    } on FileSystemException {
      if (!await target.exists()) rethrow;
      index++;
      continue;
    }
    try {
      return await source.copy(target.path);
    } on FileSystemException {
      try { await target.delete(); } catch (_) {}
      rethrow;
    }
  }
}
