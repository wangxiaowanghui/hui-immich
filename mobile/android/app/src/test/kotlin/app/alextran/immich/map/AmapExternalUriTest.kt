package app.alextran.immich.map

import com.amap.api.maps.model.LatLng
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.net.URLEncoder

class AmapExternalUriTest {
  @Test
  fun preservesCamelCaseViewMapAndConvertsChinaCoordinatesToGcj02() {
    val wgsLat = 39.908823
    val wgsLon = 116.397470
    val expected = CoordinateConverter.wgs84ToGcj02(LatLng(wgsLat, wgsLon))
    val uri = buildExternalAmapUri(wgsLat, wgsLon, "上海市, 中国")
    val encodedLabel = URLEncoder.encode("上海市, 中国", "UTF-8").replace("+", "%20")

    assertTrue("URI must start with androidamap://viewMap?", uri.startsWith("androidamap://viewMap?"))
    assertFalse("URI must not lowercase viewMap", uri.startsWith("androidamap://viewmap?"))
    assertTrue("URI must declare dev=0 for GCJ-02 coordinates", uri.endsWith("&dev=0"))
    assertTrue("URI must carry UTF-8 encoded Chinese label", uri.contains("poiname=$encodedLabel"))
    assertTrue("URI must carry converted GCJ-02 lat", uri.contains("lat=${expected.latitude}"))
    assertTrue("URI must carry converted GCJ-02 lon", uri.contains("lon=${expected.longitude}"))
    assertTrue("China WGS-84 must differ from GCJ-02", kotlin.math.abs(expected.latitude - wgsLat) > 0.0001)
  }

  @Test
  fun fallsBackToCoordinateLabelAndLeavesOverseasCoordinatesUnchanged() {
    val lat = 37.7749
    val lon = -122.4194
    val uri = buildExternalAmapUri(lat, lon, "   ")
    val encodedCoords = URLEncoder.encode("37.774900,-122.419400", "UTF-8").replace("+", "%20")

    assertTrue(uri.startsWith("androidamap://viewMap?"))
    assertTrue(uri.contains("poiname=$encodedCoords"))
    assertEquals(
      "androidamap://viewMap?sourceApplication=Immich&poiname=$encodedCoords&lat=$lat&lon=$lon&dev=0",
      uri,
    )
  }
}
