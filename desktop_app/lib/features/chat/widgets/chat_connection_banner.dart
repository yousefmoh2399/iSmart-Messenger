import 'package:flutter/material.dart';
import 'package:desktop_app/core/localization/app_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/providers/providers.dart';
import '../presentation/chat_realtime_controller.dart';

class ChatConnectionBanner extends ConsumerWidget {
  const ChatConnectionBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(chatRealtimeControllerProvider.select((state) => state.status));
    if (status == ChatConnectionStatus.connected) return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final offline = status == ChatConnectionStatus.disconnected;
    final label = switch (status) {
      ChatConnectionStatus.connecting => 'جارٍ الاتصال بالشات',
      ChatConnectionStatus.reconnecting => 'جارٍ إعادة الاتصال',
      ChatConnectionStatus.disconnected => 'الاتصال بالشات متوقف',
      ChatConnectionStatus.connected => '',
    };
    return Material(
      color: offline ? colors.errorContainer : colors.surfaceContainerHighest,
      child: Padding(
        padding: const EdgeInsetsDirectional.only(start: 16, end: 8),
        child: Row(children: [
          Icon(offline ? Icons.cloud_off_outlined : Icons.sync, size: 18),
          const SizedBox(width: 8),
          Expanded(child: AppText(label, style: Theme.of(context).textTheme.labelLarge)),
          if (offline || status == ChatConnectionStatus.reconnecting)
            TextButton(
              onPressed: () => ref.invalidate(chatSocketConnectionProvider),
              child: const AppText('إعادة الاتصال'),
            )
          else
            const SizedBox(height: 40),
        ]),
      ),
    );
  }
}
