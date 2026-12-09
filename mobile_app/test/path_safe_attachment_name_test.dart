import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/features/chat/data/chat_attachment_storage.dart';

void main() {
  test('peer-supplied file names cannot escape the target folder', () {
    expect(pathSafeAttachmentName('../../etc/passwd'), 'passwd');
    expect(pathSafeAttachmentName(r'..\..\Windows\evil.dll'), isNot(contains(r'\')));
    expect(pathSafeAttachmentName('..'), 'attachment');
    expect(pathSafeAttachmentName(''), 'attachment');
    expect(pathSafeAttachmentName('تقرير الفرع.pdf'), 'تقرير الفرع.pdf');
  });
}
