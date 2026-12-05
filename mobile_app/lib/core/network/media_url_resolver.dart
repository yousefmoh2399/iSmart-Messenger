import '../config/app_config.dart';

String _runtimeMediaBaseUrl = AppConfig.defaultApiBaseUrl;

void setMediaBaseUrl(String? baseUrl) {
  final normalized = _normalizeBaseUrl(baseUrl) ?? AppConfig.defaultApiBaseUrl;
  _runtimeMediaBaseUrl = normalized;
}

String get currentMediaBaseUrl => _runtimeMediaBaseUrl;

String? resolveMediaUrl(String? rawUrl) {
  if (rawUrl == null) return null;
  final value = rawUrl.trim();
  if (value.isEmpty) return null;

  final baseUri = Uri.parse(_runtimeMediaBaseUrl);
  final rawUri = Uri.tryParse(value);
  if (rawUri == null) return value;

  if (!rawUri.hasScheme) {
    final normalizedPath = rawUri.path.startsWith('/')
        ? rawUri.path
        : '/${rawUri.path}';
    return baseUri
        .replace(
          path: normalizedPath,
          query: rawUri.hasQuery ? rawUri.query : null,
          fragment: rawUri.hasFragment ? rawUri.fragment : null,
        )
        .toString();
  }

  const localHosts = {'localhost', '127.0.0.1', '10.0.2.2'};
  if (localHosts.contains(rawUri.host)) {
    return baseUri
        .replace(
          path: rawUri.path,
          query: rawUri.hasQuery ? rawUri.query : null,
        )
        .toString();
  }

  final path = rawUri.path.trim();
  final shouldForceCurrentServer =
      path.startsWith('/api/') || path.startsWith('/uploads/');
  if (shouldForceCurrentServer && _hostsDiffer(baseUri, rawUri)) {
    return baseUri
        .replace(path: path, query: rawUri.hasQuery ? rawUri.query : null)
        .toString();
  }

  return value;
}

bool _hostsDiffer(Uri left, Uri right) {
  return left.scheme != right.scheme ||
      left.host != right.host ||
      left.port != right.port;
}

String? _normalizeBaseUrl(String? value) {
  final trimmed = value?.trim() ?? '';
  if (trimmed.isEmpty) {
    return null;
  }
  final sanitized = trimmed.replaceFirst(RegExp(r'/+$'), '');
  final parsed = Uri.tryParse(sanitized);
  if (parsed != null && parsed.hasScheme && parsed.host.isNotEmpty) {
    return sanitized;
  }
  return null;
}
