import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

final appLanguageControllerProvider =
    AsyncNotifierProvider<AppLanguageController, String>(
  AppLanguageController.new,
);

class AppLanguageController extends AsyncNotifier<String> {
  static const _preferenceKey = 'app_language_code';

  @override
  Future<String> build() async {
    final preferences = await SharedPreferences.getInstance();
    final saved = preferences.getString(_preferenceKey);
    return saved == 'en' ? 'en' : 'ar';
  }

  Future<void> setLanguage(String languageCode) async {
    if (languageCode != 'ar' && languageCode != 'en') return;
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_preferenceKey, languageCode);
    state = AsyncData(languageCode);
  }
}
