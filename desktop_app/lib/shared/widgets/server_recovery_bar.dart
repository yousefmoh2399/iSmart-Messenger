import 'package:flutter/material.dart';
import 'package:desktop_app/core/localization/app_strings.dart';
import 'package:desktop_app/core/localization/app_text.dart';

class ServerConnectionWorkspace extends StatelessWidget {
  const ServerConnectionWorkspace({
    super.key,
    required this.recoveryBar,
    required this.child,
  });

  final Widget? recoveryBar;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        recoveryBar ?? const SizedBox.shrink(),
        Expanded(child: child),
      ],
    );
  }
}

class ServerRecoveryBar extends StatelessWidget {
  const ServerRecoveryBar({
    super.key,
    required this.message,
    required this.isCollapsed,
    required this.onRetry,
    required this.onChangeServer,
    required this.onToggleCollapsed,
  });

  final String message;
  final bool isCollapsed;
  final VoidCallback onRetry;
  final VoidCallback onChangeServer;
  final VoidCallback onToggleCollapsed;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Material(
      color: colors.errorContainer,
      child: SafeArea(
        bottom: false,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
          child: isCollapsed
              ? Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: TextButton.icon(
                    onPressed: onToggleCollapsed,
                    icon: const Icon(Icons.cloud_off_outlined, size: 18),
                    label: const AppText('السيرفر غير متصل · خيارات الاتصال'),
                    style: TextButton.styleFrom(
                      foregroundColor: colors.onErrorContainer,
                    ),
                  ),
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final label = Row(
                      children: [
                        Icon(
                          Icons.cloud_off_outlined,
                          color: colors.onErrorContainer,
                          size: 20,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Tooltip(
                            message: message,
                            excludeFromSemantics: true,
                            child: AppText(
                              message,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(color: colors.onErrorContainer),
                            ),
                          ),
                        ),
                      ],
                    );
                    final controls = Wrap(
                      crossAxisAlignment: WrapCrossAlignment.center,
                      spacing: 4,
                      children: [
                        TextButton(
                          onPressed: onChangeServer,
                          child: const AppText('تغيير الرابط'),
                        ),
                        FilledButton.tonal(
                          onPressed: onRetry,
                          child: const AppText('إعادة الاتصال'),
                        ),
                        IconButton(
                          tooltip: AppStrings.current('طي خيارات الاتصال'),
                          onPressed: onToggleCollapsed,
                          icon: const Icon(Icons.expand_less_rounded),
                        ),
                      ],
                    );
                    if (constraints.maxWidth < 640) {
                      return Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [label, controls],
                      );
                    }
                    return Row(
                      children: [
                        Expanded(child: label),
                        const SizedBox(width: 8),
                        controls,
                      ],
                    );
                  },
                ),
        ),
      ),
    );
  }
}
