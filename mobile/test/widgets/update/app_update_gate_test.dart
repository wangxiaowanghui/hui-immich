import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/widgets/update/app_update_gate.dart';
import 'package:immich_mobile/widgets/update/app_update_service.dart';

class _FakeUpdateService extends AppUpdateService {
  final AppUpdateInfo? updateToReturn;
  int checkCount = 0;
  int? ignoredVersionCode;

  _FakeUpdateService(this.updateToReturn);

  @override
  Future<void> cleanupOldApks() async {}

  @override
  Future<AppUpdateInfo?> checkForUpdate() async {
    checkCount += 1;
    return updateToReturn;
  }

  @override
  Future<void> setIgnoredVersionCode(int versionCode) async {
    ignoredVersionCode = versionCode;
  }
}

AppUpdateInfo _sampleUpdate() {
  final manifestUri = Uri.parse('https://immich.xiaozhujia.wang:20443/app-releases/android-latest.json');
  return AppUpdateInfo(
    manifest: AppReleaseManifest(
      appId: 'app.alextran.immich',
      versionName: '4.0.1',
      versionCode: 4000199,
      apkFile: 'immich-android-v4.0.1-4000199.apk',
      apkUrl: '/app-releases/immich-android-v4.0.1-4000199.apk',
      sha256: 'a' * 64,
      fileSize: 200 * 1024 * 1024,
      releaseNotes: 'Fix map jump & add updater',
    ),
    manifestUri: manifestUri,
    apkUri: manifestUri.resolve('/app-releases/immich-android-v4.0.1-4000199.apk'),
    currentVersionName: '4.0.0',
    currentVersionCode: 4000100,
  );
}

void main() {
  testWidgets(
    'Android shows update prompt and supports Later and Ignore actions',
    (tester) async {
      final service = _FakeUpdateService(_sampleUpdate());

      await tester.pumpWidget(
        MaterialApp(
          home: AppUpdateGate(
            service: service,
            autoCheckDelay: Duration.zero,
            child: const Scaffold(body: Text('HOME')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(service.checkCount, 1);
      expect(find.text('Update available v4.0.1'), findsOneWidget);
      expect(find.text('Fix map jump & add updater'), findsOneWidget);

      await tester.tap(find.text('Ignore'));
      await tester.pumpAndSettle();

      expect(service.ignoredVersionCode, 4000199);
      expect(find.text('Update available v4.0.1'), findsNothing);
      expect(find.text('HOME'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.android}),
  );

  testWidgets(
    'iOS does not trigger update check or dialog',
    (tester) async {
      final service = _FakeUpdateService(_sampleUpdate());

      await tester.pumpWidget(
        MaterialApp(
          home: AppUpdateGate(
            service: service,
            autoCheckDelay: Duration.zero,
            child: const Scaffold(body: Text('HOME')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(service.checkCount, 0);
      expect(find.text('Update available v4.0.1'), findsNothing);
      expect(find.text('HOME'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

  testWidgets(
    'macOS does not trigger update check or dialog',
    (tester) async {
      final service = _FakeUpdateService(_sampleUpdate());

      await tester.pumpWidget(
        MaterialApp(
          home: AppUpdateGate(
            service: service,
            autoCheckDelay: Duration.zero,
            child: const Scaffold(body: Text('HOME')),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      expect(service.checkCount, 0);
      expect(find.text('Update available v4.0.1'), findsNothing);
      expect(find.text('HOME'), findsOneWidget);
    },
    variant: const TargetPlatformVariant({TargetPlatform.macOS}),
  );
}
