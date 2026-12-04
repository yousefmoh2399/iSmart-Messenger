class AppServerDefaults {
  const AppServerDefaults({
    required this.desktopBaseUrl,
    required this.mobileBaseUrl,
    this.allowAndroidSelfDeletion = true,
  });

  final String? desktopBaseUrl;
  final String? mobileBaseUrl;
  final bool allowAndroidSelfDeletion;

  factory AppServerDefaults.fromJson(Map<String, dynamic> json) {
    return AppServerDefaults(
      desktopBaseUrl: json['desktopBaseUrl']?.toString(),
      mobileBaseUrl: json['mobileBaseUrl']?.toString(),
      allowAndroidSelfDeletion: json['allowAndroidSelfDeletion'] != false,
    );
  }
}
