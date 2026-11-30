import 'package:desktop_app/features/chat/data/chat_repository.dart';
import 'package:desktop_app/features/chat/models/chat_models.dart';
import 'package:desktop_app/features/chat/presentation/widgets/chat_sidebar.dart';
import 'package:desktop_app/features/chat/presentation/widgets/chat_ui_helpers.dart';
import 'package:desktop_app/shared/models/app_user.dart';
import 'package:desktop_app/shared/providers/providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _ChatRepository extends Fake implements ChatRepository {
  @override
  Future<List<ChatFolder>> getFolders() async => [];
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
      addTearDown(search.dispose);
      var composeCount = 0;
      var favoritesCount = 0;
      void noop() {}

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            currentUserProvider.overrideWithValue(user),
            chatRepositoryProvider.overrideWithValue(_ChatRepository()),
          ],
          child: MaterialApp(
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
                      conversations: const [],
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
      expect(find.byTooltip('تنزيلات الشات'), findsNothing);

      Future<void> select(String label) async {
        await tester.tap(menu);
        await tester.pumpAndSettle();
        expect(find.text('الحافظة المشتركة'), findsOneWidget);
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await select('محادثة جديدة');
      expect(composeCount, 1);
      await select('الرسائل المفضلة');
      expect(favoritesCount, 1);
      await select('تنزيلات الشات');
      expect(find.text('نقل ملفات الشات'), findsOneWidget);
      await tester.tap(find.text('إغلاق'));
      await tester.pumpAndSettle();
      await select('إنشاء مجلد محادثات');
      expect(find.text('إنشاء مجلد محادثات جديد'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }
}
