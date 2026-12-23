import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:immich_mobile/widgets/update/app_update_service.dart';
import 'package:package_info_plus/package_info_plus.dart';

class _FakeHttpClient extends http.BaseClient {
  final Future<http.StreamedResponse> Function(http.BaseRequest request) handler;

  _FakeHttpClient(this.handler);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => handler(request);
}

http.StreamedResponse _bytesResponse(List<int> bytes, {int statusCode = 200}) {
  return http.StreamedResponse(
    Stream<List<int>>.fromIterable([bytes]),
    statusCode,
    contentLength: bytes.length,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('immich_app_update_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('resolveManifestUri extracts origin and strips /api path', () {
    expect(
      resolveManifestUri('https://immich.example.com:20443/api').toString(),
      'https://immich.example.com:20443/app-releases/android-latest.json',
    );
    expect(
      resolveManifestUri('http://nas.local/immich/api/v1').toString(),
      'http://nas.local/app-releases/android-latest.json',
    );
    expect(
      resolveManifestUri('').toString(),
      '$defaultUpdateOrigin$androidManifestPath',
    );
    expect(
      resolveManifestUri('not-a-url').toString(),
      '$defaultUpdateOrigin$androidManifestPath',
    );
  });

  test('resolveApkUri handles relative and absolute URLs', () {
    final manifestUri = Uri.parse('https://immich.xiaozhujia.wang:20443/app-releases/android-latest.json');
    final relativeManifest = AppReleaseManifest.fromJson({
      'appId': 'app.alextran.immich',
      'versionName': '4.0.1',
      'versionCode': 4000199,
      'apkFile': 'immich-android-v4.0.1-4000199.apk',
      'apkUrl': '/app-releases/immich-android-v4.0.1-4000199.apk',
      'sha256': 'a' * 64,
      'fileSize': 1024,
      'releaseNotes': 'Bug fixes',
    });
    expect(
      resolveApkUri(manifestUri, relativeManifest).toString(),
      'https://immich.xiaozhujia.wang:20443/app-releases/immich-android-v4.0.1-4000199.apk',
    );

    final absoluteManifest = AppReleaseManifest.fromJson({
      'appId': 'app.alextran.immich',
      'versionName': '4.0.1',
      'versionCode': 4000199,
      'apkUrl': 'https://cdn.example.com/immich.apk',
      'sha256': 'b' * 64,
      'fileSize': 2048,
    });
    expect(resolveApkUri(manifestUri, absoluteManifest).toString(), 'https://cdn.example.com/immich.apk');
  });

  test('checkForUpdate compares versionCode, appId and ignored version', () async {
    final manifestBytes = utf8.encode(
      jsonEncode({
        'appId': 'app.alextran.immich',
        'versionName': '4.0.0',
        'versionCode': 4000101,
        'apkFile': 'immich-android-v4.0.0-4000101.apk',
        'apkUrl': '/app-releases/immich-android-v4.0.0-4000101.apk',
        'sha256': 'c' * 64,
        'fileSize': 123456,
        'releaseNotes': 'Update notes',
      }),
    );

    final service = AppUpdateService(
      clientFactory: () => _FakeHttpClient((_) async => _bytesResponse(manifestBytes)),
      packageInfoLoader: () async => PackageInfo(
        appName: 'Immich',
        packageName: 'app.alextran.immich',
        version: '4.0.0',
        buildNumber: '4000100',
      ),
      prefsDirLoader: () async => tempDir,
      updateCacheDirLoader: () async => tempDir.path,
      serverUrlProvider: () => 'https://immich.xiaozhujia.wang:20443/api',
      channel: const MethodChannel('immich/app_update_test'),
    );

    final available = await service.checkForUpdate();
    expect(available, isNotNull);
    expect(available!.manifest.versionCode, 4000101);
    expect(available.currentVersionCode, 4000100);

    await service.setIgnoredVersionCode(4000101);
    expect(await service.getIgnoredVersionCode(), 4000101);
    expect(await service.checkForUpdate(), isNull);
  });

  test('checkForUpdate falls back to defaultOrigin when primary server fails', () async {
    final requestedUrls = <String>[];
    final manifestBytes = utf8.encode(
      jsonEncode({
        'appId': 'app.alextran.immich',
        'versionName': '4.0.0',
        'versionCode': 4000102,
        'apkUrl': '/app-releases/immich-android-v4.0.0-4000102.apk',
        'sha256': 'd' * 64,
        'fileSize': 4096,
      }),
    );

    final service = AppUpdateService(
      clientFactory: () => _FakeHttpClient((req) async {
        requestedUrls.add(req.url.toString());
        if (req.url.host == 'lan.example.local') {
          return _bytesResponse(const [], statusCode: 404);
        }
        return _bytesResponse(manifestBytes);
      }),
      packageInfoLoader: () async => PackageInfo(
        appName: 'Immich',
        packageName: 'app.alextran.immich',
        version: '4.0.0',
        buildNumber: '4000100',
      ),
      prefsDirLoader: () async => tempDir,
      updateCacheDirLoader: () async => tempDir.path,
      serverUrlProvider: () => 'http://lan.example.local:2283/api',
      channel: const MethodChannel('immich/app_update_test'),
    );

    final available = await service.checkForUpdate();
    expect(available, isNotNull);
    expect(requestedUrls, [
      'http://lan.example.local:2283/app-releases/android-latest.json',
      '$defaultUpdateOrigin$androidManifestPath',
    ]);
  });

  test('downloadAndVerifyApk succeeds on matching sha256 and deletes part on mismatch', () async {
    final payload = utf8.encode('fake-apk-binary-payload-12345');
    final goodHash = sha256.convert(payload).toString();
    final manifestUri = Uri.parse('https://immich.xiaozhujia.wang:20443/app-releases/android-latest.json');

    final goodUpdate = AppUpdateInfo(
      manifest: AppReleaseManifest(
        appId: 'app.alextran.immich',
        versionName: '4.0.0',
        versionCode: 4000101,
        apkFile: 'immich-android-v4.0.0-4000101.apk',
        apkUrl: '/app-releases/immich-android-v4.0.0-4000101.apk',
        sha256: goodHash,
        fileSize: payload.length,
        releaseNotes: '',
      ),
      manifestUri: manifestUri,
      apkUri: manifestUri.resolve('/app-releases/immich-android-v4.0.0-4000101.apk'),
      currentVersionName: '4.0.0',
      currentVersionCode: 4000100,
    );

    final service = AppUpdateService(
      clientFactory: () => _FakeHttpClient((_) async => _bytesResponse(payload)),
      prefsDirLoader: () async => tempDir,
      updateCacheDirLoader: () async => tempDir.path,
      channel: const MethodChannel('immich/app_update_test'),
    );

    final progressValues = <int>[];
    final path = await service.downloadAndVerifyApk(
      goodUpdate,
      onProgress: (received, _) => progressValues.add(received),
    );
    expect(File(path).existsSync(), isTrue);
    expect(await File(path).readAsBytes(), payload);
    expect(progressValues.last, payload.length);

    final badUpdate = AppUpdateInfo(
      manifest: AppReleaseManifest(
        appId: 'app.alextran.immich',
        versionName: '4.0.0',
        versionCode: 4000102,
        apkFile: 'immich-android-v4.0.0-4000102.apk',
        apkUrl: '/app-releases/immich-android-v4.0.0-4000102.apk',
        sha256: '0' * 64,
        fileSize: payload.length,
        releaseNotes: '',
      ),
      manifestUri: manifestUri,
      apkUri: manifestUri.resolve('/app-releases/immich-android-v4.0.0-4000102.apk'),
      currentVersionName: '4.0.0',
      currentVersionCode: 4000100,
    );

    await expectLater(
      service.downloadAndVerifyApk(badUpdate),
      throwsA(isA<AppUpdateVerificationException>()),
    );
    expect(File('${tempDir.path}/immich-android-v4.0.0-4000102.apk').existsSync(), isFalse);
    expect(File('${tempDir.path}/immich-android-v4.0.0-4000102.apk.part').existsSync(), isFalse);
  });
}
