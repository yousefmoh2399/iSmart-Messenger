import 'dart:async';

import 'package:desktop_app/core/config/api_base_url_store.dart';
import 'package:desktop_app/shared/providers/providers.dart';
import 'package:desktop_app/shared/widgets/server_settings_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _address = 'https://ismartdbacd.dpdns.org';

class _AddressStore extends ApiBaseUrlStore {
  Completer<void>? write;

  @override
  Future<String> load() async => _address;

  @override
  Future<void> save(String value) {
    expect(value, _address);
    write = Completer<void>();
    return write!.future;
  }
}

class _Connection extends ServerConnectionController {
  bool available = false;

  @override
  Future<ServerConnectionState> build() => probe(_address);

  @override
  Future<ServerConnectionState> probe(String baseUrl) async =>
      ServerConnectionState(
        isConnected: available,
        message: available ? 'Connected' : 'The server did not respond.',
        baseUrl: baseUrl,
      );

  @override
  Future<ServerConnectionState> refresh({
    String? baseUrl,
    bool preserveConnectedStateOnFailure = false,
  }) => probe(baseUrl ?? _address);
}

void main() {
  test(
    'an explicit HTTPS override survives loading and a new admin default',
    () async {
      SharedPreferences.setMockInitialValues({});
      await ApiBaseUrlStore().save('$_address/');
      await ApiBaseUrlStore().saveAdminDefault('https://default.example');
      expect(await ApiBaseUrlStore().load(), _address);
      expect(await ApiBaseUrlStore().isUserOverrideEnabled(), isTrue);
    },
  );

  testWidgets(
    'reports connection and storage failures before confirming a save',
    (tester) async {
      final store = _AddressStore();
      final connection = _Connection();
      final container = ProviderContainer(
        overrides: [
          apiBaseUrlStoreProvider.overrideWithValue(store),
          serverConnectionControllerProvider.overrideWith(() => connection),
        ],
      );
      addTearDown(container.dispose);
      await container.read(apiBaseUrlControllerProvider.future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => ServerSettingsDialog.show(context),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final save = find.byType(FilledButton);

      await tester.enterText(find.byType(TextField), '$_address/');
      await tester.tap(save);
      await tester.pumpAndSettle();
      expect(find.text('The server did not respond.'), findsOneWidget);
      expect(store.write, isNull);

      connection.available = true;
      await tester.tap(save);
      await tester.pump();
      expect(find.byType(ServerSettingsDialog), findsOneWidget);
      expect(tester.widget<FilledButton>(save).onPressed, isNull);
      store.write!.completeError(StateError('disk write failed'));
      await tester.pumpAndSettle();
      expect(
        find.text('Could not store the server address on this device.'),
        findsOneWidget,
      );

      await tester.tap(save);
      await tester.pump();
      store.write!.complete();
      await tester.pumpAndSettle();
      expect(find.byType(ServerSettingsDialog), findsNothing);
      expect(find.text('Server address saved.'), findsOneWidget);
    },
  );
}
