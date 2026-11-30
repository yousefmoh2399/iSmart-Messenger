import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/core/network/api_client.dart';
import 'package:mobile_app/features/auth/data/auth_repository.dart';
import 'package:mobile_app/features/auth/presentation/auth_controller.dart';
import 'package:mobile_app/features/chat/models/chat_models.dart';
import 'package:mobile_app/features/chat/presentation/chat_overview_controller.dart';
import 'package:mobile_app/shared/models/app_user.dart';
import 'package:mobile_app/shared/providers/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('login and logout refresh consumers watching the active session', () async {
    SharedPreferences.setMockInitialValues({});
    final repository = _SessionRepository();
    final overview = _SessionAwareOverview();
    final container = ProviderContainer(overrides: [
      authRepositoryProvider.overrideWithValue(repository),
      chatOverviewControllerProvider.overrideWith(() => overview),
    ]);
    addTearDown(container.dispose);
    final subscription = container.listen(chatOverviewControllerProvider, (_, _) {});
    addTearDown(subscription.close);

    final auth = container.read(authControllerProvider.notifier);
    await auth.initializeAuth();
    await container.read(chatOverviewControllerProvider.future);

    await auth.login(username: 'tester', password: 'test');
    await container.read(chatOverviewControllerProvider.future);
    expect(container.read(authControllerProvider).status, AuthStatus.authenticated);
    expect(overview.lastStatus, AuthStatus.authenticated);

    await auth.logout();
    await container.read(chatOverviewControllerProvider.future);
    expect(container.read(authControllerProvider).status, AuthStatus.unauthenticated);
    expect(overview.lastStatus, AuthStatus.unauthenticated);
    expect(repository.loggedOut, isTrue);
  });
}

class _SessionRepository extends AuthRepository {
  _SessionRepository() : super(ApiClient(baseUrl: 'http://127.0.0.1'));

  bool loggedOut = false;

  @override
  Future<AppUser?> restoreSession() async => null;

  @override
  Future<AppUser> login({
    required String username,
    required String password,
    bool rememberUsername = false,
  }) async => AppUser.fromJson({'id': 'user', 'username': username});

  @override
  Future<StoredAuthSession?> getSession() async => null;

  @override
  Future<void> logout({String? pushToken}) async => loggedOut = true;
}

class _SessionAwareOverview extends ChatOverviewController {
  AuthStatus? lastStatus;

  @override
  Future<ChatOverviewData> build() async {
    lastStatus = ref.watch(authControllerProvider).status;
    return const ChatOverviewData(
      conversations: [],
      manageableConversations: [],
      users: [],
      departments: [],
      branches: [],
      roles: [],
    );
  }
}
