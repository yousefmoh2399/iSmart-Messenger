import 'package:desktop_app/features/chat/utils/chat_attachment_policy.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/features/chat/models/chat_models.dart';

void main() {
  test('recognizes a PDF attachment from an old backend response', () {
    const url = '/api/chat/messages/chat/old-upload.pdf/file';
    final message = ChatMessage.fromJson({
      'id': 'old-message',
      'conversationId': 'chat',
      'senderId': 'sender',
      'messageType': 'file',
      'mimeType': 'application/octet-stream',
      'fileName': 'C__Users_sender_Documents_تقرير',
      'fileUrl': url,
    });

    expect(message.isPdfMessage, isTrue);
    expect(message.fileName, 'C__Users_sender_Documents_تقرير.pdf');
    expect(message.fileUrl, endsWith(url));
  });

  test('attachment names hide sender paths and retain PDF name and media URL', () {
    const fileUrl = '/api/chat/messages/chat/stored.pdf/file';
    ChatMessage message(String fileName) => ChatMessage.fromJson({
      'id': 'message',
      'conversationId': 'chat',
      'senderId': 'sender',
      'messageType': 'file',
      'mimeType': 'application/pdf',
      'fileName': fileName,
      'fileUrl': fileUrl,
      'content': 'مرفق للمراجعة',
    });

    final windows = message(r'C:\Users\sender\Documents\تقرير المبيعات.PDF');
    expect(windows.fileName, 'تقرير المبيعات.PDF');
    expect(windows.fileUrl, endsWith(fileUrl));
    expect(windows.content, 'مرفق للمراجعة');
    expect(message(r'\\branch\shared\تقرير').fileName, 'تقرير.pdf');
    expect(message('/data/user/0/files/تقرير.pdf').fileName, 'تقرير.pdf');
    expect(message('تقرير.pdf').fileName, 'تقرير.pdf');
  });

  test('legacy PDF metadata restores missing names and preserves existing PDF extensions', () {
    ChatMessage parse(String? name) => ChatMessage.fromJson({
      'id': 'message', 'conversationId': 'chat', 'senderId': 'sender',
      'mimeType': 'application/pdf', 'messageType': 'file', 'fileName': name,
    });
    expect(parse('تقرير').fileName, 'تقرير.pdf');
    expect(parse(null).fileName, 'attachment.pdf');
    expect(parse('تقرير.PDF').fileName, 'تقرير.PDF');
  });
  test('allows extensions when the blocklist is empty', () {
    expect(isChatAttachmentExtensionBlocked('archive.EXE'), isFalse);
  });

  test('uses a generic message for non-Dio errors', () {
    expect(messageFromChatDioError(StateError('failed')), 'تعذر إرسال الملف.');
  });

  test('prefers response messages over Dio exception messages', () {
    final request = RequestOptions(path: '/upload');
    final error = DioException(
      requestOptions: request,
      response: Response(
        requestOptions: request,
        data: {'message': ' الملف كبير جدًا '},
      ),
      message: 'network failure',
    );

    expect(messageFromChatDioError(error), 'الملف كبير جدًا');
  });

  test(
    'falls back through response error, exception, and generic messages',
    () {
      final request = RequestOptions(path: '/upload');
      final responseError = DioException(
        requestOptions: request,
        response: Response(
          requestOptions: request,
          data: {'error': 'صيغة غير مدعومة'},
        ),
      );
      final exceptionMessage = DioException(
        requestOptions: request,
        message: ' timed out ',
      );
      final emptyMessage = DioException(requestOptions: request, message: ' ');

      expect(messageFromChatDioError(responseError), 'صيغة غير مدعومة');
      expect(messageFromChatDioError(exceptionMessage), 'timed out');
      expect(messageFromChatDioError(emptyMessage), 'تعذر إرسال الملف.');
    },
  );
}
