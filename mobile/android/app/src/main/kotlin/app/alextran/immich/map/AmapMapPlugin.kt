package app.alextran.immich.map

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import app.alextran.immich.BuildConfig
import com.amap.api.maps.model.LatLng
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.net.URLEncoder
import java.util.Locale

internal fun buildExternalAmapUri(latitude: Double, longitude: Double, label: String? = null): String {
  val gcj02 = CoordinateConverter.wgs84ToGcj02(LatLng(latitude, longitude))
  val trimmedLabel = label?.trim()
  val poiName =
    if (!trimmedLabel.isNullOrEmpty()) {
      trimmedLabel
    } else {
      String.format(Locale.US, "%.6f,%.6f", latitude, longitude)
    }
  val encodedPoiName = URLEncoder.encode(poiName, "UTF-8").replace("+", "%20")
  return "androidamap://viewMap?sourceApplication=Immich&poiname=$encodedPoiName&lat=${gcj02.latitude}&lon=${gcj02.longitude}&dev=0"
}

object AmapMapPlugin {
  private const val CONFIG_CHANNEL = "immich/amap_config"
  private const val VIEW_TYPE = "immich/amap"
  private const val AMAP_PACKAGE = "com.autonavi.minimap"

  fun register(context: Context, flutterEngine: FlutterEngine) {
    val messenger = flutterEngine.dartExecutor.binaryMessenger
    MethodChannel(messenger, CONFIG_CHANNEL).setMethodCallHandler { call, result ->
      when (call.method) {
        "isConfigured" -> result.success(BuildConfig.AMAP_CONFIGURED)
        "openExternalMap" -> {
          val latitude = call.argument<Double>("latitude")
          val longitude = call.argument<Double>("longitude")
          val label = call.argument<String>("label")
          if (latitude == null || longitude == null) {
            result.success(false)
            return@setMethodCallHandler
          }
          result.success(openExternalMap(context, latitude, longitude, label))
        }
        else -> result.notImplemented()
      }
    }
    flutterEngine.platformViewsController.registry.registerViewFactory(
      VIEW_TYPE,
      AmapMapViewFactory(context, messenger),
    )
  }

  private fun openExternalMap(
    context: Context,
    latitude: Double,
    longitude: Double,
    label: String?,
  ): Boolean {
    return try {
      val uri = Uri.parse(buildExternalAmapUri(latitude, longitude, label))
      val intent =
        Intent(Intent.ACTION_VIEW, uri).apply {
          addCategory(Intent.CATEGORY_DEFAULT)
          setPackage(AMAP_PACKAGE)
          addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
      context.startActivity(intent)
      true
    } catch (_: ActivityNotFoundException) {
      false
    } catch (_: Exception) {
      false
    }
  }
}
