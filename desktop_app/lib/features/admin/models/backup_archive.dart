class BackupArchive {
  const BackupArchive({
    required this.name,
    required this.size,
    required this.createdAt,
  });

  final String name;
  final int size;
  final DateTime createdAt;

  factory BackupArchive.fromJson(Map<String, dynamic> json) {
    return BackupArchive(
      name: json['name']?.toString() ?? '',
      size: json['size'] is int
          ? json['size'] as int
          : int.tryParse(json['size']?.toString() ?? '') ?? 0,
      createdAt:
          DateTime.tryParse(json['createdAt']?.toString() ?? '') ??
          DateTime.fromMillisecondsSinceEpoch(0),
    );
  }
}

class BackupJob {
  const BackupJob({
    required this.id,
    required this.status,
    required this.localSchedule,
    this.archiveName,
    this.failure,
  });

  final String id;
  final String status;
  final String localSchedule;
  final String? archiveName;
  final String? failure;

  bool get pending => status == 'scheduled' || status == 'running';

  factory BackupJob.fromJson(Map<String, dynamic> json) => BackupJob(
    id: json['id'] as String,
    status: json['status'] as String,
    localSchedule: json['localSchedule'] as String,
    archiveName: json['archiveName'] as String?,
    failure: json['failure'] as String?,
  );
}
