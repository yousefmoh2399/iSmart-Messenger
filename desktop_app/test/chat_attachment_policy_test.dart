import 'package:desktop_app/features/chat/utils/chat_attachment_policy.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:desktop_app/features/chat/models/chat_models.dart';

void main() {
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
