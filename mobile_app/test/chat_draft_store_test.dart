import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/features/chat/data/chat_draft_store.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('coalesces rapid typing into one debounced preference write', () async {
    SharedPreferences.setMockInitialValues({});
    const store = ChatDraftStore();

    await store.save('conversation-1', 'h');
    await store.save('conversation-1', 'he');
    await store.save('conversation-1', 'hel');
    await store.save('conversation-1', 'hello');

    expect(await store.load('conversation-1'), 'hello');
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('chat_text_drafts_v1'), isNull);

    await store.flush();
    expect(preferences.getString('chat_text_drafts_v1'), contains('hello'));

    await store.clear('conversation-1');
    expect(await store.load('conversation-1'), isNull);
  });
}
