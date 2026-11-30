import 'package:flutter/foundation.dart';
import 'dart:async';
import 'dart:math';
import 'package:dio/dio.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../core/config/app_config.dart';
import '../../features/admin/data/update_management_repository.dart';
import '../../features/admin/models/update_management_models.dart';
import '../../features/admin/models/system_monitor_models.dart' show compareAppVersions;
import '../models/app_user.dart';
import 'desktop_update_state.dart';
import 'desktop_update_state_store_web.dart';
import 'web_platform_bridge.dart' as web_bridge;

class DesktopUpdateEvent {
  const DesktopUpdateEvent({
    required this.type,
    this.taskId,
    this.status,
    this.message = '',
    this.progress,
    this.version,
  });

  final String type;
  final String? taskId;
  final String? status;
  final String message;
  final int? progress;
  final String? version;

  factory DesktopUpdateEvent.status({
    required String taskId,
    required String status,
    required String message,
    required int progress,
  }) {
    return DesktopUpdateEvent(
      type: 'status',
      taskId: taskId,
      status: status,
      message: message,
      progress: progress,
    );
  }

  factory DesktopUpdateEvent.completed({
    required String taskId,
    required String message,
  }) {
    return DesktopUpdateEvent(
      type: 'completed',
      taskId: taskId,
      message: message,
      progress: 100,
    );
  }

  factory DesktopUpdateEvent.failed({
    required String taskId,
    required String message,
  }) {
    return DesktopUpdateEvent(
      type: 'failed',
      taskId: taskId,
      message: message,
      progress: 100,
    );
  }

  factory DesktopUpdateEvent.readyToRestart({
    required String taskId,
    required String message,
    String? version,
  }) {
    return DesktopUpdateEvent(
      type: 'ready_to_restart',
      taskId: taskId,
      message: message,
      progress: 100,
      version: version,
    );
  }

  factory DesktopUpdateEvent.heartbeatError(String message) {
    return DesktopUpdateEvent(type: 'heartbeat_error', message: message);
  }

  factory DesktopUpdateEvent.updateAvailable({
    required String version,
    required String message,
    String? taskId,
  }) {
    return DesktopUpdateEvent(
      type: 'update_available',
      taskId: taskId,
      status: 'available',
      message: message,
      progress: 0,
      version: version,
    );
  }
}

class DesktopUpdateAgent {
  DesktopUpdateAgent(this._repository, this._stateStore);

  static const _deviceUidKey = 'desktop_update_device_uid';
  static const _progressReportStepPercent = 5;

  final UpdateManagementRepository _repository;
  final DesktopUpdateStateStore _stateStore;
  final StreamController<DesktopUpdateEvent> _eventsController =
      StreamController<DesktopUpdateEvent>.broadcast();

  bool _disposed = false;
  bool _isHeartbeatRunning = false;
  bool _isTaskRunning = false;
  String _connectionStatus = 'online';
  AppUser? _currentUser;
  String? _deviceUid;
  DeviceHeartbeatResponse? _lastHeartbeatResponse;
  Future<DeviceHeartbeatResponse?>? _activeHeartbeatFuture;
  int _heartbeatGeneration = 0;
  int _lastProgressReported = -1;
  String? _lastReportedStatus;
  String? _lastNotifiedAvailableVersion;
  String? _lastNotifiedDownloadedVersion;

  final ValueNotifier<bool> hasPreparedUpdateNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<bool> hasUpdateAvailableNotifier = ValueNotifier<bool>(false);
  final ValueNotifier<double?> downloadProgressNotifier = ValueNotifier<double?>(null);
  final ValueNotifier<String?> statusMessageNotifier = ValueNotifier<String?>(null);

  Stream<DesktopUpdateEvent> get events => _eventsController.stream;
  DeviceHeartbeatResponse? get lastHeartbeatResponse => _lastHeartbeatResponse;
  String? get deviceUid => _deviceUid;
  AppUser? get currentUser => _currentUser;

  /// Deterministic per-device spread (3..45s) for automatic background update
  /// downloads so dozens of PCs in one branch do not saturate the VPN at once.
  @visibleForTesting
  static Duration computeAutoUpdateStagger(
    String deviceUid, {
    int? jitterSecondsOverride,
  }) {
    final hash = deviceUid.codeUnits.fold<int>(
      17,
      (acc, code) => ((acc * 31) + code) & 0x7fffffff,
    );
    final baseSeconds = 3 + (hash % 38);
    final jitterSeconds = jitterSecondsOverride ?? Random().nextInt(6);
    return Duration(seconds: (baseSeconds + jitterSeconds).clamp(3, 45));
  }

  void attachUser(AppUser user) {
    _currentUser = user;
  }

  void _addEvent(DesktopUpdateEvent event) {
    if (_disposed || _eventsController.isClosed) {
      return;
    }
    _eventsController.add(event);
  }

  Future<void> start(AppUser user) async {
    if (_disposed) {
      return;
    }
    _currentUser = user;
    _deviceUid ??= await _loadOrCreateDeviceUid();

    if (web_bridge.isElectron()) {
      await _reconcilePostRestartState();
      // Register our device and LAN IP once on startup/login without background timers:
      unawaited(_runHeartbeat());
    }
  }

  Future<void> checkNow() async {
    await _runHeartbeat(throwOnError: false);
  }

  Future<DeviceHeartbeatResponse?> checkNowDetailed() async {
    return _runHeartbeat(throwOnError: true);
  }

  void setConnectionStatus(String status) {
    _connectionStatus = status;
  }

  void stop() {
    _isHeartbeatRunning = false;
    _isTaskRunning = false;
    _currentUser = null;
    _heartbeatGeneration++;
    _activeHeartbeatFuture = null;
    _lastHeartbeatResponse = null;
  }

  void dispose() {
    _disposed = true;
    stop();
    _eventsController.close();
    web_bridge.setElectronUpdaterProgressHandler(null);
  }

  Future<DesktopUpdateState> loadState() => _stateStore.load();

  Future<DeviceHeartbeatResponse?> _runHeartbeat({bool throwOnError = false}) async {
    if (_disposed) {
      return _lastHeartbeatResponse;
    }
    if (_activeHeartbeatFuture != null) {
      try {
        return await _activeHeartbeatFuture!;
      } catch (error) {
        if (throwOnError) rethrow;
        return _lastHeartbeatResponse;
      }
    }

    final generation = ++_heartbeatGeneration;
    final future = _doRunHeartbeat(generation).timeout(const Duration(seconds: 25), onTimeout: () {
      if (_heartbeatGeneration == generation) {
        _heartbeatGeneration++;
        _addEvent(DesktopUpdateEvent.heartbeatError('انتهت مهلة فحص التحديثات.'));
      }
      throw TimeoutException('انتهت مهلة فحص التحديثات.');
    });
    _activeHeartbeatFuture = future;
    try {
      final response = await future;
      return response;
    } catch (error) {
      if (throwOnError) rethrow;
      return _lastHeartbeatResponse;
    } finally {
      if (identical(_activeHeartbeatFuture, future)) _activeHeartbeatFuture = null;
    }
  }

  Future<DeviceHeartbeatResponse> _doRunHeartbeat(int generation) async {
    _isHeartbeatRunning = true;
    try {
      final isElectron = web_bridge.isElectron();
      final electronInfo = isElectron ? await web_bridge.getElectronDeviceInfo() : const <String, dynamic>{};
      final appVersion = electronInfo['appVersion']?.toString() ?? AppConfig.fallbackAppVersion;
      _deviceUid ??= await _loadOrCreateDeviceUid();

      String? primaryIp = electronInfo['localIp']?.toString();
      if ((primaryIp == null || primaryIp.trim().isEmpty) &&
          electronInfo['localIps'] is List &&
          (electronInfo['localIps'] as List).isNotEmpty) {
        primaryIp = (electronInfo['localIps'] as List).first?.toString();
      }

      final branchCode = (_currentUser?.branchCode ?? 'main').trim().toLowerCase().isEmpty
          ? 'main'
          : (_currentUser?.branchCode ?? 'main').trim().toLowerCase();

      final response = await _repository.heartbeatDevice(
        deviceUid: _deviceUid!,
        deviceName: electronInfo['hostName']?.toString() ?? (isElectron ? 'Electron App' : 'Web Client'),
        hostName: electronInfo['hostName']?.toString() ?? (isElectron ? 'electron-host' : 'web-browser'),
        localIp: primaryIp,
        branchCode: branchCode,
        channel: 'stable',
        platform: 'desktop_windows',
        appVersion: appVersion,
        osName: isElectron ? 'electron-' + (electronInfo['osName'] ?? 'windows') : 'web',
        osVersion: electronInfo['osVersion']?.toString() ?? 'unknown',
        architecture: electronInfo['architecture']?.toString() ?? 'x64',
        connectionStatus: _connectionStatus,
        autoUpdateEnabled: isElectron,
        silentInstallEnabled: isElectron,
      );
      if (_disposed || generation != _heartbeatGeneration) return response;
      _lastHeartbeatResponse = response;
      final hasPending = response.pendingTasks.isNotEmpty;
      final hasNewer = response.latestRelease != null &&
          compareAppVersions(response.latestRelease!.version, appVersion) > 0;

      if (hasPending || hasNewer) {
        hasUpdateAvailableNotifier.value = true;
        final targetVer = hasPending
            ? response.pendingTasks.first.release.version
            : response.latestRelease!.version;
        if (_lastNotifiedAvailableVersion != targetVer) {
          _lastNotifiedAvailableVersion = targetVer;
          _eventsController.add(
            DesktopUpdateEvent.updateAvailable(
              version: targetVer,
              message: 'يتوفر إصدار جديد (' + targetVer + ') لتطبيق المنظومة.',
              taskId: hasPending ? response.pendingTasks.first.id : null,
            ),
          );
          unawaited(
            web_bridge.showBrowserNotification(
              title: 'تحديث جديد متاح',
              body: 'يتوفر إصدار جديد (' + targetVer + ') لتطبيق المنظومة. انقر للاطلاع عليه.',
            ),
          );
        }
      } else {
        hasUpdateAvailableNotifier.value = false;
        if (!_isTaskRunning) {
          hasPreparedUpdateNotifier.value = false;
          downloadProgressNotifier.value = null;
          statusMessageNotifier.value = null;
        }
        _lastNotifiedAvailableVersion = null;
        _lastNotifiedDownloadedVersion = null;
        try {
          final currentState = await _stateStore.load();
          if (!_isTaskRunning && ['downloaded', 'rolled_back', 'downloading'].contains(currentState.status)) {
            await _stateStore.clear();
          }
        } catch (_) {}
        if (!_isTaskRunning) {
          _eventsController.add(
            const DesktopUpdateEvent(type: 'clear'),
          );
        }
      }

      if (isElectron && !_isTaskRunning) {
        if (response.pendingTasks.isNotEmpty) {
          unawaited(_executePendingTask(response.pendingTasks.first));
        } else if (hasNewer) {
          unawaited(_emitPreparedUpdateStateIfNeeded(response.latestRelease!.version).catchError((_) {}));
        }
      }
      return response;
    } catch (error) {
      if (generation == _heartbeatGeneration) _addEvent(DesktopUpdateEvent.heartbeatError(error.toString()));
      rethrow;
    } finally {
      _isHeartbeatRunning = false;
    }
  }

  Future<void> _executePendingTask(PendingUpdateTask task) async {
    if (_isTaskRunning || _currentUser == null) {
      return;
    }
    _isTaskRunning = true;
    _lastProgressReported = -1;
    _lastReportedStatus = null;

    try {
      final currentVersion = await getCurrentAppVersion();
      final currentState = await _stateStore.load();

      if (_areVersionsEqual(currentVersion, task.release.version)) {
        await _reportTaskProgress(
          taskId: task.id,
          status: 'completed',
          progress: 100,
          message: 'The device is already on version ${task.release.version}.',
        );
        await _stateStore.markCompleted(currentVersion);
        _eventsController.add(
          DesktopUpdateEvent.completed(
            taskId: task.id,
            message: 'تم تفعيل التحديث بالفعل.',
          ),
        );
        return;
      }

      final preparedInfo = await _getPreparedPackageInfo(
        checksumSha256: task.release.checksumSha256 ?? currentState.artifactSha256,
        targetVersion: task.release.version,
        fileName: task.release.fileName ?? currentState.fileName,
      );
      final preparedOnDisk = preparedInfo['prepared'] == true;
      final isMatchingState =
          currentState.targetVersion != null &&
          _areVersionsEqual(currentState.targetVersion!, task.release.version);

      if (currentState.status == 'rolled_back' &&
          isMatchingState &&
          currentState.taskId == task.id) {
        if (preparedOnDisk) {
          hasPreparedUpdateNotifier.value = true;
          hasUpdateAvailableNotifier.value = true;
          downloadProgressNotifier.value = 1.0;
          statusMessageNotifier.value =
              'تعذر التثبيت التلقائي في المحاولة السابقة؛ حزمة التحديث محفوظة وجاهزة لإعادة المحاولة.';
          _eventsController.add(
            DesktopUpdateEvent.readyToRestart(
              taskId: task.id,
              message: statusMessageNotifier.value!,
              version: task.release.version,
            ),
          );
        }
        return;
      }

      final hasPreparedArtifact =
          isMatchingState &&
          currentState.status == 'downloaded' &&
          preparedOnDisk;

      if (hasPreparedArtifact) {
        hasPreparedUpdateNotifier.value = true;
        hasUpdateAvailableNotifier.value = true;
        downloadProgressNotifier.value = 1.0;
        statusMessageNotifier.value = 'جاهز لإعادة التشغيل والتثبيت';
        _eventsController.add(
          DesktopUpdateEvent.readyToRestart(
            taskId: task.id,
            message:
                'تم تنزيل التحديث ${task.release.version}. أعد تشغيل التطبيق عندما يناسبك لإكمال التثبيت.',
            version: task.release.version,
          ),
        );
        return;
      }

      // Deterministic per-device stagger before initiating automatic update
      // download so all PCs in a branch do not flood the VPN tunnel together.
      final stagger = computeAutoUpdateStagger(_deviceUid ?? task.id);
      final userId = _currentUser?.id;
      await Future<void>.delayed(stagger);
      if (_disposed || userId == null || _currentUser?.id != userId ||
          _lastHeartbeatResponse?.pendingTasks.any((pending) => pending.id == task.id) != true) {
        return;
      }

      await _stateStore.markDownloading(
        taskId: task.id,
        releaseId: task.release.id,
        targetVersion: task.release.version,
        packageType: task.release.packageType,
        installerKind: task.release.installerKind,
        packageLayout: task.release.packageLayout,
        entryExecutable: task.release.entryExecutable,
        silentInstallArgs: task.release.silentInstallArgs,
        fileName:
            task.release.fileName ?? 'release-${task.release.version}.zip',
        currentVersion: currentVersion,
      );

      await _reportTaskProgress(
        taskId: task.id,
        status: 'acknowledged',
        progress: 1,
        message: 'Preparing download on Electron...',
      );

      final resolvedUrl =
          (task.release.downloadUrl ?? task.release.externalDownloadUrl ?? '')
              .trim();
      final absoluteUrl = resolvedUrl.startsWith('http')
          ? resolvedUrl
          : '${_repository.baseUrl.replaceAll(RegExp(r'/+$'), '')}${resolvedUrl.startsWith('/') ? '' : '/'}$resolvedUrl';

      final token = Uri.parse(absoluteUrl).queryParameters.containsKey('token')
          ? null : await _repository.getAccessToken();

      hasUpdateAvailableNotifier.value = true;
      downloadProgressNotifier.value = 0.0;
      statusMessageNotifier.value = 'جاري بدء تحميل التحديث...';

      web_bridge.setElectronUpdaterProgressHandler((payload) {
        final status = payload['status']?.toString() ?? 'downloading';
        final progress = payload['progress'] is int
            ? payload['progress'] as int
            : int.tryParse(payload['progress']?.toString() ?? '') ?? 0;
        final message = payload['message']?.toString() ?? '';

        downloadProgressNotifier.value = progress / 100.0;
        statusMessageNotifier.value = message;

        if (status == 'downloading' || status == 'waiting') {
          _eventsController.add(
            DesktopUpdateEvent.status(
              taskId: task.id,
              status: status,
              message: message,
              progress: progress,
            ),
          );
          if (status == 'downloading') unawaited(
            _reportTaskProgress(
              taskId: task.id,
              status: 'downloading',
              progress: progress,
              message: message,
            ),
          );
        }
      });

      final downloadResult = await web_bridge.startElectronUpdate(
        downloadUrl: absoluteUrl,
        token: token,
        checksumSha256: task.release.checksumSha256,
        fileName: task.release.fileName,
        silentInstallArgs: task.release.silentInstallArgs,
        installerKind: task.release.installerKind,
        branchCode: _currentUser?.branchCode,
        deviceUid: _deviceUid,
      );

      if (downloadResult['success'] != true) {
        throw StateError(
          downloadResult['error']?.toString() ??
              'فشل تحميل التحديث من خلال إلكترون.',
        );
      }

      await _stateStore.markDownloaded(
        artifactPath: downloadResult['filePath']?.toString() ?? downloadResult['zipPath']?.toString() ?? 'update-installer.exe',
        artifactSha256: task.release.checksumSha256 ?? '',
      );

      hasPreparedUpdateNotifier.value = true;
      hasUpdateAvailableNotifier.value = true;
      downloadProgressNotifier.value = 1.0;
      statusMessageNotifier.value = 'جاهز لإعادة التشغيل والتثبيت';

      await _reportTaskProgress(
        taskId: task.id,
        status: 'downloading',
        progress: 100,
        message: 'تم تحميل التحديث بالكامل وجاهز لإعادة التشغيل.',
      );

      if (_lastNotifiedDownloadedVersion != task.release.version) {
        _lastNotifiedDownloadedVersion = task.release.version;
        unawaited(
          web_bridge.showBrowserNotification(
            title: 'اكتمل تحميل التحديث',
            body: 'تم تنزيل الإصدار ' + task.release.version + ' بنجاح. أعد تشغيل التطبيق لإكمال التثبيت.',
          ),
        );
      }

      _eventsController.add(
        DesktopUpdateEvent.readyToRestart(
          taskId: task.id,
          message:
              'تم تنزيل التحديث ${task.release.version}. يمكنك متابعة عملك الآن ثم إعادة تشغيل التطبيق لاحقًا لتثبيته.',
          version: task.release.version,
        ),
      );
    } catch (error) {
      downloadProgressNotifier.value = null;
      statusMessageNotifier.value = 'تعذّر تنزيل التحديث. يمكنك إعادة المحاولة.';
      await _stateStore.markFailed(error.toString());
      await _reportTaskProgress(
        taskId: task.id,
        status: 'failed',
        progress: 100,
        message: error.toString(),
      );
      _eventsController.add(
        DesktopUpdateEvent.failed(taskId: task.id, message: error.toString()),
      );
    } finally {
      _isTaskRunning = false;
      web_bridge.setElectronUpdaterProgressHandler(null);
    }
  }

  Future<void> _reportTaskProgress({
    required String taskId,
    required String status,
    required int progress,
    required String message,
  }) async {
    if (_deviceUid == null) {
      return;
    }
    final clampedProgress = progress.clamp(0, 100);
    final isTerminalStatus =
        status == 'completed' || status == 'failed' || status == 'cancelled';
    final shouldSend =
        isTerminalStatus ||
        status != _lastReportedStatus ||
        status != 'downloading' ||
        clampedProgress == 0 ||
        clampedProgress == 100 ||
        (clampedProgress - _lastProgressReported).abs() >=
            _progressReportStepPercent;
    if (!shouldSend) {
      return;
    }

    try {
      await _repository.reportTaskProgress(
        taskId: taskId,
        deviceUid: _deviceUid!,
        status: status,
        progress: clampedProgress,
        message: message,
      );
      _lastReportedStatus = status;
      _lastProgressReported = clampedProgress;
    } on DioException {
      // Progress updates are telemetry only. They must not block download,
      // restart, or post-restart reconciliation when the server throttles or
      // the task was already finalized.
    }
  }

  Future<Map<String, dynamic>> _getPreparedPackageInfo({
    String? checksumSha256,
    String? targetVersion,
    String? fileName,
  }) async {
    return web_bridge.getPreparedElectronUpdate(<String, dynamic>{
      if (checksumSha256 != null && checksumSha256.trim().isNotEmpty)
        'checksumSha256': checksumSha256.trim(),
      if (targetVersion != null && targetVersion.trim().isNotEmpty)
        'targetVersion': targetVersion.trim(),
      if (fileName != null && fileName.trim().isNotEmpty)
        'fileName': fileName.trim(),
    });
  }

  Future<String> getCurrentAppVersion() async {
    try {
      final electronInfo = await web_bridge.getElectronDeviceInfo();
      final v = electronInfo['appVersion']?.toString().trim();
      if (v != null && v.isNotEmpty) {
        return v;
      }
    } catch (_) {}
    return AppConfig.fallbackAppVersion;
  }

  Future<bool> hasPreparedUpdate() async {
    final taskState = await _stateStore.load();
    final canRecoverPrepared =
        taskState.status == 'downloaded' ||
        taskState.status == 'rolled_back' ||
        taskState.status == 'installing';
    if (!canRecoverPrepared) {
      hasPreparedUpdateNotifier.value = false;
      return false;
    }
    final preparedInfo = await _getPreparedPackageInfo(
      checksumSha256: taskState.artifactSha256,
      targetVersion: taskState.targetVersion,
      fileName: taskState.fileName,
    );
    final isReady = preparedInfo['prepared'] == true;
    if (!isReady && taskState.status == 'downloaded') {
      await _stateStore.clear();
    }
    hasPreparedUpdateNotifier.value = isReady;
    return isReady;
  }

  Future<void> _savePreparedPackageAndNotify({
    required String taskId,
    required ManagedUpdateRelease release,
    required String currentVersion,
    required String artifactPath,
    required String readyMessage,
  }) async {
    await _stateStore.markDownloading(
      taskId: taskId,
      releaseId: release.id,
      targetVersion: release.version,
      packageType: release.packageType,
      installerKind: release.installerKind,
      packageLayout: release.packageLayout,
      entryExecutable: release.entryExecutable,
      silentInstallArgs: release.silentInstallArgs,
      fileName: release.fileName ?? ('release-' + release.version + '.zip'),
      currentVersion: currentVersion,
    );
    await _stateStore.markDownloaded(
      artifactPath: artifactPath,
      artifactSha256: release.checksumSha256 ?? '',
    );
    hasPreparedUpdateNotifier.value = true;
    hasUpdateAvailableNotifier.value = true;
    downloadProgressNotifier.value = 1.0;
    statusMessageNotifier.value = readyMessage;
  }

  Future<void> downloadRelease(ManagedUpdateRelease release) async {
    if (_isTaskRunning) return;
    _isTaskRunning = true;
    try {
      final currentVersion = await getCurrentAppVersion();
      if (_areVersionsEqual(currentVersion, release.version)) {
        statusMessageNotifier.value =
            'هذا الجهاز محدث بالفعل للإصدار ' + release.version + '.';
        return;
      }

      final manualTaskId = 'manual_' + release.id;
      final preparedCheck = await _getPreparedPackageInfo(
        checksumSha256: release.checksumSha256,
        targetVersion: release.version,
        fileName: release.fileName,
      );
      if (preparedCheck['prepared'] == true &&
          ((release.checksumSha256 != null &&
                  release.checksumSha256!.trim().isNotEmpty) ||
              (preparedCheck['version']?.toString().trim() ==
                  release.version.trim()))) {
        await _savePreparedPackageAndNotify(
          taskId: manualTaskId,
          release: release,
          currentVersion: currentVersion,
          artifactPath:
              preparedCheck['filePath']?.toString() ?? 'update-installer.exe',
          readyMessage: 'حزمة التحديث محملة ومفحوصة مسبقاً وجاهزة للتثبيت.',
        );
        _eventsController.add(
          DesktopUpdateEvent.readyToRestart(
            taskId: manualTaskId,
            message:
                'الإصدار ' + release.version + ' جاهز بالفعل للتثبيت على هذا الجهاز.',
            version: release.version,
          ),
        );
        return;
      }

      hasUpdateAvailableNotifier.value = true;
      downloadProgressNotifier.value = 0.0;
      statusMessageNotifier.value = 'جاري بدء تحميل التحديث...';

      await _stateStore.markDownloading(
        taskId: manualTaskId,
        releaseId: release.id,
        targetVersion: release.version,
        packageType: release.packageType,
        installerKind: release.installerKind,
        packageLayout: release.packageLayout,
        entryExecutable: release.entryExecutable,
        silentInstallArgs: release.silentInstallArgs,
        fileName: release.fileName ?? ('release-' + release.version + '.zip'),
        currentVersion: currentVersion,
      );

      final resolvedUrl = (release.downloadUrl ?? release.externalDownloadUrl ?? '').trim();
      final base = _repository.baseUrl;
      final absoluteUrl = resolvedUrl.startsWith('http')
          ? resolvedUrl
          : (base.endsWith('/') ? base : base + '/') + (resolvedUrl.startsWith('/') ? resolvedUrl.substring(1) : resolvedUrl);
      final token = await _repository.getAccessToken();

      web_bridge.setElectronUpdaterProgressHandler((payload) {
        final progress = payload['progress'] is int
            ? payload['progress'] as int
            : int.tryParse(payload['progress']?.toString() ?? '') ?? 0;
        final message = payload['message']?.toString() ?? '';
        downloadProgressNotifier.value = progress / 100.0;
        statusMessageNotifier.value = message;
      });

      final downloadResult = await web_bridge.startElectronUpdate(
        downloadUrl: absoluteUrl,
        token: token,
        checksumSha256: release.checksumSha256,
        fileName: release.fileName,
        silentInstallArgs: release.silentInstallArgs,
        installerKind: release.installerKind,
        branchCode: _currentUser?.branchCode,
        deviceUid: _deviceUid,
      );

      if (downloadResult['success'] != true) {
        throw StateError(downloadResult['error']?.toString() ?? 'فشل تحميل التحديث.');
      }

      await _stateStore.markDownloaded(
        artifactPath: downloadResult['filePath']?.toString() ?? downloadResult['zipPath']?.toString() ?? 'update-installer.exe',
        artifactSha256: release.checksumSha256 ?? '',
      );

      hasPreparedUpdateNotifier.value = true;
      hasUpdateAvailableNotifier.value = true;
      downloadProgressNotifier.value = 1.0;
      statusMessageNotifier.value = 'تم تحميل التحديث بنجاح وجاهز للتثبيت.';

      if (_lastNotifiedDownloadedVersion != release.version) {
        _lastNotifiedDownloadedVersion = release.version;
        unawaited(
          web_bridge.showBrowserNotification(
            title: 'اكتمل تنزيل التحديث',
            body: 'الإصدار ' + release.version + ' جاهز للتثبيت عند إعادة التشغيل.',
          ),
        );
      }

      _eventsController.add(
        DesktopUpdateEvent.readyToRestart(
          taskId: 'manual_' + release.id,
          message: 'تم تنزيل التحديث ' + release.version + '. يمكنك إعادة تشغيل التطبيق لتثبيته.',
          version: release.version,
        ),
      );
    } catch (e) {
      statusMessageNotifier.value = 'فشل تحميل التحديث: ' + e.toString();
      downloadProgressNotifier.value = null;
      rethrow;
    } finally {
      _isTaskRunning = false;
      web_bridge.setElectronUpdaterProgressHandler(null);
    }
  }

  Future<void> restartToApplyPreparedUpdate() async {
    final state = await _stateStore.load();
    final preparedInfo = await _getPreparedPackageInfo(
      checksumSha256: state.artifactSha256,
      targetVersion: state.targetVersion,
      fileName: state.fileName,
    );
    final hasDiskArtifact = preparedInfo['prepared'] == true;
    final canApplyFromState =
        state.status == 'downloaded' ||
        ((state.status == 'rolled_back' ||
                state.status == 'failed' ||
                state.status == 'installing' ||
                state.status == 'awaiting_healthcheck') &&
            hasDiskArtifact);
    if (!canApplyFromState || !hasDiskArtifact) {
      hasPreparedUpdateNotifier.value = false;
      if (state.status == 'downloaded') {
        await _stateStore.clear();
      }
      throw StateError('لا توجد حزمة تحديث جاهزة للتثبيت على هذا الجهاز.');
    }
    final taskId = state.taskId?.trim();
    if (taskId != null && taskId.isNotEmpty && !taskId.startsWith('manual_')) {
      await _reportTaskProgress(
        taskId: taskId,
        status: 'installing',
        progress: 80,
        message: 'يتم الآن إغلاق التطبيق لتثبيت التحديث تلقائياً.',
      );
    }
    // Persist awaiting_healthcheck BEFORE Electron destroys the renderer/session.
    await _stateStore.markAwaitingHealthcheck();

    final installResult = await web_bridge.applyElectronUpdate({
      'targetVersion': state.targetVersion ?? preparedInfo['version'],
      'fileName': state.fileName ?? preparedInfo['fileName'],
      'silentInstallArgs': state.silentInstallArgs ?? preparedInfo['silentInstallArgs'],
      'installerKind': state.installerKind,
      'packageType': state.packageType ?? preparedInfo['packageType'],
    });
    if (installResult['success'] != true) {
      final errMsg =
          installResult['error']?.toString() ?? 'فشل تطبيق التحديث في إلكترون.';
      final stillPrepared = await _getPreparedPackageInfo(
        checksumSha256: state.artifactSha256,
        targetVersion: state.targetVersion,
        fileName: state.fileName,
      );
      if (stillPrepared['prepared'] == true) {
        hasPreparedUpdateNotifier.value = true;
        await _stateStore.markDownloaded(
          artifactPath: stillPrepared['filePath']?.toString() ?? state.artifactPath ?? 'update-installer.exe',
          artifactSha256: state.artifactSha256 ?? stillPrepared['checksumSha256']?.toString() ?? '',
        );
      } else {
        hasPreparedUpdateNotifier.value = false;
        await _stateStore.markFailed(errMsg);
      }
      if (taskId != null && taskId.isNotEmpty && !taskId.startsWith('manual_')) {
        await _reportTaskProgress(
          taskId: taskId,
          status: 'failed',
          progress: 100,
          message: errMsg,
        );
      }
      _eventsController.add(
        DesktopUpdateEvent.failed(taskId: taskId ?? 'unknown', message: errMsg),
      );
      return;
    }
  }

  Future<void> retryFailedUpdate() async {
    if (await hasPreparedUpdate()) {
      await restartToApplyPreparedUpdate();
      return;
    }
    final local = await _stateStore.load();
    final taskId = local.taskId;
    final uid = _deviceUid ??= await _loadOrCreateDeviceUid();
    if (local.status == 'failed' && taskId != null && RegExp(r'^[0-9a-f]{24}$', caseSensitive: false).hasMatch(taskId)) {
      await _repository.reportTaskProgress(taskId: taskId, deviceUid: uid,
        status: 'pending', progress: 0, message: 'إعادة المحاولة من الجهاز');
    }
    await checkNowDetailed();
  }

  Future<void> _reconcilePostRestartState() async {
    final taskState = await _stateStore.load();
    final taskId = taskState.taskId?.trim();
    final targetVersion = taskState.targetVersion?.trim();
    if (taskId == null ||
        taskId.isEmpty ||
        targetVersion == null ||
        targetVersion.isEmpty) {
      return;
    }

    final currentVersion = await getCurrentAppVersion();

    if (taskState.status == 'awaiting_healthcheck' ||
        taskState.status == 'installing') {
      if (_areVersionsEqual(currentVersion, targetVersion)) {
        await _reportTaskProgress(
          taskId: taskId,
          status: 'completed',
          progress: 100,
          message:
              'Update $targetVersion was confirmed successfully after restart.',
        );
        await _stateStore.markCompleted(currentVersion);
        hasPreparedUpdateNotifier.value = false;
        _eventsController.add(
          DesktopUpdateEvent.completed(
            taskId: taskId,
            message: 'تم تفعيل الإصدار الجديد بنجاح.',
          ),
        );
      } else {
        final preparedInfo = await _getPreparedPackageInfo(
          checksumSha256: taskState.artifactSha256,
          targetVersion: targetVersion,
          fileName: taskState.fileName,
        );
        final lastInstall = preparedInfo['lastInstallResult'];
        String detailReason = '';
        if (lastInstall is Map && lastInstall['reason'] != null) {
          final exitCode = lastInstall['exitCode'];
          detailReason = ' (رمز الخروج: ${exitCode ?? '-'} - ${lastInstall['reason']})';
        }
        final preparedOnDisk = preparedInfo['prepared'] == true;
        final message = preparedOnDisk
            ? 'تعذر تفعيل الإصدار $targetVersion تلقائياً؛ الحزمة ما زالت محفوظة على الجهاز للمحاولة مباشرة دون إعادة تحميل$detailReason.'
            : 'تمت إعادة تشغيل التطبيق ولكن لم يتم الانتقال للإصدار المستهدف $targetVersion. الإصدار الحالي: $currentVersion$detailReason.';
        await _reportTaskProgress(
          taskId: taskId,
          status: 'failed',
          progress: 100,
          message: message,
        );
        await _stateStore.markRolledBack(message);
        hasPreparedUpdateNotifier.value = preparedOnDisk;
        statusMessageNotifier.value = message;
        _eventsController.add(
          DesktopUpdateEvent.failed(taskId: taskId, message: message),
        );
      }
    }
  }

  Future<void> _emitPreparedUpdateStateIfNeeded(String approvedVersion) async {
    final taskState = await _stateStore.load();
    if (taskState.targetVersion == null || !_areVersionsEqual(taskState.targetVersion!, approvedVersion)) return;
    final taskId = taskState.taskId?.trim();
    if (taskId == null || taskId.isEmpty) {
      return;
    }

    if (taskState.status == 'downloaded' || taskState.status == 'rolled_back') {
      final preparedInfo = await _getPreparedPackageInfo(
        checksumSha256: taskState.artifactSha256,
        targetVersion: taskState.targetVersion,
        fileName: taskState.fileName,
      );
      if (preparedInfo['prepared'] != true) {
        if (taskState.status == 'downloaded') {
          await _stateStore.clear();
        }
        hasPreparedUpdateNotifier.value = false;
        return;
      }
      hasPreparedUpdateNotifier.value = true;
      _eventsController.add(
        DesktopUpdateEvent.readyToRestart(
          taskId: taskId,
          message: taskState.status == 'rolled_back'
              ? 'حزمة التحديث (${taskState.targetVersion ?? ''}) محفوظة وجاهزة لإعادة محاولة التثبيت.'
              : 'يوجد تحديث جاهز للتثبيت بالفعل. أعد تشغيل التطبيق عندما يناسبك.',
          version: taskState.targetVersion,
        ),
      );
    }
  }

  Future<String> _loadOrCreateDeviceUid() async {
    final prefs = await SharedPreferences.getInstance();
    final existing = prefs.getString(_deviceUidKey);
    if (existing != null && existing.trim().isNotEmpty) {
      return existing.trim();
    }
    final created = _generateDeviceUid();
    await prefs.setString(_deviceUidKey, created);
    return created;
  }

  String _generateDeviceUid() {
    final random = Random.secure();
    final bytes = List<int>.generate(16, (_) => random.nextInt(256));
    return 'dev-${bytes.map((v) => v.toRadixString(16).padLeft(2, '0')).join()}';
  }

  bool _areVersionsEqual(String v1, String v2) {
    String clean(String v) {
      final base = v.split('+').first;
      return base.replaceAll(RegExp(r'\s+'), '').toLowerCase().trim();
    }

    return clean(v1) == clean(v2);
  }
}
