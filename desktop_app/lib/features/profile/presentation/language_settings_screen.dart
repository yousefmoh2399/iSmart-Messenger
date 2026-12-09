import 'package:flutter/material.dart';
import 'package:desktop_app/core/localization/app_text.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/settings/app_language_controller.dart';

class LanguageSettingsScreen extends ConsumerWidget {
  const LanguageSettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final language =
        ref.watch(appLanguageControllerProvider).valueOrNull ?? 'ar';
    return Scaffold(
      appBar: AppBar(title: const AppText('اللغة / Language')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(24),
            children: [
              const AppText(
                'اختر لغة التطبيق / Choose your app language',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              const AppText(
                'سيتم حفظ اختيارك وتطبيق اتجاه العرض المناسب. / Your choice is saved and the matching layout direction is applied.',
              ),
              const SizedBox(height: 20),
              _LanguageOption(
                title: 'العربية',
                subtitle: 'Arabic · RTL',
                selected: language == 'ar',
                onTap: () => ref
                    .read(appLanguageControllerProvider.notifier)
                    .setLanguage('ar'),
              ),
              const SizedBox(height: 12),
              _LanguageOption(
                title: 'English',
                subtitle: 'English · LTR',
                selected: language == 'en',
                onTap: () => ref
                    .read(appLanguageControllerProvider.notifier)
                    .setLanguage('en'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LanguageOption extends StatelessWidget {
  const _LanguageOption({
    required this.title,
    required this.subtitle,
    required this.selected,
    required this.onTap,
  });

  final String title;
  final String subtitle;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
    child: ListTile(
      onTap: onTap,
      title: AppText(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      subtitle: AppText(subtitle),
      trailing: Icon(
        selected ? Icons.radio_button_checked : Icons.radio_button_off,
        color: selected ? Theme.of(context).colorScheme.primary : null,
      ),
    ),
  );
}
