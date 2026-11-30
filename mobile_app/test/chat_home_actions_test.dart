import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/features/auth/presentation/auth_controller.dart';
import 'package:mobile_app/features/chat/data/chat_repository.dart';
import 'package:mobile_app/features/chat/data/chat_socket_service.dart';
import 'package:mobile_app/features/chat/models/chat_models.dart';
import 'package:mobile_app/features/chat/presentation/chat_home_screen.dart';
import 'package:mobile_app/features/chat/presentation/chat_overview_controller.dart';
import 'package:mobile_app/features/chat/presentation/chat_realtime_controller.dart';
import 'package:mobile_app/features/chat/presentation/widgets/message_reminder_sheet.dart';
import 'package:mobile_app/features/chat/presentation/widgets/new_conversation_sheet.dart';
import 'package:mobile_app/shared/models/app_user.dart';
import 'package:mobile_app/shared/providers/providers.dart';

class _AuthController extends AuthController {
  @override
  AuthState build() => AuthState(
    status: AuthStatus.authenticated,
    user: AppUser.fromJson({
      'id': 'me',
      'username': 'me',
      'fullName': 'محمد أحمد عبد الرحمن محمود',
    }),
  );
}

class _OverviewController extends ChatOverviewController {
  @override
  Future<ChatOverviewData> build() async => const ChatOverviewData(
    conversations: [],
    manageableConversations: [],
    users: [],
    departments: [],
    branches: [],
    roles: [],
  );

  @override
  Future<void> ensureAllUsersLoaded() async {}
}

class _ThemeController extends ThemeModeController {
  @override
  Future<ThemeMode> build() async => ThemeMode.dark;
}

class _RealtimeController extends ChatRealtimeController {
  @override
  ChatRealtimeState build() => ChatRealtimeState(
    status: ChatConnectionStatus.connected,
    message: null,
    lastChangedAt: DateTime(2026),
  );
}

class _Reminders extends ChatMessageRemindersController {
  @override
  Future<List<ChatMessageReminder>> build() async => [];
}

class _Repository extends Fake implements ChatRepository {
  @override
  Future<List<ChatFolder>> getFolders() async => [];
}

void main() {
  testWidgets('mobile chat exposes actions in a single menu', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final socket = ChatSocketService();
    addTearDown(socket.dispose);
    final navigator = GlobalKey<NavigatorState>();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_AuthController.new),
          chatOverviewControllerProvider.overrideWith(_OverviewController.new),
          chatSocketServiceProvider.overrideWithValue(socket),
          chatRepositoryProvider.overrideWithValue(_Repository()),
          chatRealtimeControllerProvider.overrideWith(_RealtimeController.new),
          themeModeControllerProvider.overrideWith(_ThemeController.new),
          chatMessageRemindersProvider.overrideWith(_Reminders.new),
        ],
        child: MaterialApp(
          theme: ThemeData.dark(),
          navigatorKey: navigator,
          builder: (context, child) => Directionality(
            textDirection: TextDirection.rtl,
            child: child!,
          ),
          home: const ChatHomeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('محمد أحمد عبد الرحمن محمود'), findsOneWidget);
    expect(find.byTooltip('محادثة جديدة'), findsNothing);
    expect(find.byTooltip('تنزيلات الشات'), findsNothing);

    final menu = find.byTooltip('إجراءات المحادثات');
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('محادثة جديدة'), findsOneWidget);
    expect(find.text('إنشاء مجلد محادثات'), findsOneWidget);
    await tester.tap(find.text('تنزيلات الشات'));
    await tester.pumpAndSettle();
    expect(find.text('لم تبدأ أي تنزيلات بعد.'), findsOneWidget);

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('إنشاء مجلد محادثات'));
    await tester.pumpAndSettle();
    expect(find.text('إنشاء مجلد محادثات جديد'), findsOneWidget);

    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.tap(menu);
    await tester.pumpAndSettle();
    await tester.tap(find.text('محادثة جديدة'));
    await tester.pumpAndSettle();
    expect(find.byType(NewConversationSheet), findsOneWidget);
  });
}
