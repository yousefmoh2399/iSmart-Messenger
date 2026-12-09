import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mobile_app/core/theme/theme_mode_store.dart';
import 'package:mobile_app/features/chat/providers/conversation_appearance_provider.dart';
import 'package:mobile_app/shared/models/app_user.dart';
import 'package:mobile_app/shared/providers/providers.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Server extends ApiBaseUrlController {
  @override
  Future<String> build() async => 'https://test.example';
}

class _DelayedThemeStore extends ThemeModeStore {
  final releaseFirstSave = Completer<void>();
  final saves = <ThemeMode>[];

  @override
  Future<ThemeMode> load() async => ThemeMode.light;

  @override
  Future<void> save(ThemeMode mode) async {
    if (saves.isEmpty) await releaseFirstSave.future;
    saves.add(mode);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('conversation appearance persists per chat and reset inherits global', () async {
    SharedPreferences.setMockInitialValues({});
    ProviderContainer createContainer() => ProviderContainer(overrides: [
      apiBaseUrlControllerProvider.overrideWith(_Server.new),
      currentUserProvider.overrideWith(
        (ref) => AppUser.fromJson({'id': 'me', 'username': 'me'}),
      ),
    ]);
    final first = conversationAppearanceProvider('first');
    final second = conversationAppearanceProvider('second');

    final container = createContainer();
    final listener = container.listen(first, (_, _) {});
    await container.read(apiBaseUrlControllerProvider.future);
    expect(await container.read(first.future), isNull);
    await container.read(first.notifier).save(
      ChatPreferences.defaults.copyWith(themeId: 'custom'),
    );
    expect((await container.read(first.future))?.themeId, 'custom');
    expect(await container.read(second.future), isNull);
    listener.close();
    container.dispose();

    final reopened = createContainer();
    addTearDown(reopened.dispose);
    reopened.listen(first, (_, _) {});
    await reopened.read(apiBaseUrlControllerProvider.future);
    expect((await reopened.read(first.future))?.themeId, 'custom');
    await reopened.read(first.notifier).save(null);
    expect(await reopened.read(first.future), isNull);
  });

  test('rapid theme toggles apply immediately and persist in order', () async {
    final store = _DelayedThemeStore();
    final container = ProviderContainer(overrides: [
      themeModeStoreProvider.overrideWithValue(store),
    ]);
    addTearDown(container.dispose);
    await container.read(themeModeControllerProvider.future);
    final controller = container.read(themeModeControllerProvider.notifier);
    final first = controller.cycleThemeMode();
    expect(container.read(themeModeControllerProvider).valueOrNull, ThemeMode.dark);
    final second = controller.cycleThemeMode();
    expect(container.read(themeModeControllerProvider).valueOrNull, ThemeMode.light);
    store.releaseFirstSave.complete();
    await Future.wait([first, second]);
    expect(store.saves, [ThemeMode.dark, ThemeMode.light]);
  });
}
