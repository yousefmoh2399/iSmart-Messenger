import 'package:flutter/foundation.dart';
import 'package:package_info_plus/package_info_plus.dart';
import '../../shared/services/web_platform_bridge.dart' as web_bridge;

class ClientVersion {
  const ClientVersion(this.platform, this.version);

  final String platform;
  final String? version;

  static final Future<ClientVersion> current = _read();

  static Future<ClientVersion> _read() async {
    if (kIsWeb && web_bridge.isElectron()) {
      try {
        final info = await web_bridge.getElectronDeviceInfo().timeout(
          const Duration(seconds: 2),
        );
        final value = info['appVersion']?.toString().trim();
        return ClientVersion(
          'windows',
          value == null || value.isEmpty ? null : value,
        );
      } catch (_) {
        return const ClientVersion('windows', null);
      }
    }
    final platform = kIsWeb ? 'web' : defaultTargetPlatform.name;
    try {
      final value = (await PackageInfo.fromPlatform()).version.trim();
      return ClientVersion(platform, value.isEmpty ? null : value);
    } catch (_) {
      return ClientVersion(platform, null);
    }
  }

  Map<String, String> get headers => {
    'x-device-platform': platform,
    if (version != null) 'x-app-version': version!,
  };
}

class RequiredClientUpdate {
  const RequiredClientUpdate(
    this.platform,
    this.minimumVersion,
    this.downloadUrl, {
    this.blockedVersion,
  });

  final String platform;
  final String minimumVersion;
  final Uri downloadUrl;
  final String? blockedVersion;

  static RequiredClientUpdate? fromErrorBody(Object? value, {String? server}) {
    if (value is! Map) return null;
    return fromDetails(value['details'], server: server);
  }

  static RequiredClientUpdate? fromDetails(Object? value, {String? server}) {
    if (value is! Map || value['code'] != 'APP_UPDATE_REQUIRED') return null;
    final platform = value['platform'];
    final minimum = value['minimumVersion'];
    final target = value['downloadUrl']?.toString() ?? '';
    final hostedInstaller =
        platform == 'windows' &&
        RegExp(
          r'^/api/updates/version-policy/windows/download/[a-fA-F0-9]{24}$',
        ).hasMatch(target);
    final link = hostedInstaller
        ? (server == null ? null : Uri.tryParse(server)?.resolve(target))
        : Uri.tryParse(target);
    if (platform is! String ||
        !const {'windows', 'android', 'ios'}.contains(platform) ||
        minimum is! String ||
        minimum.isEmpty ||
        link == null ||
        !(isAllowedUpdateLink(link) ||
            (hostedInstaller &&
                link.scheme == 'http' &&
                link.host.isNotEmpty &&
                link.userInfo.isEmpty))) {
      return null;
    }
    final blocked = value['blockedVersion'];
    return RequiredClientUpdate(
      platform,
      minimum,
      link,
      blockedVersion: blocked is String ? blocked : null,
    );
  }
}

bool isAllowedUpdateLink(Uri url) {
  if (url.host.isEmpty || url.userInfo.isNotEmpty) return false;
  if (url.scheme == 'https') return true;
  if (url.scheme != 'http') return false;

  final host = url.host;
  if (!RegExp(r'^(0|[1-9]\d{0,2})(\.(0|[1-9]\d{0,2})){3}$').hasMatch(host)) {
    return false;
  }
  final octets = host.split('.').map(int.parse).toList();
  if (octets.any((octet) => octet > 255)) return false;
  final first = octets[0];
  final second = octets[1];
  return first == 10 ||
      (first == 172 && second >= 16 && second <= 31) ||
      (first == 192 && second == 168);
}

bool hasSameServer(Uri target, String baseUrl) {
  final server = Uri.tryParse(baseUrl);
  return server != null &&
      target.scheme == server.scheme &&
      target.host == server.host &&
      target.port == server.port &&
      target.userInfo.isEmpty;
}
