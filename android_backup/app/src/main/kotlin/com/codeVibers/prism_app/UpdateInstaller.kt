package com.codeVibers.prism_app

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.util.Log
import androidx.core.content.FileProvider
import androidx.core.content.pm.PackageInfoCompat
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException

class PrismUpdateFileProvider : FileProvider()

internal class UpdateInstaller(private val activity: Activity) {
    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, "com.codeVibers.prism_app/update")
            .setMethodCallHandler { call, result ->
                if (call.method == "installUpdate") {
                    installUpdate(call, result)
                } else {
                    result.notImplemented()
                }
            }
    }

    private fun installUpdate(call: MethodCall, result: MethodChannel.Result) {
        val versionCode = call.argument<Number>("versionCode")?.toLong()
        if (call.argument<String>("fileName") != apkName || versionCode == null || versionCode <= 0) {
            result.error("INVALID_UPDATE", "Invalid update arguments.", null)
            return
        }

        try {
            val updates = File(activity.cacheDir.canonicalFile, "updates")
            val apk = File(updates, apkName)
            if (!apk.isFile || apk.canonicalFile != apk || !isNewerPrismApk(apk, versionCode)) {
                result.error("INVALID_UPDATE", "The APK does not match a newer PRiSM release.", null)
                return
            }

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
                !activity.packageManager.canRequestPackageInstalls()
            ) {
                activity.startActivity(
                    Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.fromParts("package", activity.packageName, null),
                    ),
                )
                result.error("INSTALL_PERMISSION_REQUIRED", "Allow installs from PRiSM, then retry.", null)
                return
            }

            val uri = FileProvider.getUriForFile(activity, "${activity.packageName}.updates", apk)
            activity.startActivity(
                Intent(Intent.ACTION_VIEW)
                    .setDataAndType(uri, "application/vnd.android.package-archive")
                    .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION),
            )
            result.success(null)
        } catch (error: ActivityNotFoundException) {
            reportInstallerError(result, error)
        } catch (error: SecurityException) {
            reportInstallerError(result, error)
        } catch (error: IllegalArgumentException) {
            reportInstallerError(result, error)
        } catch (error: IOException) {
            reportInstallerError(result, error)
        } catch (error: PackageManager.NameNotFoundException) {
            reportInstallerError(result, error)
        }
    }

    @Suppress("DEPRECATION")
    private fun isNewerPrismApk(apk: File, expectedVersion: Long): Boolean {
        val manager = activity.packageManager
        val archive = manager.getPackageArchiveInfo(apk.path, 0) ?: return false
        if (archive.packageName != activity.packageName) return false

        val installed = manager.getPackageInfo(activity.packageName, 0)
        val apkVersion = PackageInfoCompat.getLongVersionCode(archive)
        return apkVersion == expectedVersion &&
            apkVersion > PackageInfoCompat.getLongVersionCode(installed)
    }

    private fun reportInstallerError(result: MethodChannel.Result, error: Exception) {
        Log.w("PRiSMAppUpdate", "Could not open the APK installer.", error)
        result.error("INSTALL_UNAVAILABLE", "Could not open the Android installer.", null)
    }

    private companion object {
        const val apkName = "prism-update.apk"
    }
}
