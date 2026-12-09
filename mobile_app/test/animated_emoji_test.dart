import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mobile_app/shared/emoji/animated_emoji.dart';
import 'package:mobile_app/shared/emoji/emoji_text.dart';
import 'package:mobile_app/shared/emoji/noto_emoji_cache.dart';

void main() {
  group('jumboEmojiClusters', () {
    test('accepts 1–3 emoji, including joined, toned and flag emoji', () {
      expect(jumboEmojiClusters('🔥'), ['🔥']);
      expect(jumboEmojiClusters(' ❤️ '), ['❤️']);
      expect(jumboEmojiClusters('👍🏻😂'), ['👍🏻', '😂']);
      expect(jumboEmojiClusters('👨‍💻 🇪🇬 1️⃣'), ['👨‍💻', '🇪🇬', '1️⃣']);
    });

    test('rejects text, digits and more than three emoji', () {
      expect(jumboEmojiClusters('ok 👍'), isNull);
      expect(jumboEmojiClusters('تمام🔥'), isNull);
      expect(jumboEmojiClusters('123'), isNull);
      expect(jumboEmojiClusters('#'), isNull);
      expect(jumboEmojiClusters('🔥🔥🔥🔥'), isNull);
      expect(jumboEmojiClusters('   '), isNull);
    });
  });

  test('notoEmojiCode drops the presentation selector', () {
    expect(notoEmojiCode('🔥'), '1f525');
    expect(notoEmojiCode('❤️'), '2764');
    expect(notoEmojiCode('👍🏻'), '1f44d_1f3fb');
    expect(notoEmojiCode('👨‍💻'), '1f468_200d_1f4bb');
  });

  test('Noto cache downloads once, remembers missing emoji', () async {
    final dir = await Directory.systemTemp.createTemp('noto_test');
    addTearDown(() => dir.delete(recursive: true));
    final requests = <String>[];
    final cache = NotoEmojiCache.instance
      ..directoryOverride = dir
      ..client = MockClient((request) async {
        requests.add(request.url.path);
        return request.url.path.contains('1f600')
            ? http.Response('{"v":"5.8.1"}', 200)
            : http.Response('not found', 404);
      });

    expect(await cache.load('😀'), isNotNull);
    expect(await cache.load('😀'), isNotNull);
    expect(await cache.load('🇪🇬'), isNull);
    expect(await cache.load('🇪🇬'), isNull);
    expect(requests, [
      '/s/e/notoemoji/latest/1f600/lottie.json',
      '/s/e/notoemoji/latest/1f1ea_1f1ec/lottie.json',
    ]);
    expect(File('${dir.path}/noto_emoji/1f600.json').existsSync(), isTrue);
    expect(File('${dir.path}/noto_emoji/1f1ea_1f1ec.missing').existsSync(), isTrue);
  });

  test('only reactions the user just added animate, once', () {
    RecentReactions.markAdded('m1', '❤️');
    expect(RecentReactions.consume('m1', '❤'), isTrue);
    expect(RecentReactions.consume('m1', '❤️'), isFalse);
    expect(RecentReactions.consume('m2', '👍'), isFalse);
  });

  testWidgets('a bundled emoji renders without the network', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(child: JumboEmojiMessage(emojis: ['🔥'], download: false)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(AnimatedEmoji), findsOneWidget);
    expect(tester.getSize(find.byType(AnimatedEmoji)), const Size(112, 112));
    expect(tester.takeException(), isNull);
  });

  testWidgets('tapping a big emoji bursts and cleans up after itself', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Center(child: JumboEmojiMessage(emojis: ['🔥'], download: false)),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byType(AnimatedEmoji));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(EmojiBurst), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.byType(EmojiBurst), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
