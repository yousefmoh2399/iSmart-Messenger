import 'dart:convert';

import 'package:mobile_app/core/network/api_client.dart';
import 'package:mobile_app/core/network/client_version.dart';
import 'package:mobile_app/shared/providers/providers.dart';
import 'package:mobile_app/shared/widgets/required_update_screen.dart';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
// ignore: depend_on_referenced_packages
import 'package:url_launcher_platform_interface/url_launcher_platform_interface.dart';

const _server = 'http://localhost:5000';
const _link = 'https://updates.example.test/app';

class _PolicyServer implements HttpClientAdapter {
  bool enforced = true;
  int rechecks = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (options.path == '/api/updates/version-policy/android') rechecks++;
    if (!enforced) return ResponseBody.fromString('', 204);
    return ResponseBody.fromString(
      jsonEncode({
        'message': 'نسخة التطبيق قديمة',
        'details': {
          'code': 'APP_UPDATE_REQUIRED',
          'platform': 'android',
          'minimumVersion': '1.1.25',
          'blockedVersion': '1.1.20',
          'downloadUrl': _link,
        },
      }),
      426,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class _Launcher extends UrlLauncherPlatform {
  String? openedUrl;

  @override
  Null get linkDelegate => null;

  @override
  Future<bool> launchUrl(String url, LaunchOptions options) async {
    openedUrl = url;
    return true;
  }
}

void main() {
  test(
    'required update accepts a private HTTP URL and rejects public HTTP',
    () {
      RequiredClientUpdate? parse(String url) =>
          RequiredClientUpdate.fromDetails({
            'code': 'APP_UPDATE_REQUIRED',
            'platform': 'android',
            'minimumVersion': '1.1.25',
            'downloadUrl': url,
          });
      const url = 'http://172.17.100.218:9999/';
      expect(parse(url)?.downloadUrl.toString(), url);
      expect(parse('http://172.32.100.218:9999/'), isNull);
      expect(parse('http://example.test/'), isNull);
      expect(parse('http://name:pass@172.17.100.218:9999/'), isNull);
    },
  );

  testWidgets('426 shows the update link and recheck unlocks after rollback', (
    tester,
  ) async {
    PackageInfo.setMockInitialValues(
      appName: 'iSmart',
      packageName: 'test.ismart',
      version: '1.1.20',
      buildNumber: '1',
      buildSignature: '',
    );
    final version = await ClientVersion.current;
    expect(version.version, '1.1.20');
    final launcher = _Launcher();
    final previousLauncher = UrlLauncherPlatform.instance;
    UrlLauncherPlatform.instance = launcher;
    addTearDown(() {
      UrlLauncherPlatform.instance = previousLauncher;
    });
    final locale = ValueNotifier(const Locale('ar'));
    addTearDown(locale.dispose);

    final server = _PolicyServer();
    late final ProviderContainer container;
    final api = ApiClient(
      baseUrl: _server,
      onUpdateRequired: (update) {
        final current = container.read(requiredClientUpdateProvider.notifier);
        current.state = (server: _server, update: update);
      },
    );
    api.dio.httpClientAdapter = server;
    container = ProviderContainer(
      overrides: [apiClientProvider.overrideWithValue(api)],
    );
    addTearDown(container.dispose);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: ValueListenableBuilder(
          valueListenable: locale,
          builder: (context, language, child) => MaterialApp(
            locale: language,
            supportedLocales: const [Locale('ar'), Locale('en')],
            localizationsDelegates: GlobalMaterialLocalizations.delegates,
            home: child,
          ),
          child: Consumer(
            builder: (context, ref, _) {
              final notice = ref.watch(requiredClientUpdateProvider);
              return notice == null
                  ? const Scaffold(body: Text('Chat available'))
                  : RequiredUpdateScreen(update: notice.update);
            },
          ),
        ),
      ),
    );
    expect(find.text('Chat available'), findsOneWidget);

    await tester.runAsync(() async {
      await expectLater(
        api.dio.get<void>(
          '/api/chat/conversations',
          options: Options(extra: {'skipErrorLog': true}),
        ),
        throwsA(isA<DioException>()),
      );
    });
    await tester.pumpAndSettle();
    expect(find.text('التحديث مطلوب'), findsOneWidget);
    expect(find.textContaining('الإصدار البديل 1.1.25'), findsOneWidget);
    expect(find.text('Chat available'), findsNothing);

    await tester.tap(find.text('فتح رابط التحديث'));
    await tester.pumpAndSettle();
    expect(launcher.openedUrl, _link);

    await tester.tap(find.text('إعادة التحقق'));
    await tester.pumpAndSettle();
    locale.value = const Locale('en');
    await tester.pumpAndSettle();
    expect(server.rechecks, 1);
    expect(find.text('An update is still required.'), findsOneWidget);
    expect(find.text('Update required'), findsOneWidget);

    server.enforced = false;
    await tester.tap(find.text('Check again'));
    await tester.pumpAndSettle();
    expect(server.rechecks, 2);
    expect(find.text('Chat available'), findsOneWidget);
  });
}
