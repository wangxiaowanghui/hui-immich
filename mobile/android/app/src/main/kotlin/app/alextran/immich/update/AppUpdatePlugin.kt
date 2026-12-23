package app.alextran.immich.update

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File

object AppUpdatePlugin {
  private const val CHANNEL = "immich/app_update"
  private const val UPDATES_SUBDIR = "app_updates"
  private const val APK_MIME_TYPE = "application/vnd.android.package-archive"

  fun register(context: Context, flutterEngine: FlutterEngine) {
    val messenger = flutterEngine.dartExecutor.binaryMessenger
    MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
      when (call.method) {
        "canRequestPackageInstalls" -> result.success(canRequestPackageInstalls(context))
        "openUnknownSourcesSettings" -> result.success(openUnknownSourcesSettings(context))
        "getUpdateCacheDir" -> {
          val dir = getUpdateCacheDir(context)
          result.success(dir.absolutePath)
        }
        "cleanupOldApks" -> {
          cleanupOldApks(context)
          result.success(true)
        }
        "installApk" -> {
          val path = call.argument<String>("path")
          if (path.isNullOrBlank()) {
            result.error("INVALID_ARGS", "APK path is required", null)
            return@setMethodCallHandler
          }
          try {
            val ok = installApk(context, path)
            result.success(ok)
          } catch (e: Exception) {
            result.error("INSTALL_FAILED", e.message, null)
          }
        }
        else -> result.notImplemented()
      }
    }
  }

  private fun canRequestPackageInstalls(context: Context): Boolean {
    return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
      context.packageManager.canRequestPackageInstalls()
    } else {
      true
    }
  }

  private fun openUnknownSourcesSettings(context: Context): Boolean {
    return try {
      if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
        val intent =
          Intent(
            Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
            Uri.parse("package:${context.packageName}"),
          ).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
          }
        context.startActivity(intent)
        true
      } else {
        true
      }
    } catch (_: Exception) {
      false
    }
  }

  private fun getUpdateCacheDir(context: Context): File {
    val baseDir = context.externalCacheDir ?: context.cacheDir
    return File(baseDir, UPDATES_SUBDIR).apply { mkdirs() }
  }

  private fun cleanupOldApks(context: Context) {
    val dirs =
      listOfNotNull(
        context.externalCacheDir?.let { File(it, UPDATES_SUBDIR) },
        File(context.cacheDir, UPDATES_SUBDIR),
      )
    for (dir in dirs) {
      if (!dir.isDirectory) continue
      dir.listFiles()?.forEach { file ->
        val name = file.name.lowercase()
        if (file.isFile && (name.endsWith(".apk") || name.endsWith(".part"))) {
          runCatching { file.delete() }
        }
      }
    }
  }

  private fun installApk(context: Context, path: String): Boolean {
    val allowedDir = getUpdateCacheDir(context).canonicalFile
    val targetFile = File(path).canonicalFile
    if (!targetFile.isFile) {
      throw IllegalArgumentException("APK file does not exist")
    }
    if (!targetFile.path.startsWith(allowedDir.path + File.separator)) {
      throw SecurityException("APK path must be inside app_updates cache directory")
    }
    val authority = "${context.packageName}.appupdate.fileprovider"
    val contentUri = FileProvider.getUriForFile(context, authority, targetFile)
    val intent =
      Intent(Intent.ACTION_VIEW).apply {
        setDataAndType(contentUri, APK_MIME_TYPE)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
      }
    context.startActivity(intent)
    return true
  }
}
