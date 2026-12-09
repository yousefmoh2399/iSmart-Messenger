import 'dart:convert';
import 'dart:typed_data';

import 'package:desktop_app/features/chat/data/chat_repository.dart';
import 'package:desktop_app/features/chat/models/chat_models.dart';
import 'package:desktop_app/features/chat/presentation/widgets/authenticated_attachment_image.dart';
import 'package:desktop_app/shared/providers/providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _PreviewRepository implements ChatRepository {
  @override
  Future<Uint8List> fetchAttachmentPreviewBytes(ChatMessage message) async {
    return base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMB/az9l1sAAAAASUVORK5CYII=',
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets('inline images use a bounded decode and fullscreen keeps detail', (
    tester,
  ) async {
    final repository = _PreviewRepository();
    final message = ChatMessage.fromJson({
      'id': 'preview-image',
      'conversationId': 'preview-chat',
      'messageType': 'image',
      'fileUrl': '/image.png',
      'fileName': 'image.png',
    });

    Future<ImageProvider<Object>> imageProviderFor(bool isFullScreen) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [chatRepositoryProvider.overrideWithValue(repository)],
          child: MaterialApp(
            home: AuthenticatedAttachmentImage(
              message: message,
              width: 260,
              isFullScreen: isFullScreen,
            ),
          ),
        ),
      );
      await tester.pump();
      return tester.widget<Image>(find.byType(Image)).image;
    }

    final inline = await imageProviderFor(false);
    expect(inline, isA<ResizeImage>());
    expect((inline as ResizeImage).policy, ResizeImagePolicy.fit);
    expect(inline.width, lessThanOrEqualTo(800));
    expect(await imageProviderFor(true), isA<MemoryImage>());
  });
}
