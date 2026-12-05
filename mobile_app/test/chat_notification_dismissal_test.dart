import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/shared/services/local_notification_service.dart';

class _Notifications extends Fake implements FlutterLocalNotificationsPlugin {
  final cancelled = <(int, String?)>[];
  int scans = 0;

  @override
  Future<List<ActiveNotification>> getActiveNotifications() async {
    scans++;
    return const [
      ActiveNotification(id: 0, tag: 'chat_read'),
      ActiveNotification(id: 77, tag: 'chat_read'),
      ActiveNotification(id: 78, groupKey: 'com.ismart.messenger.chat.read'),
      ActiveNotification(id: 0, tag: 'chat_unread'),
      ActiveNotification(id: 79, tag: 'ticket_test'),
    ];
  }

  @override
  Future<void> cancel(int id, {String? tag}) async => cancelled.add((id, tag));
}

void main() {
  test('dismisses tagged push and local notifications for the read chat only', () async {
    final plugin = _Notifications();
    await LocalNotificationService.cancelDeliveredChatNotifications(plugin, {'read', 'other'});
    expect(plugin.scans, 1);
    expect(plugin.cancelled, [(0, 'chat_read'), (77, 'chat_read'), (78, null)]);
  });
}
