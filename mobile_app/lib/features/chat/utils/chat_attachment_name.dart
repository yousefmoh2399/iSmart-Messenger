import 'package:path/path.dart' as p;

/// A chat filename may come from a Windows path even in Flutter Web.
String? chatAttachmentBaseName(String? value) {
  final input = value?.trim();
  if (input == null || input.isEmpty) return null;
  final name = p.windows.basename(input).trim();
  return name.isEmpty || name == '.' || name == '..' ? null : name;
}

bool isChatPdfAttachment({
  String? messageType,
  String? fileName,
  String? fileUrl,
  String? mimeType,
}) {
  if (messageType == 'pdf' ||
      mimeType?.split(';').first.trim().toLowerCase() == 'application/pdf') {
    return true;
  }
  if (messageType != null && messageType != 'file' && messageType != 'text') {
    return false;
  }
  if (fileName?.toLowerCase().endsWith('.pdf') == true) return true;

  final segments = Uri.tryParse(fileUrl ?? '')?.pathSegments;
  if (segments == null || segments.isEmpty) return false;
  final last = segments.last.toLowerCase();
  if (segments.length > 1 && (last == 'file' || last == 'download')) {
    return segments[segments.length - 2].toLowerCase().endsWith('.pdf');
  }
  return last.endsWith('.pdf');
}
