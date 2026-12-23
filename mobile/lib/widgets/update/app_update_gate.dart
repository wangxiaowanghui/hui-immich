import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:immich_mobile/widgets/update/app_update_service.dart';

enum _UpdateDialogStage { prompt, downloading, verifying, permissionNeeded, error }

class AppUpdateGate extends StatefulWidget {
  final Widget child;
  final AppUpdateService? service;
  final Duration autoCheckDelay;

  const AppUpdateGate({
    super.key,
    required this.child,
    this.service,
    this.autoCheckDelay = const Duration(seconds: 2),
  });

  @override
  State<AppUpdateGate> createState() => _AppUpdateGateState();
}

class _AppUpdateGateState extends State<AppUpdateGate> with WidgetsBindingObserver {
  late final AppUpdateService _service;
  Timer? _checkTimer;
  AppUpdateInfo? _availableUpdate;
  _UpdateDialogStage _stage = _UpdateDialogStage.prompt;
  AppUpdateDownloadToken? _downloadToken;
  int _receivedBytes = 0;
  int _totalBytes = 0;
  String? _downloadedApkPath;
  String? _errorMessage;
  bool _awaitingInstallPermission = false;
  bool _checkStarted = false;

  bool get _supported => defaultTargetPlatform == TargetPlatform.android;

  @override
  void initState() {
    super.initState();
    _service = widget.service ?? AppUpdateService();
    if (_supported) {
      WidgetsBinding.instance.addObserver(this);
      _scheduleInitialCheck();
    }
  }

  void _scheduleInitialCheck() {
    if (_checkStarted) {
      return;
    }
    _checkStarted = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _checkTimer = Timer(widget.autoCheckDelay, () {
        unawaited(_runStartupCheck());
      });
    });
  }

  Future<void> _runStartupCheck() async {
    if (!mounted || !_supported) {
      return;
    }
    unawaited(_service.cleanupOldApks());
    final update = await _service.checkForUpdate();
    if (!mounted || update == null) {
      return;
    }
    setState(() {
      _availableUpdate = update;
      _stage = _UpdateDialogStage.prompt;
      _errorMessage = null;
      _receivedBytes = 0;
      _totalBytes = update.manifest.fileSize;
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _awaitingInstallPermission && _downloadedApkPath != null) {
      _awaitingInstallPermission = false;
      unawaited(_tryInstallDownloadedApk());
    }
  }

  @override
  void dispose() {
    _checkTimer?.cancel();
    _downloadToken?.cancel();
    if (_supported) {
      WidgetsBinding.instance.removeObserver(this);
    }
    super.dispose();
  }

  bool get _isZh => Localizations.maybeLocaleOf(context)?.languageCode == 'zh';

  String _formatMb(int bytes) => '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';

  void _dismiss() {
    _downloadToken?.cancel();
    setState(() {
      _availableUpdate = null;
      _downloadToken = null;
      _awaitingInstallPermission = false;
    });
  }

  Future<void> _ignoreVersion() async {
    final update = _availableUpdate;
    if (update == null) {
      return;
    }
    await _service.setIgnoredVersionCode(update.manifest.versionCode);
    if (mounted) {
      _dismiss();
    }
  }

  Future<void> _startDownload() async {
    final update = _availableUpdate;
    if (update == null) {
      return;
    }
    final token = AppUpdateDownloadToken();
    setState(() {
      _downloadToken = token;
      _stage = _UpdateDialogStage.downloading;
      _receivedBytes = 0;
      _totalBytes = update.manifest.fileSize;
      _errorMessage = null;
    });

    try {
      final apkPath = await _service.downloadAndVerifyApk(
        update,
        token: token,
        onProgress: (received, total) {
          if (!mounted) {
            return;
          }
          setState(() {
            _receivedBytes = received;
            _totalBytes = total;
          });
        },
      );
      if (!mounted) {
        return;
      }
      _downloadedApkPath = apkPath;
      _downloadToken = null;
      setState(() => _stage = _UpdateDialogStage.verifying);
      await _tryInstallDownloadedApk();
    } on AppUpdateCancelledException {
      if (!mounted) {
        return;
      }
      setState(() {
        _downloadToken = null;
        _stage = _UpdateDialogStage.prompt;
      });
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _downloadToken = null;
        _stage = _UpdateDialogStage.error;
        _errorMessage = error.toString();
      });
    }
  }

  Future<void> _tryInstallDownloadedApk() async {
    final apkPath = _downloadedApkPath;
    if (apkPath == null || !mounted) {
      return;
    }
    final canInstall = await _service.canRequestPackageInstalls();
    if (!mounted) {
      return;
    }
    if (!canInstall) {
      setState(() => _stage = _UpdateDialogStage.permissionNeeded);
      return;
    }
    try {
      final launched = await _service.installApk(apkPath);
      if (!mounted) {
        return;
      }
      if (launched) {
        _dismiss();
      } else {
        setState(() {
          _stage = _UpdateDialogStage.error;
          _errorMessage = _isZh ? '未能调起系统安装器' : 'Could not launch system installer';
        });
      }
    } catch (error) {
      if (!mounted) {
        return;
      }
      setState(() {
        _stage = _UpdateDialogStage.error;
        _errorMessage = error.toString();
      });
    }
  }

  Future<void> _openPermissionSettings() async {
    _awaitingInstallPermission = true;
    await _service.openUnknownSourcesSettings();
  }

  @override
  Widget build(BuildContext context) {
    final update = _availableUpdate;
    if (!_supported || update == null) {
      return widget.child;
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        widget.child,
        const ModalBarrier(dismissible: false, color: Colors.black54),
        Center(
          child: SafeArea(
            minimum: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: _buildDialogCard(context, update),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDialogCard(BuildContext context, AppUpdateInfo update) {
    final zh = _isZh;
    final theme = Theme.of(context);
    final manifest = update.manifest;
    final notes = manifest.releaseNotes.trim();
    final progress = _totalBytes > 0 ? (_receivedBytes / _totalBytes).clamp(0.0, 1.0) : null;

    String title;
    Widget body;
    List<Widget> actions;

    switch (_stage) {
      case _UpdateDialogStage.prompt:
        title = zh ? '发现新版本 v${manifest.versionName}' : 'Update available v${manifest.versionName}';
        body = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              zh
                  ? '当前版本：${update.currentVersionName} (${update.currentVersionCode})\n最新版本：${manifest.versionName} (${manifest.versionCode})\n安装包大小：${_formatMb(manifest.fileSize)}'
                  : 'Current: ${update.currentVersionName} (${update.currentVersionCode})\nLatest: ${manifest.versionName} (${manifest.versionCode})\nSize: ${_formatMb(manifest.fileSize)}',
              style: theme.textTheme.bodyMedium,
            ),
            if (notes.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text(zh ? '更新内容：' : 'Release notes:', style: theme.textTheme.titleSmall),
              const SizedBox(height: 4),
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 160),
                child: SingleChildScrollView(child: Text(notes, style: theme.textTheme.bodySmall)),
              ),
            ],
          ],
        );
        actions = [
          TextButton(onPressed: _ignoreVersion, child: Text(zh ? '忽略此版本' : 'Ignore')),
          TextButton(onPressed: _dismiss, child: Text(zh ? '稍后再说' : 'Later')),
          FilledButton(onPressed: _startDownload, child: Text(zh ? '立即更新' : 'Update now')),
        ];
      case _UpdateDialogStage.downloading:
        title = zh ? '正在下载更新…' : 'Downloading update…';
        body = Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            LinearProgressIndicator(value: progress),
            const SizedBox(height: 10),
            Text(
              '${_formatMb(_receivedBytes)} / ${_formatMb(_totalBytes)}',
              style: theme.textTheme.bodySmall,
            ),
          ],
        );
        actions = [
          TextButton(
            onPressed: () => _downloadToken?.cancel(),
            child: Text(zh ? '取消下载' : 'Cancel'),
          ),
        ];
      case _UpdateDialogStage.verifying:
        title = zh ? '正在校验安装包…' : 'Verifying package…';
        body = Row(
          children: [
            const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                zh ? '正在核验 SHA-256 并调起系统安装器' : 'Checking SHA-256 and launching installer',
                style: theme.textTheme.bodyMedium,
              ),
            ),
          ],
        );
        actions = const [];
      case _UpdateDialogStage.permissionNeeded:
        title = zh ? '需要允许安装未知应用' : 'Install permission required';
        body = Text(
          zh
              ? '安装包已下载并通过 SHA-256 校验。请先在系统设置中允许 Immich 安装未知应用，返回后将自动继续安装。'
              : 'The update has been verified. Enable "Install unknown apps" for Immich and return to continue.',
          style: theme.textTheme.bodyMedium,
        );
        actions = [
          TextButton(onPressed: _dismiss, child: Text(zh ? '稍后安装' : 'Later')),
          FilledButton(
            onPressed: _openPermissionSettings,
            child: Text(zh ? '前往设置' : 'Open settings'),
          ),
        ];
      case _UpdateDialogStage.error:
        title = zh ? '更新失败' : 'Update failed';
        body = Text(
          _errorMessage ?? (zh ? '下载或校验失败，请稍后重试。' : 'Download or verification failed.'),
          style: theme.textTheme.bodyMedium,
        );
        actions = [
          TextButton(onPressed: _dismiss, child: Text(zh ? '关闭' : 'Close')),
          FilledButton(
            onPressed: _downloadedApkPath != null ? _tryInstallDownloadedApk : _startDownload,
            child: Text(zh ? '重试' : 'Retry'),
          ),
        ];
    }

    return Material(
      color: theme.colorScheme.surface,
      elevation: 12,
      borderRadius: BorderRadius.circular(20),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: theme.textTheme.titleLarge),
            const SizedBox(height: 12),
            body,
            if (actions.isNotEmpty) ...[
              const SizedBox(height: 16),
              Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 4, children: actions),
            ],
          ],
        ),
      ),
    );
  }
}
