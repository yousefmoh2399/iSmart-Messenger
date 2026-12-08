class AppConfig {
  static const fallbackAppVersion = '1.1.24';
  static const legacyHostedApiBaseUrl = 'http://172.17.100.253:5000';
  static const defaultDirectIpPort = int.fromEnvironment(
    'API_DEFAULT_PORT',
    defaultValue: 5000,
  );

  /// Build-time default. Pass `--dart-define=API_BASE_URL=same-origin` for the
  /// admin panel hosted by the backend at `/admin/`: the app then talks to the
  /// server it was loaded from, whatever its IP or port.
  static const _compiledApiBaseUrl = String.fromEnvironment(
    'API_BASE_URL',
    defaultValue: 'http://172.17.100.253:5000',
  );

  static bool get isSameOriginBuild => _compiledApiBaseUrl == 'same-origin';

  static String get defaultApiBaseUrl =>
      isSameOriginBuild ? Uri.base.origin : _compiledApiBaseUrl;
}
