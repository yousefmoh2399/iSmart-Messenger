import 'package:flutter/material.dart';
import 'package:desktop_app/core/localization/app_text.dart';

SnackBar buildDownloadActionSnackBar({
  required Widget content,
  required String actionLabel,
  required VoidCallback onAction,
  Duration duration = const Duration(seconds: 4),
}) {
  return SnackBar(
    content: Row(
      children: [
        Expanded(child: content),
        const SizedBox(width: 4),
        TextButton(
          style: TextButton.styleFrom(
            foregroundColor: const Color(0xFF007AFF),
            padding: const EdgeInsets.symmetric(horizontal: 8),
            minimumSize: const Size(0, 48),
            tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          ),
          onPressed: onAction,
          child: AppText(actionLabel, maxLines: 1),
        ),
      ],
    ),
    duration: duration,
  );
}
