import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/widgets/asset_viewer/detail_panel/exif_map.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('immich/amap_config');

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });

  test('formatExifLocationLabel deduplicates city/state/country and falls back to coordinates', () {
    const shanghai = ExifInfo(
      latitude: 31.230416,
      longitude: 121.473701,
      city: '上海市',
      state: '上海市',
      country: '中国',
    );
    expect(formatExifLocationLabel(shanghai), '上海市, 中国');

    const coordsOnly = ExifInfo(latitude: 39.908823, longitude: 116.397470);
    expect(formatExifLocationLabel(coordsOnly), '39.908823,116.397470');
  });

  test('openExternalAmap invokes native channel with coordinates and label', () async {
    MethodCall? captured;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      captured = call;
      return true;
    });

    final ok = await openExternalAmap(39.908823, 116.397470, label: '北京市, 中国');

    expect(ok, isTrue);
    expect(captured?.method, 'openExternalMap');
    expect(captured?.arguments, {
      'latitude': 39.908823,
      'longitude': 116.397470,
      'label': '北京市, 中国',
    });
  });

  test('openExternalAmap returns false when native channel fails or throws', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
      throw PlatformException(code: 'UNAVAILABLE');
    });

    expect(await openExternalAmap(39.908823, 116.397470), isFalse);
  });

  test('geo fallback does not create an invalid authority URI', () {
    final uri = buildGeoCoordinatesUri(39.908823, 116.397470);

    expect(uri.scheme, 'geo');
    expect(uri.hasAuthority, isFalse);
    expect(uri.path, '39.908823,116.39747');
    expect(uri.queryParameters['z'], '16');
    expect(uri.queryParameters['q'], '39.908823,116.39747');
  });
}
