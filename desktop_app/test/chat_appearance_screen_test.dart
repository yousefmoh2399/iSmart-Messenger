import 'package:desktop_app/features/auth/presentation/auth_controller.dart';
import 'package:desktop_app/features/chat/presentation/chat_appearance_screen.dart';
import 'package:desktop_app/shared/providers/providers.dart';
import 'package:desktop_app/shared/widgets/desktop_workspace_sidebar.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

class _AuthController extends AuthController {
  @override
  AuthState build() => const AuthState(status: AuthStatus.unauthenticated);
}

class _ThemeModeController extends ThemeModeController {
  @override
  Future<ThemeMode> build() async => ThemeMode.light;
}

void main() {
  for (final width in [900.0, 1200.0]) {
    testWidgets(
      'studio opens without a navigation sidebar at ${width.toInt()} px',
      (tester) async {
        tester.view.physicalSize = Size(width, 820);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              authControllerProvider.overrideWith(_AuthController.new),
              themeModeControllerProvider.overrideWith(
                _ThemeModeController.new,
              ),
            ],
            child: MaterialApp(
              home: Scaffold(
                body: Builder(
                  builder: (context) => TextButton(
                    onPressed: () => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (_) => const ChatAppearanceScreen(),
                      ),
                    ),
                    child: const Text('Open appearance studio'),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open appearance studio'));
        await tester.pumpAndSettle();

        expect(find.byType(ChatAppearanceScreen), findsOneWidget);
        expect(find.byType(DesktopWorkspaceSidebar), findsNothing);

        await tester.tap(find.byIcon(Icons.arrow_back_rounded));
        await tester.pumpAndSettle();
        expect(find.text('Open appearance studio'), findsOneWidget);
      },
    );
  }
}
