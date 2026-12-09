import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:desktop_app/features/chat/data/chat_repository.dart';
import 'package:desktop_app/features/chat/models/chat_models.dart';
import 'package:desktop_app/features/chat/presentation/chat_transfer_manager.dart';
import 'package:desktop_app/features/chat/presentation/widgets/chat_sidebar.dart';
import 'package:desktop_app/features/chat/presentation/widgets/chat_ui_helpers.dart';
import 'package:desktop_app/features/chat/presentation/widgets/create_chat_folder_dialog.dart';
import 'package:desktop_app/shared/models/app_user.dart';
import 'package:desktop_app/shared/providers/providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _ChatRepository extends Fake implements ChatRepository {
  final folders = <ChatFolder>[];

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
}

class _WaitingTransfer extends ChatTransferManager {
  @override
  ChatTransferManagerState build() => ChatTransferManagerState(
    tasks: [
      ChatTransferTask(
        id: 'queued',
        conversationId: 'chat',
        fileName: 'اختبار.pdf',
        type: ChatTransferType.download,
        progress: 0,
        status: ChatTransferStatus.queued,
        createdAt: DateTime.utc(2026),
      ),
    ],
  );
}

void main() {
  for (final compact in [false, true]) {
    testWidgets('opens sidebar actions at compact=$compact', (tester) async {
      final font = FontLoader('NotoSansArabic')
        ..addFont(rootBundle.load('assets/fonts/NotoSansArabic-Regular.ttf'))
        ..addFont(rootBundle.load('assets/fonts/NotoSansArabic-Bold.ttf'));
      await font.load();
      const name = 'محمد أحمد عبد الرحمن محمود';
      final user = AppUser.fromJson({
        'id': 'me',
        'username': 'me',
        'fullName': name,
      });
      final search = TextEditingController();
      final repository = _ChatRepository();
      final chats = compact
          ? <ChatConversation>[]
          : [
              ChatConversation.fromJson({
                'id': 'work-chat',
                'name': 'فريق العمل',
                'type': 'group',
              }),
            ];
      addTearDown(search.dispose);
      var composeCount = 0;
      var favoritesCount = 0;
      void noop() {}

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserProvider.overrideWithValue(user),
            chatRepositoryProvider.overrideWithValue(repository),
            chatTransferManagerProvider.overrideWith(_WaitingTransfer.new),
          ],
          child: MaterialApp(
            locale: const Locale('ar'),
            supportedLocales: const [Locale('ar'), Locale('en')],
            localizationsDelegates: const [
              GlobalMaterialLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
            ],
            theme: ThemeData(
              brightness: compact ? Brightness.dark : Brightness.light,
              fontFamily: 'NotoSansArabic',
            ),
            home: Directionality(
              textDirection: TextDirection.rtl,
              child: Scaffold(
                body: Align(
                  alignment: AlignmentDirectional.topStart,
                  child: SizedBox(
                    width: compact ? 72 : 286,
                    child: ChatSidebar(
                      currentUser: user,
                      compact: compact,
                      currentThemeMode: ThemeMode.system,
                      searchController: search,
                      currentFilter: ChatSidebarFilter.all,
                      conversations: chats,
                      overview: const ChatOverviewData(
                        conversations: [],
                        manageableConversations: [],
                        users: [],
                        departments: [],
                        branches: [],
                        roles: [],
                      ),
                      currentUserId: user.id,
                      typingPreviewByConversationId: const {},
                      selectedConversationId: null,
                      onFilterChanged: (_) {},
                      onConversationSelected: (_) {},
                      onOpenOrStartDirectConversation: (_) {},
                      onCreateConversation: () => composeCount++,
                      onRefresh: noop,
                      onOpenAdmin: noop,
                      onOpenTickets: noop,
                      onOpenFiles: noop,
                      onOpenServers: noop,
                      onOpenProfile: noop,
                      onOpenFavoriteMessages: () => favoritesCount++,
                      onToggleTheme: noop,
                      onTogglePin: (_) {},
                      onToggleMute: (_) {},
                      onToggleArchive: (_) {},
                      onToggleFavorite: (_) {},
                      onDeleteConversation: (_) {},
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      if (!compact) {
        final paragraph = tester.renderObject<RenderParagraph>(find.text(name));
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(find.byTooltip(name), findsOneWidget);
      }

      final menu = find.byTooltip('إجراءات المحادثات');
      expect(menu, findsOneWidget);
      expect(find.byTooltip('محادثة جديدة'), findsNothing);
      final downloads = find.byTooltip('تنزيلات الشات');
      expect(downloads, findsOneWidget);
      expect(
        find.descendant(of: downloads, matching: find.text('1')),
        findsOneWidget,
      );

      Future<void> select(String label) async {
        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(find.text('الحافظة المشتركة'), findsOneWidget);
        expect(find.text('تنزيلات الشات'), findsNothing);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await select('محادثة جديدة');
      expect(composeCount, 1);
      await select('الرسائل المفضلة');
      expect(favoritesCount, 1);
      await tester.tap(downloads);
      await tester.pumpAndSettle();
      expect(find.text('نقل ملفات الشات'), findsOneWidget);
      expect(find.text('اختبار.pdf'), findsOneWidget);
      await tester.tap(find.text('إغلاق'));
      await tester.pumpAndSettle();
      await select('إنشاء مجلد محادثات');
      expect(find.text('إنشاء مجلد محادثات جديد'), findsOneWidget);
      if (!compact) {
        final dialog = find.byType(CreateChatFolderDialog);
        await tester.enterText(
          find.descendant(of: dialog, matching: find.byType(TextField)).first,
          'مجلد العمل',
        );
        await tester.pumpAndSettle();
        final filedChat = find.descendant(
          of: dialog,
          matching: find.text('فريق العمل'),
        );
        await tester.ensureVisible(filedChat);
        await tester.tap(filedChat);
        await tester.pumpAndSettle();
        final submit = find.text('إنشاء المجلد');
        await tester.ensureVisible(submit);
        await tester.tap(submit);
        await tester.pumpAndSettle();
        expect(find.text('مجلد العمل'), findsOneWidget);
        expect(repository.folders.single.conversationIds, ['work-chat']);
        expect(find.text('فريق العمل'), findsOneWidget);
      }
      expect(tester.takeException(), isNull);
    });
  }
}
