import 'package:shared_preferences/shared_preferences.dart';
import '../../shared/services/web_platform_bridge.dart' as web_bridge;
import 'app_config.dart';

class ApiBaseUrlStore {
  static const _apiBaseUrlKey = 'desktop_api_base_url_v2';
  static const _apiBaseUrlOverrideKey = 'desktop_api_base_url_override_v1';
  static const _adminDefaultBaseUrlKey =
      'desktop_api_base_url_admin_default_v1';
  static const _localHosts = {'localhost', '127.0.0.1', '10.0.2.2'};

  Future<String> load() async {
    final prefs = await SharedPreferences.getInstance();
    final desktopOverride = await _loadDesktopOverride();
    if (desktopOverride != null) return desktopOverride;
    final savedValue = prefs.getString(_apiBaseUrlKey);
    final adminDefault = prefs.getString(_adminDefaultBaseUrlKey);
    final overrideFlag = prefs.getBool(_apiBaseUrlOverrideKey);
    final hasSavedValue = savedValue != null && savedValue.trim().isNotEmpty;
    final isOverride = overrideFlag ?? hasSavedValue;
    final normalized = normalize(savedValue);
    final normalizedAdmin = normalize(adminDefault);

    if (overrideFlag == true && normalized != null) return normalized;
    if (_shouldFallbackToDefault(normalized) ||
        _shouldDiscardLegacyHostedValue(normalized)) {
      await prefs.remove(_apiBaseUrlKey);
      await prefs.remove(_apiBaseUrlOverrideKey);
      if (!_shouldFallbackToDefault(normalizedAdmin) &&
          !_shouldDiscardLegacyHostedValue(normalizedAdmin) &&
          normalizedAdmin != null) {
        return normalizedAdmin;
      }
      return AppConfig.defaultApiBaseUrl;
    }
    if (isOverride) {
      return normalized ?? AppConfig.defaultApiBaseUrl;
    }
    if (normalizedAdmin != null &&
        !_shouldFallbackToDefault(normalizedAdmin) &&
        !_shouldDiscardLegacyHostedValue(normalizedAdmin)) {
      return normalizedAdmin;
    }
    return normalized ?? AppConfig.defaultApiBaseUrl;
  }

  Future<void> save(String value) async {
    final normalized = normalize(value);
    if (normalized == null) throw ArgumentError('Invalid server address');
    if (web_bridge.isElectron()) {
      if (!await web_bridge.secureStoreSet(_apiBaseUrlKey, normalized)) {
        throw StateError('Could not save the desktop server address');
      }
      return;
    }
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_apiBaseUrlKey, normalized) ||
        !await prefs.setBool(_apiBaseUrlOverrideKey, true)) {
      throw StateError('Could not save the server address');
    }
  }

  Future<String?> _loadDesktopOverride() async => web_bridge.isElectron()
      ? normalize(await web_bridge.secureStoreGet(_apiBaseUrlKey))
      : null;

  Future<void> saveAdminDefault(String value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _adminDefaultBaseUrlKey,
      normalize(value) ?? AppConfig.defaultApiBaseUrl,
    );
  }

  Future<String> loadDefault() async {
    final prefs = await SharedPreferences.getInstance();
    final adminDefault = normalize(prefs.getString(_adminDefaultBaseUrlKey));
    return adminDefault != null &&
            !_shouldFallbackToDefault(adminDefault) &&
            !_shouldDiscardLegacyHostedValue(adminDefault)
        ? adminDefault
        : AppConfig.defaultApiBaseUrl;
  }

  Future<bool> isUserOverrideEnabled() async {
    if (await _loadDesktopOverride() != null) return true;
    final prefs = await SharedPreferences.getInstance();
    final flag = prefs.getBool(_apiBaseUrlOverrideKey);
    if (flag != null) {
      return flag;
    }
    final savedValue = prefs.getString(_apiBaseUrlKey);
    return savedValue != null && savedValue.trim().isNotEmpty;
  }

  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.remove(_apiBaseUrlKey) ||
        !await prefs.remove(_apiBaseUrlOverrideKey) ||
        (web_bridge.isElectron() &&
            !await web_bridge.secureStoreDelete(_apiBaseUrlKey))) {
      throw StateError('Could not reset the server address');
    }
  }

  static String? normalize(String? value) {
    final trimmed = value?.trim() ?? '';
    if (trimmed.isEmpty) return null;
    final withoutTrailingSlash = trimmed.replaceFirst(RegExp(r'/+$'), '');
    final parsed = Uri.tryParse(withoutTrailingSlash);
    if (trimmed.contains(RegExp(r'\s'))) return null;
    final hasProtocol = withoutTrailingSlash.contains('://');
    final uri = hasProtocol ? parsed : Uri.tryParse('http://$withoutTrailingSlash');
    if (uri == null ||
        !const {'http', 'https'}.contains(uri.scheme) ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        (uri.hasPort && (uri.port < 1 || uri.port > 65535))) {
      return null;
    }
    // A bare IP uses the direct API port. Explicit HTTP(S) URLs may point
    // to reverse proxies on the standard port.
    return !hasProtocol && !uri.hasPort && _shouldUseDirectIpPort(uri.host)
        ? uri.replace(port: AppConfig.defaultDirectIpPort).toString()
        : uri.toString();
  }

  static bool _shouldFallbackToDefault(String? savedValue) {
    if (savedValue == null) {
      return false;
    }

    final savedUri = Uri.tryParse(savedValue);
    final defaultUri = Uri.tryParse(AppConfig.defaultApiBaseUrl);
    if (savedUri == null || defaultUri == null) {
      return false;
    }

    final savedHost = savedUri.host.toLowerCase();
    final defaultHost = defaultUri.host.toLowerCase();
    final defaultIsLocal = _localHosts.contains(defaultHost);
    return _localHosts.contains(savedHost) && !defaultIsLocal;
  }

  static bool _shouldUseDirectIpPort(String host) {
    final lowerHost = host.toLowerCase();
    if (_localHosts.contains(lowerHost)) {
      return true;
    }
    final parts = lowerHost.split('.');
    if (parts.length != 4) {
      return false;
    }
    return parts.every((part) {
      final value = int.tryParse(part);
      return value != null && value >= 0 && value <= 255;
    });
  }

  static bool _shouldDiscardLegacyHostedValue(String? savedValue) {
    if (savedValue == null) {
      return false;
    }
    final savedUri = Uri.tryParse(savedValue);
    final legacyUri = Uri.tryParse(AppConfig.legacyHostedApiBaseUrl);
    final defaultUri = Uri.tryParse(AppConfig.defaultApiBaseUrl);
    if (savedUri == null || legacyUri == null || defaultUri == null) {
      return false;
    }
    final savedHost = savedUri.host.toLowerCase();
    final legacyHost = legacyUri.host.toLowerCase();
    final defaultHost = defaultUri.host.toLowerCase();
    return savedHost == legacyHost && defaultHost != legacyHost;
  }
}
