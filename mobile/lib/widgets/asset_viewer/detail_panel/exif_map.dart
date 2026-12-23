import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:immich_mobile/domain/models/exif.model.dart';
import 'package:immich_mobile/utils/debug_print.dart';
import 'package:immich_mobile/widgets/map/map_thumbnail.dart';
import 'package:maplibre_gl/maplibre_gl.dart';
import 'package:url_launcher/url_launcher.dart';

const MethodChannel _amapConfigChannel = MethodChannel('immich/amap_config');

class ExifMap extends StatelessWidget {
  final ExifInfo exifInfo;
  // TODO: Pass in a BaseAsset instead of the ID and thumbhash when removing old timeline
  // This is currently structured this way because of the old timeline implementation
  // reusing this component
  final String? markerId;
  final String? markerAssetThumbhash;
  final MapCreatedCallback? onMapCreated;

  const ExifMap({
    super.key,
    required this.exifInfo,
    this.markerAssetThumbhash,
    this.markerId = 'marker',
    this.onMapCreated,
  });

  @override
  Widget build(BuildContext context) {
    final hasCoordinates = exifInfo.hasCoordinates;
    Future<void> openCoordinates() async {
      if (!hasCoordinates) {
        return;
      }

      final double latitude = exifInfo.latitude!;
      final double longitude = exifInfo.longitude!;
      final label = formatExifLocationLabel(exifInfo);

      const zoomLevel = 16;

      if (Platform.isAndroid) {
        if (await openExternalAmap(latitude, longitude, label: label)) {
          return;
        }
        if (await _tryLaunch(buildGeoCoordinatesUri(latitude, longitude))) {
          return;
        }
      } else if (Platform.isIOS) {
        final params = {'ll': '$latitude,$longitude', 'q': '$latitude,$longitude', 'z': '$zoomLevel'};
        final Uri uri = Uri.https('maps.apple.com', '/', params);
        if (await _tryLaunch(uri)) {
          return;
        }
      }

      await _tryLaunch(
        Uri(
          scheme: 'https',
          host: 'www.openstreetmap.org',
          queryParameters: {'mlat': '$latitude', 'mlon': '$longitude'},
          fragment: 'map=$zoomLevel/$latitude/$longitude',
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        return MapThumbnail(
          centre: LatLng(exifInfo.latitude ?? 0, exifInfo.longitude ?? 0),
          height: 150,
          width: constraints.maxWidth,
          zoom: 12.0,
          assetMarkerRemoteId: markerId,
          assetThumbhash: markerAssetThumbhash,
          onTap: (tapPosition, latLong) async {
            await openCoordinates();
          },
          onCreated: onMapCreated,
        );
      },
    );
  }
}

String formatExifLocationLabel(ExifInfo exifInfo) {
  final parts = <String>[];
  for (final raw in [exifInfo.city, exifInfo.state, exifInfo.country]) {
    final value = raw?.trim();
    if (value != null && value.isNotEmpty && !parts.contains(value)) {
      parts.add(value);
    }
  }
  if (parts.isNotEmpty) {
    return parts.join(', ');
  }
  final latitude = exifInfo.latitude;
  final longitude = exifInfo.longitude;
  if (latitude != null && longitude != null) {
    return '${latitude.toStringAsFixed(6)},${longitude.toStringAsFixed(6)}';
  }
  return '';
}

/// Opens the AMap Android app via native Intent so `androidamap://viewMap`
/// keeps its case-sensitive host and carries GCJ-02 coordinates.
Future<bool> openExternalAmap(double latitude, double longitude, {String? label}) async {
  try {
    final launched = await _amapConfigChannel.invokeMethod<bool>('openExternalMap', {
      'latitude': latitude,
      'longitude': longitude,
      'label': label,
    });
    return launched ?? false;
  } catch (error) {
    dPrint(() => 'Cannot open AMap via native intent ($error)');
    return false;
  }
}

Uri buildGeoCoordinatesUri(double latitude, double longitude) =>
    Uri.parse('geo:$latitude,$longitude?z=16&q=$latitude,$longitude');

Future<bool> _tryLaunch(Uri uri) async {
  try {
    if (!await canLaunchUrl(uri)) {
      return false;
    }
    dPrint(() => 'Opening Map Uri: $uri');
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (error) {
    dPrint(() => 'Cannot open Map Uri: $uri ($error)');
    return false;
  }
}
