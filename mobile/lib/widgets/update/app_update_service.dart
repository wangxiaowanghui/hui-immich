import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/domain/models/store.model.dart';
import 'package:immich_mobile/domain/services/store.service.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

const String defaultUpdateOrigin = 'https://immich.xiaozhujia.wang:20443';
const String androidManifestPath = '/app-releases/android-latest.json';
const String _prefsFileName = 'app_update_prefs.json';
const MethodChannel _defaultUpdateChannel = MethodChannel('immich/app_update');

final RegExp _sha256Pattern = RegExp(r'^[a-f0-9]{64}$');

class AppReleaseManifest {
  final String appId;
  final String versionName;
  final int versionCode;
  final String apkFile;
  final String apkUrl;
  final String sha256;
  final int fileSize;
  final String releaseNotes;
  final String? publishedAt;
  final int? minAndroidSdk;
  final String? certSha256;

  const AppReleaseManifest({
    required this.appId,
    required this.versionName,
    required this.versionCode,
    required this.apkFile,
    required this.apkUrl,
    required this.sha256,
    required this.fileSize,
    required this.releaseNotes,
    this.publishedAt,
    this.minAndroidSdk,
    this.certSha256,
  });

  factory AppReleaseManifest.fromJson(Map<String, dynamic> json) {
    final appId = (json['appId'] as String?)?.trim() ?? '';
    final versionName = (json['versionName'] as String?)?.trim() ?? '';
    final versionCode = json['versionCode'];
    final apkUrl = (json['apkUrl'] as String?)?.trim() ?? '';
    final apkFileRaw = (json['apkFile'] as String?)?.trim() ?? '';
    final sha = ((json['sha256'] as String?) ?? '').trim().toLowerCase();
    final fileSize = json['fileSize'];

    if (appId.isEmpty) {
      throw const FormatException('Manifest missing appId');
    }
    if (versionName.isEmpty) {
      throw const FormatException('Manifest missing versionName');
    }
    if (versionCode is! int || versionCode <= 0) {
      throw const FormatException('Manifest invalid versionCode');
    }
    if (apkUrl.isEmpty) {
      throw const FormatException('Manifest missing apkUrl');
    }
    if (!_sha256Pattern.hasMatch(sha)) {
      throw const FormatException('Manifest invalid sha256');
    }
    if (fileSize is! int || fileSize <= 0) {
      throw const FormatException('Manifest invalid fileSize');
    }

    final derivedFile = apkFileRaw.isNotEmpty
        ? apkFileRaw
        : 'immich-android-v$versionName-$versionCode.apk';

    return AppReleaseManifest(
      appId: appId,
      versionName: versionName,
      versionCode: versionCode,
      apkFile: derivedFile,
      apkUrl: apkUrl,
      sha256: sha,
      fileSize: fileSize,
      releaseNotes: (json['releaseNotes'] as String?) ?? '',
      publishedAt: json['publishedAt'] as String?,
      minAndroidSdk: json['minAndroidSdk'] is int ? json['minAndroidSdk'] as int : null,
      certSha256: (json['certSha256'] as String?)?.trim().toLowerCase(),
    );
  }
}

class AppUpdateInfo {
  final AppReleaseManifest manifest;
  final Uri manifestUri;
  final Uri apkUri;
  final String currentVersionName;
  final int currentVersionCode;

  const AppUpdateInfo({
    required this.manifest,
    required this.manifestUri,
    required this.apkUri,
    required this.currentVersionName,
    required this.currentVersionCode,
  });
}

class AppUpdateCancelledException implements Exception {
  const AppUpdateCancelledException();
}

class AppUpdateVerificationException implements Exception {
  final String message;

  const AppUpdateVerificationException(this.message);

  @override
  String toString() => message;
}

class AppUpdateDownloadToken {
  bool _cancelled = false;
  http.Client? _activeClient;

  bool get isCancelled => _cancelled;

  void attachClient(http.Client client) {
    _activeClient = client;
    if (_cancelled) {
      client.close();
    }
  }

  void cancel() {
    _cancelled = true;
    _activeClient?.close();
  }
}

Uri resolveManifestUri(String? serverUrl, {String fallbackOrigin = defaultUpdateOrigin}) {
  final candidate = serverUrl?.trim();
  if (candidate != null && candidate.isNotEmpty) {
    final parsed = Uri.tryParse(candidate);
    if (parsed != null && (parsed.scheme == 'http' || parsed.scheme == 'https') && parsed.host.isNotEmpty) {
      final origin = parsed.hasPort ? '${parsed.scheme}://${parsed.host}:${parsed.port}' : '${parsed.scheme}://${parsed.host}';
      return Uri.parse('$origin$androidManifestPath');
    }
  }
  return Uri.parse('$fallbackOrigin$androidManifestPath');
}

Uri resolveApkUri(Uri manifestUri, AppReleaseManifest manifest) {
  return manifestUri.resolve(manifest.apkUrl);
}

String sanitizeApkFileName(String rawName, int versionCode) {
  final base = rawName.split('/').last.split('\\').last.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
  if (base.isEmpty || !base.toLowerCase().endsWith('.apk')) {
    return 'immich-android-$versionCode.apk';
  }
  return base;
}

String? _defaultServerUrlProvider() {
  try {
    final serverUrl = StoreService.I.tryGet(StoreKey.serverUrl);
    if (serverUrl != null && serverUrl.trim().isNotEmpty) {
      return serverUrl;
    }
    return StoreService.I.tryGet(StoreKey.serverEndpoint);
  } catch (_) {
    return null;
  }
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

class AppUpdateService {
  final http.Client Function() _clientFactory;
  final Future<PackageInfo> Function() _packageInfoLoader;
  final Future<Directory> Function() _prefsDirLoader;
  final Future<String?> Function() _updateCacheDirLoader;
  final String? Function() _serverUrlProvider;
  final MethodChannel _channel;
  final String _fallbackOrigin;
  final Duration _manifestTimeout;

  AppUpdateService({
    http.Client Function()? clientFactory,
    Future<PackageInfo> Function()? packageInfoLoader,
    Future<Directory> Function()? prefsDirLoader,
    Future<String?> Function()? updateCacheDirLoader,
    String? Function()? serverUrlProvider,
    MethodChannel channel = _defaultUpdateChannel,
    String fallbackOrigin = defaultUpdateOrigin,
    Duration manifestTimeout = const Duration(seconds: 8),
  }) : _clientFactory = clientFactory ?? http.Client.new,
       _packageInfoLoader = packageInfoLoader ?? PackageInfo.fromPlatform,
       _prefsDirLoader = prefsDirLoader ?? getApplicationSupportDirectory,
       _updateCacheDirLoader = updateCacheDirLoader ?? (() => channel.invokeMethod<String>('getUpdateCacheDir')),
       _serverUrlProvider = serverUrlProvider ?? _defaultServerUrlProvider,
       _channel = channel,
       _fallbackOrigin = fallbackOrigin,
       _manifestTimeout = manifestTimeout;

  Future<int?> getIgnoredVersionCode() async {
    try {
      final dir = await _prefsDirLoader();
      final file = File('${dir.path}/$_prefsFileName');
      if (!await file.exists()) {
        return null;
      }
      final raw = jsonDecode(await file.readAsString());
      if (raw is Map<String, dynamic> && raw['ignoredVersionCode'] is int) {
        return raw['ignoredVersionCode'] as int;
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<void> setIgnoredVersionCode(int versionCode) async {
    final dir = await _prefsDirLoader();
    await dir.create(recursive: true);
    final file = File('${dir.path}/$_prefsFileName');
    await file.writeAsString(jsonEncode({'ignoredVersionCode': versionCode}), flush: true);
  }

  Future<AppUpdateInfo?> checkForUpdate() async {
    final pkg = await _packageInfoLoader();
    final currentCode = int.tryParse(pkg.buildNumber);
    if (currentCode == null || pkg.packageName.isEmpty) {
      return null;
    }
    final ignoredCode = await getIgnoredVersionCode();

    final primaryUri = resolveManifestUri(_serverUrlProvider(), fallbackOrigin: _fallbackOrigin);
    final fallbackUri = Uri.parse('$_fallbackOrigin$androidManifestPath');
    final candidates = <Uri>[primaryUri, if (primaryUri != fallbackUri) fallbackUri];

    for (final manifestUri in candidates) {
      final manifest = await _fetchManifest(manifestUri);
      if (manifest == null) {
        continue;
      }
      if (manifest.appId != pkg.packageName) {
        return null;
      }
      if (manifest.versionCode <= currentCode || manifest.versionCode == ignoredCode) {
        return null;
      }
      return AppUpdateInfo(
        manifest: manifest,
        manifestUri: manifestUri,
        apkUri: resolveApkUri(manifestUri, manifest),
        currentVersionName: pkg.version,
        currentVersionCode: currentCode,
      );
    }
    return null;
  }

  Future<AppReleaseManifest?> _fetchManifest(Uri uri) async {
    final client = _clientFactory();
    try {
      final response = await client.get(uri, headers: {'Accept': 'application/json'}).timeout(_manifestTimeout);
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
        return null;
      }
      final decoded = jsonDecode(utf8.decode(response.bodyBytes));
      if (decoded is! Map<String, dynamic>) {
        return null;
      }
      return AppReleaseManifest.fromJson(decoded);
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  Future<String> downloadAndVerifyApk(
    AppUpdateInfo update, {
    AppUpdateDownloadToken? token,
    void Function(int receivedBytes, int totalBytes)? onProgress,
  }) async {
    final cacheDirPath = await _updateCacheDirLoader();
    if (cacheDirPath == null || cacheDirPath.isEmpty) {
      throw const FileSystemException('Update cache directory unavailable');
    }
    final cacheDir = Directory(cacheDirPath);
    await cacheDir.create(recursive: true);

    final fileName = sanitizeApkFileName(update.manifest.apkFile, update.manifest.versionCode);
    final finalFile = File('${cacheDir.path}/$fileName');
    final partFile = File('${finalFile.path}.part');
    if (await partFile.exists()) {
      await partFile.delete();
    }

    final client = _clientFactory();
    token?.attachClient(client);
    IOSink? sink;
    try {
      final request = http.Request('GET', update.apkUri);
      final response = await client.send(request);
      if (response.statusCode != 200) {
        throw HttpException('HTTP ${response.statusCode} while downloading update', uri: update.apkUri);
      }

      final totalBytes = response.contentLength ?? update.manifest.fileSize;
      final digestSink = _DigestSink();
      final hashSink = sha256.startChunkedConversion(digestSink);
      sink = partFile.openWrite();

      var receivedBytes = 0;
      await for (final chunk in response.stream) {
        if (token?.isCancelled == true) {
          throw const AppUpdateCancelledException();
        }
        sink.add(chunk);
        hashSink.add(chunk);
        receivedBytes += chunk.length;
        onProgress?.call(receivedBytes, totalBytes > 0 ? totalBytes : update.manifest.fileSize);
      }

      await sink.flush();
      await sink.close();
      sink = null;
      hashSink.close();

      if (token?.isCancelled == true) {
        throw const AppUpdateCancelledException();
      }

      final actualSha256 = digestSink.value?.toString().toLowerCase() ?? '';
      if (actualSha256 != update.manifest.sha256) {
        throw AppUpdateVerificationException(
          'SHA-256 mismatch: expected ${update.manifest.sha256}, got $actualSha256',
        );
      }

      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      await partFile.rename(finalFile.path);
      return finalFile.path;
    } catch (_) {
      try {
        await sink?.close();
      } catch (_) {}
      if (await partFile.exists()) {
        await partFile.delete();
      }
      rethrow;
    } finally {
      client.close();
    }
  }

  Future<void> cleanupOldApks() async {
    try {
      await _channel.invokeMethod<bool>('cleanupOldApks');
    } catch (_) {}
  }

  Future<bool> canRequestPackageInstalls() async {
    try {
      return (await _channel.invokeMethod<bool>('canRequestPackageInstalls')) ?? true;
    } catch (_) {
      return false;
    }
  }

  Future<bool> openUnknownSourcesSettings() async {
    try {
      return (await _channel.invokeMethod<bool>('openUnknownSourcesSettings')) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<bool> installApk(String apkPath) async {
    return (await _channel.invokeMethod<bool>('installApk', {'path': apkPath})) ?? false;
  }
}
