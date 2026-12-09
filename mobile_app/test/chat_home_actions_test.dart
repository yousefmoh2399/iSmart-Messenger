import 'package:flutter/cupertino.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:mobile_app/features/auth/presentation/auth_controller.dart';
import 'package:mobile_app/features/chat/data/chat_local_cache.dart';
import 'package:mobile_app/features/chat/data/chat_repository.dart';
import 'package:mobile_app/features/chat/data/chat_socket_service.dart';
import 'package:mobile_app/features/chat/models/chat_models.dart';
import 'package:mobile_app/features/chat/presentation/chat_home_screen.dart';
import 'package:mobile_app/features/chat/presentation/chat_overview_controller.dart';
import 'package:mobile_app/features/chat/presentation/chat_realtime_controller.dart';
import 'package:mobile_app/features/chat/presentation/group_management_screen.dart';
import 'package:mobile_app/features/chat/presentation/widgets/create_chat_folder_dialog.dart';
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
  _OverviewController({this.longLists = false, this.previewFixtures = false});

  final bool longLists;
  final bool previewFixtures;

  @override
  Future<ChatOverviewData> build() async => ChatOverviewData(
    conversations: [
      ChatConversation.fromJson({
        'id': 'latest',
        'type': 'group',
        'name': 'فريق المبيعات',
        'unreadCount': 2,
        'updatedAt': '2026-11-30T12:00:00Z',
        if (previewFixtures)
          'lastMessage': {
            'senderId': 'peer',
            'senderName': 'أحمد',
            'messageType': 'text',
            'content': 'تمام',
          },
      }),
      ChatConversation.fromJson({
        'id': 'older',
        'type': 'group',
        'name': 'أرشيف المشروع',
        'updatedAt': '2026-11-29T12:00:00Z',
        if (previewFixtures) 'lastMessage': {'messageType': 'image'},
      }),
      if (previewFixtures)
        ChatConversation.fromJson({
          'id': 'direct',
          'type': 'direct',
          'name': 'Direct messages',
          'updatedAt': '2026-11-28T12:00:00Z',
          'lastMessage': {
            'senderId': 'peer',
            'senderName': 'أحمد',
            'messageType': 'text',
            'content': 'تمام',
          },
        }),
      if (longLists)
        for (var i = 0; i < 24; i++)
          ChatConversation.fromJson({
            'id': 'chat-$i',
            'type': 'group',
            'name': 'Chat $i',
          }),
    ],
    manageableConversations: [],
    users: [
      if (longLists)
        for (var i = 0; i < 24; i++)
          ChatDirectoryUser.fromJson({
            'id': 'user-$i',
            'username': 'user$i',
            'fullName': 'Colleague $i',
            'isActive': true,
          }),
    ],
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

class _Cache extends Fake implements ChatLocalCache {
  @override
  Future<void> saveConversations(List<ChatConversation> conversations) async {}

  @override
  Future<void> saveOverviewData(ChatOverviewData data) async {}
}

class _Repository extends Fake implements ChatRepository {
  final seen = <String>[];
  final folders = <ChatFolder>[];

  @override
  ChatLocalCache get cache => _Cache();

  @override
  Future<List<ChatFolder>> getFolders() async => List.of(folders);

  @override
  Future<ChatFolder> createFolder({
    required String name,
    String? icon,
    List<String> conversationIds = const [],
  }) async {
    final folder = ChatFolder(
      id: 'folder-1',
      name: name,
      icon: icon,
      conversationIds: conversationIds,
      order: 0,
    );
    folders.add(folder);
    return folder;
  }

  @override
  Future<void> markConversationSeen(String conversationId) async {
    seen.add(conversationId);
  }
}

void main() {
  // Weekday names in the inbox need the date data for both app languages;
  // without it the result depends on what day the suite runs.
  setUpAll(() async {
    await initializeDateFormatting('ar');
    await initializeDateFormatting('en');
  });

  testWidgets('creating a folder from All keeps the chat list usable', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final socket = ChatSocketService();
    addTearDown(socket.dispose);
    final repository = _Repository();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_AuthController.new),
          chatOverviewControllerProvider.overrideWith(_OverviewController.new),
          chatSocketServiceProvider.overrideWithValue(socket),
          chatRepositoryProvider.overrideWithValue(repository),
          chatRealtimeControllerProvider.overrideWith(_RealtimeController.new),
          themeModeControllerProvider.overrideWith(_ThemeController.new),
          chatMessageRemindersProvider.overrideWith(_Reminders.new),
        ],
        child: const MaterialApp(
          locale: Locale('ar'),
          supportedLocales: [Locale('ar')],
          localizationsDelegates: GlobalMaterialLocalizations.delegates,
          home: ChatHomeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('فريق المبيعات'), findsOneWidget);
    await tester.tap(find.byTooltip('إجراءات المحادثات'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('إنشاء مجلد محادثات'));
    await tester.pumpAndSettle();
    final dialog = find.byType(CreateChatFolderDialog);
    await tester.enterText(
      find.descendant(of: dialog, matching: find.byType(TextField)).first,
      'مجلد العمل',
    );
    await tester.pumpAndSettle();
    for (final name in ['فريق المبيعات', 'أرشيف المشروع']) {
      final filedChat = find.descendant(of: dialog, matching: find.text(name));
      await tester.ensureVisible(filedChat);
      await tester.tap(filedChat);
      await tester.pumpAndSettle();
    }
    final submit = find.text('إنشاء المجلد');
    await tester.ensureVisible(submit);
    await tester.tap(submit);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('مجلد العمل'), findsOneWidget);
    expect(repository.folders.single.conversationIds, ['latest', 'older']);
    expect(find.text('أرشيف المشروع'), findsOneWidget);
    expect(find.text('فريق المبيعات'), findsOneWidget);
    final groupsTab = find.widgetWithText(Tab, 'المجموعات');
    await tester.ensureVisible(groupsTab);
    await tester.pumpAndSettle();
    await tester.tap(groupsTab);
    await tester.pumpAndSettle();
    expect(find.text('فريق المبيعات'), findsOneWidget);
    expect(find.text('مجلد العمل'), findsNothing);
    final allTab = find.widgetWithText(Tab, 'الكل');
    await tester.ensureVisible(allTab);
    await tester.pumpAndSettle();
    await tester.tap(allTab);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('فريق المبيعات'), findsOneWidget);
  });

  testWidgets('mark all as read clears unread chats from the header menu', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(360, 740));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final socket = ChatSocketService();
    addTearDown(socket.dispose);
    final repository = _Repository();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_AuthController.new),
          chatOverviewControllerProvider.overrideWith(_OverviewController.new),
          chatSocketServiceProvider.overrideWithValue(socket),
          chatRepositoryProvider.overrideWithValue(repository),
          chatRealtimeControllerProvider.overrideWith(_RealtimeController.new),
          themeModeControllerProvider.overrideWith(_ThemeController.new),
          chatMessageRemindersProvider.overrideWith(_Reminders.new),
        ],
        child: MaterialApp(
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
          theme: ThemeData.dark(),
          builder: (context, child) => Directionality(
            textDirection: TextDirection.rtl,
            child: child!,
          ),
          home: const ChatHomeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final unreadBadge = find.descendant(
      of: find.widgetWithText(Tab, 'غير مقروء'),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is Text && RegExp(r'^\d+$').hasMatch(widget.data ?? ''),
      ),
    );
    expect(unreadBadge, findsOneWidget);

    await tester.tap(find.byTooltip('إجراءات المحادثات'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('تعليم الكل كمقروء'));
    await tester.pumpAndSettle();

    expect(repository.seen, ['latest']);
    expect(unreadBadge, findsNothing);
    await tester.tap(find.widgetWithText(Tab, 'غير مقروء'));
    await tester.pumpAndSettle();
    expect(find.text('فريق المبيعات'), findsNothing);
    expect(tester.takeException(), isNull);
    // Let the debounced conversation-cache save run before teardown.
    await tester.pump(const Duration(seconds: 3));
  });

  testWidgets('inbox preserves message text when the app language changes', (
    tester,
  ) async {
    final socket = ChatSocketService();
    addTearDown(socket.dispose);
    final locale = ValueNotifier(const Locale('en'));
    addTearDown(locale.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_AuthController.new),
          chatOverviewControllerProvider.overrideWith(
            () => _OverviewController(previewFixtures: true),
          ),
          chatSocketServiceProvider.overrideWithValue(socket),
          chatRepositoryProvider.overrideWithValue(_Repository()),
          chatRealtimeControllerProvider.overrideWith(_RealtimeController.new),
          themeModeControllerProvider.overrideWith(_ThemeController.new),
          chatMessageRemindersProvider.overrideWith(_Reminders.new),
        ],
        child: ValueListenableBuilder<Locale>(
          valueListenable: locale,
          builder: (context, value, child) => MaterialApp(
            locale: value,
            supportedLocales: const [Locale('ar'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: child,
          ),
          child: const ChatHomeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('تمام'), findsOneWidget);
    expect(find.text('أحمد: تمام'), findsOneWidget);
    expect(find.text('Okay'), findsNothing);
    // The 📷 marker is drawn as an icon in front of the label.
    expect(find.textContaining('Image', findRichText: true), findsOneWidget);
    expect(find.byIcon(Icons.photo_camera_rounded), findsOneWidget);

    locale.value = const Locale('ar');
    await tester.pumpAndSettle();
    expect(find.text('تمام'), findsOneWidget);
    expect(find.text('أحمد: تمام'), findsOneWidget);
    expect(find.textContaining('صورة', findRichText: true), findsOneWidget);
    expect(find.byIcon(Icons.photo_camera_rounded), findsOneWidget);
  });

  testWidgets('group header scrolls away and add members opens directly', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 520));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final group = ChatConversation.fromJson({
      'id': 'group-for-test',
      'type': 'group',
      'name': 'Team management example',
      'createdBy': 'me',
    });
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_AuthController.new),
          chatOverviewControllerProvider.overrideWith(
            () => _OverviewController(longLists: true),
          ),
        ],
        child: MaterialApp(
          home: GroupManagementScreen(
            conversation: group,
            startAddingMembers: true,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final heading = find.text('Team management example');
    final search = find.byType(CupertinoSearchTextField);
    expect(heading, findsOneWidget);
    expect(find.text('Colleague 0'), findsOneWidget);
    final position = tester.getTopLeft(heading).dy;
    await tester.dragFrom(tester.getCenter(search), const Offset(0, -170));
    await tester.pumpAndSettle();
    if (heading.evaluate().isNotEmpty) {
      expect(tester.getTopLeft(heading).dy, lessThan(position));
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('English inbox collapses search and the compose sheet scrolls from its header content', (tester) async {
    await tester.binding.setSurfaceSize(const Size(360, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final socket = ChatSocketService();
    addTearDown(socket.dispose);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authControllerProvider.overrideWith(_AuthController.new),
          chatOverviewControllerProvider.overrideWith(
            () => _OverviewController(longLists: true),
          ),
          chatSocketServiceProvider.overrideWithValue(socket),
          chatRepositoryProvider.overrideWithValue(_Repository()),
          chatRealtimeControllerProvider.overrideWith(_RealtimeController.new),
          themeModeControllerProvider.overrideWith(_ThemeController.new),
          chatMessageRemindersProvider.overrideWith(_Reminders.new),
        ],
        child: const MaterialApp(home: ChatHomeScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.widgetWithText(Tab, 'All'), findsOneWidget);
    expect(find.widgetWithText(Tab, 'Unread'), findsOneWidget);
    await tester.tap(find.text('Directory'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(Tab, 'Departments'), findsOneWidget);
    expect(find.widgetWithText(Tab, 'Branches'), findsOneWidget);
    expect(find.widgetWithText(Tab, 'People'), findsOneWidget);
    await tester.tap(find.widgetWithText(Tab, 'People'));
    await tester.pumpAndSettle();
    expect(find.text('Online now'), findsOneWidget);
    await tester.tap(find.text('Online now'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Chats').last);
    await tester.pumpAndSettle();
    final inbox = find.byKey(const PageStorageKey('inbox'));
    await tester.drag(inbox, const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    await tester.drag(inbox, const Offset(0, 80));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
    await tester.drag(inbox, const Offset(0, -160));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.search_rounded).first);
    await tester.pumpAndSettle();
    expect(tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus, isTrue);

    await tester.tap(find.byIcon(CupertinoIcons.square_pencil));
    await tester.pumpAndSettle();
    final sheet = find.byType(NewConversationSheet);
    final search = find.descendant(of: sheet, matching: find.byType(TextField));
    final scroll = find.descendant(of: sheet, matching: find.byType(CustomScrollView));
    final scrollable = tester.state<ScrollableState>(
      find.descendant(of: scroll, matching: find.byType(Scrollable)).first,
    );
    await tester.showKeyboard(search);
    final searchFocus = tester.widget<EditableText>(
      find.descendant(of: search, matching: find.byType(EditableText)),
    ).focusNode;
    expect(searchFocus.hasFocus, isTrue);
    await tester.dragFrom(tester.getCenter(search), const Offset(0, -180));
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, greaterThan(0));
    expect(searchFocus.hasFocus, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('mobile inbox exposes compose and secondary actions separately', (tester) async {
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
          locale: const Locale('ar'),
          supportedLocales: const [Locale('ar'), Locale('en')],
          localizationsDelegates: const [
            GlobalMaterialLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
          ],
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

    expect(find.byTooltip('محادثة جديدة'), findsOneWidget);
    expect(find.byTooltip('ترتيب المحادثات'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(find.byTooltip('تنزيلات الشات'), findsNothing);

    final recent = find.text('فريق المبيعات');
    final older = find.text('أرشيف المشروع');
    expect(tester.getTopLeft(recent).dy, lessThan(tester.getTopLeft(older).dy));

    await tester.tap(find.widgetWithText(Tab, 'غير مقروء'));
    await tester.pumpAndSettle();
    expect(recent, findsOneWidget);
    expect(older, findsNothing);
    await tester.tap(find.widgetWithText(Tab, 'الكل'));
    await tester.pumpAndSettle();
    expect(older, findsOneWidget);

    await tester.tap(find.byTooltip('ترتيب المحادثات'));
    await tester.pumpAndSettle();
    await tester.tap(find.ancestor(
      of: find.text('حسب الاسم'),
      matching: find.byWidgetPredicate((widget) => widget is CheckedPopupMenuItem),
    ));
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(older).dy, lessThan(tester.getTopLeft(recent).dy));

    await tester.enterText(find.byType(TextField).first, 'المبيعات');
    await tester.pumpAndSettle();
    expect(recent, findsOneWidget);
    expect(older, findsNothing);
    await tester.tap(find.byTooltip('مسح البحث'));
    await tester.pumpAndSettle();

    final menu = find.byTooltip('إجراءات المحادثات');
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('محادثة جديدة'), findsNothing);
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
    await tester.tap(find.byTooltip('محادثة جديدة'));
    await tester.pumpAndSettle();
    expect(find.byType(NewConversationSheet), findsOneWidget);
  });
}
