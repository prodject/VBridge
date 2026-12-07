package com.prodject.vbridge.android

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import androidx.core.content.FileProvider
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import org.json.JSONArray
import java.io.ByteArrayOutputStream
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.security.MessageDigest

internal data class AndroidUpdate(val version: String, val build: Long, val url: String, val size: Long, val digest: String?)

internal object AppUpdates {
    private const val MAX_APK = 300L * 1024 * 1024
    private val assetName = Regex("^vbridge-android-([0-9]+(?:\\.[0-9]+){1,2})-([0-9]+)\\.apk$")

    // List releases rather than /latest: this project publishes pre-releases,
    // and a newer Apple release may not have its Android asset attached yet.
    suspend fun findUpdate(): AndroidUpdate? {
        val connection = connect("https://api.github.com/repos/prodject/VBridge/releases?per_page=30", "application/vnd.github+json")
        val body = try {
            connection.inputStream.use { input ->
                val output = ByteArrayOutputStream()
                val buffer = ByteArray(16384)
                while (true) {
                    currentCoroutineContext().ensureActive()
                    val count = input.read(buffer)
                    if (count < 0) break
                    check(output.size() + count <= 4 * 1024 * 1024) { appText(R.string.update_response_too_large) }
                    output.write(buffer, 0, count)
                }
                output.toString("UTF-8")
            }
        } finally { connection.disconnect() }
        val releases = JSONArray(body)
        val candidates = mutableListOf<AndroidUpdate>()
        for (i in 0 until releases.length()) {
            val release = releases.getJSONObject(i)
            if (release.optBoolean("draft")) continue
            val assets = release.optJSONArray("assets") ?: continue
            for (j in 0 until assets.length()) {
                val asset = assets.getJSONObject(j)
                val match = assetName.matchEntire(asset.optString("name")) ?: continue
                if (asset.optString("state") != "uploaded") continue
                val run = match.groupValues[2].toLongOrNull() ?: continue
                if (run <= 0 || run > Int.MAX_VALUE - 1000000L) continue
                val build = 1000000L + run
                if (build <= BuildConfig.VERSION_CODE.toLong()) continue
                val url = asset.optString("browser_download_url")
                if (!url.startsWith("https://github.com/prodject/VBridge/releases/download/")) continue
                val size = asset.optLong("size")
                if (size <= 0 || size > MAX_APK) continue
                val releaseVersion = Regex("^vbridge-([0-9]+\\.[0-9]+)-").find(release.optString("tag_name"))?.groupValues?.get(1)
                val digest = asset.optString("digest").takeIf { it.matches(Regex("sha256:[0-9a-fA-F]{64}")) }
                candidates += AndroidUpdate(releaseVersion ?: match.groupValues[1], build, url, size, digest)
            }
        }
        return candidates.maxByOrNull { it.build }
    }

    suspend fun download(context: Context, update: AndroidUpdate, progress: suspend (Int) -> Unit): File {
        val directory = File(context.cacheDir, "updates").apply { check(mkdirs() || isDirectory) }
        val partial = File.createTempFile("download-", ".apk", directory)
        val apk = File(directory, "update-${update.build}.apk")
        var connection: HttpURLConnection? = null
        try {
            val active = connect(update.url, "application/octet-stream")
            connection = active
            val hash = MessageDigest.getInstance("SHA-256")
            var received = 0L
            var lastPercent = -1
            active.inputStream.use { input ->
                partial.outputStream().use { output ->
                    val buffer = ByteArray(65536)
                    while (true) {
                        currentCoroutineContext().ensureActive()
                        val count = input.read(buffer)
                        if (count < 0) break
                        received += count
                        check(received <= update.size && received <= MAX_APK) { appText(R.string.update_invalid_size) }
                        hash.update(buffer, 0, count)
                        output.write(buffer, 0, count)
                        val percent = (received * 100 / update.size).toInt().coerceIn(0, 99)
                        if (percent != lastPercent) { lastPercent = percent; progress(percent) }
                    }
                }
            }
            check(received == update.size) { appText(R.string.update_incomplete) }
            if (update.digest != null) {
                val digest = hash.digest().joinToString("") { "%02x".format(it.toInt() and 255) }
                check(digest.equals(update.digest.substringAfter(':'), ignoreCase = true)) { appText(R.string.update_checksum_failed) }
            }
            currentCoroutineContext().ensureActive()
            verify(context, partial, update.build)
            check(!apk.exists() || apk.delete()) { appText(R.string.update_replace_failed) }
            check(partial.renameTo(apk)) { appText(R.string.update_save_failed) }
            progress(100)
            return apk
        } finally { connection?.disconnect(); partial.delete() }
    }

    @Suppress("DEPRECATION")
    private fun verify(context: Context, file: File, expectedBuild: Long) {
        val flags = if (Build.VERSION.SDK_INT >= 28) PackageManager.GET_SIGNING_CERTIFICATES else PackageManager.GET_SIGNATURES
        val archive = context.packageManager.getPackageArchiveInfo(file.absolutePath, flags)
            ?: error(appText(R.string.update_read_failed))
        val installed = context.packageManager.getPackageInfo(context.packageName, flags)
        val code = if (Build.VERSION.SDK_INT >= 28) archive.longVersionCode else archive.versionCode.toLong()
        check(archive.packageName == context.packageName && code == expectedBuild && code > BuildConfig.VERSION_CODE) { appText(R.string.update_incompatible) }
        val oldSignatures = if (Build.VERSION.SDK_INT >= 28) installed.signingInfo?.apkContentsSigners else installed.signatures
        val newSignatures = if (Build.VERSION.SDK_INT >= 28) archive.signingInfo?.apkContentsSigners else archive.signatures
        check(!oldSignatures.isNullOrEmpty() && !newSignatures.isNullOrEmpty() && oldSignatures.toSet() == newSignatures.toSet()) {
            appText(R.string.update_signature_mismatch)
        }
    }

    fun installIntent(context: Context, file: File): Intent {
        check(file.parentFile?.canonicalFile == File(context.cacheDir, "updates").canonicalFile &&
            file.name.matches(Regex("update-[0-9]+\\.apk")) && file.isFile) { appText(R.string.update_apk_unavailable) }
        val uri = FileProvider.getUriForFile(context, "${context.packageName}.updates", file)
        return Intent(Intent.ACTION_VIEW).setDataAndType(uri, "application/vnd.android.package-archive")
            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }

    private fun connect(address: String, accept: String): HttpURLConnection {
        var url = URL(address)
        repeat(6) {
            check(url.protocol == "https" && (url.host == "api.github.com" || url.host == "github.com" || url.host.endsWith(".githubusercontent.com"))) { appText(R.string.update_url_unsupported) }
            val connection = (url.openConnection() as HttpURLConnection).apply {
                connectTimeout = 15000; readTimeout = 20000; instanceFollowRedirects = false
                setRequestProperty("User-Agent", "VBridge-Android/${BuildConfig.VERSION_NAME}")
                setRequestProperty("Accept", accept)
            }
            val status = try { connection.responseCode } catch (e: Exception) { connection.disconnect(); throw e }
            if (status in listOf(301, 302, 303, 307, 308)) {
                val location = connection.getHeaderField("Location")
                connection.disconnect()
                check(!location.isNullOrBlank()) { appText(R.string.update_redirect_invalid) }
                url = URL(url, location)
            } else {
                if (status != 200) { connection.disconnect(); error(appText(R.string.update_http_error, status)) }
                return connection
            }
        }
        error(appText(R.string.update_redirects_exceeded))
    }
}
