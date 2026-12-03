import 'package:flutter/material.dart';
import 'package:mobile_app/core/localization/app_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../shared/providers/providers.dart';
import '../presentation/chat_realtime_controller.dart';

class ChatConnectionBanner extends ConsumerWidget {
  const ChatConnectionBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(
      chatRealtimeControllerProvider.select((state) => state.status),
    );
    if (status == ChatConnectionStatus.connected)
      return const SizedBox.shrink();
    final colors = Theme.of(context).colorScheme;
    final offline = status == ChatConnectionStatus.disconnected;
    final label = switch (status) {
      ChatConnectionStatus.connecting => 'جارٍ الاتصال بالشات',
      ChatConnectionStatus.reconnecting => 'جارٍ إعادة الاتصال',
      ChatConnectionStatus.disconnected => 'الاتصال بالشات متوقف',
      ChatConnectionStatus.connected => '',
    };
    final ink = offline ? colors.onErrorContainer : colors.onSecondaryContainer;
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 2),
      child: Material(
        color: offline ? colors.errorContainer : colors.secondaryContainer,
        borderRadius: BorderRadius.circular(12),
        child: Padding(
          padding: const EdgeInsetsDirectional.only(start: 12, end: 4),
          child: Row(
            children: [
              Icon(
                offline ? Icons.cloud_off_outlined : Icons.sync_rounded,
                size: 18,
                color: ink,
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Semantics(
                  liveRegion: true,
                  child: AppText(
                    label,
                    style: Theme.of(
                      context,
                    ).textTheme.labelLarge?.copyWith(color: ink),
                  ),
                ),
              ),
              if (offline || status == ChatConnectionStatus.reconnecting)
                TextButton(
                  onPressed: () => ref.invalidate(chatSocketConnectionProvider),
                  style: TextButton.styleFrom(foregroundColor: ink),
                  child: const AppText('إعادة المحاولة'),
                )
              else
                const SizedBox(height: 40),
            ],
          ),
        ),
      ),
    );
  }
}
