// Atelier 模块的原生侧（F044；T057 自 atelier-go legacy 02616953d 迁入 dsh-go 分叉，ATELIER_PATCHES 补丁 11 在 DshFlutterEngine 注册）。
package io.github.qiaozhi.ateliergo

import android.content.ContentValues
import android.content.Context
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel
import java.io.File

/**
 * 产物下载（F044 FR-007）：通道 `orkest_go/downloads`，把字节存进系统「下载」目录。Android 10+ 走 MediaStore（不需要存储权限）；
 * 8–9 没有 MediaStore.Downloads，退回应用自己的外部「下载」目录（同样不需要权限）。legacy 里挂在 MainActivity 上，
 * 迁入后是引擎级插件：只用应用 Context，不改 dsh-go 的 MainActivity。
 */
class DownloadsPlugin : FlutterPlugin {
    private var channel: MethodChannel? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        val app = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also {
            it.setMethodCallHandler { call, result ->
                if (call.method != "save") return@setMethodCallHandler result.notImplemented()
                val name = call.argument<String>("name") ?: return@setMethodCallHandler result.error("args", "缺 name", null)
                val bytes = call.argument<ByteArray>("bytes") ?: return@setMethodCallHandler result.error("args", "缺 bytes", null)
                val mime = call.argument<String>("mime") ?: "application/octet-stream"
                try {
                    result.success(save(app, name, bytes, mime))
                } catch (e: Exception) {
                    result.error("io", e.message ?: e.toString(), null)
                }
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    private fun save(ctx: Context, name: String, bytes: ByteArray, mime: String): String {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, name)
                put(MediaStore.Downloads.MIME_TYPE, mime)
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val resolver = ctx.contentResolver
            val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: throw IllegalStateException("MediaStore 拒绝新建")
            try {
                resolver.openOutputStream(uri)?.use { it.write(bytes) } ?: throw IllegalStateException("打不开输出流")
                values.clear()
                values.put(MediaStore.Downloads.IS_PENDING, 0)
                resolver.update(uri, values, null, null)
            } catch (e: Exception) {
                resolver.delete(uri, null, null)
                throw e
            }
            return "下载/$name"
        }
        val dir = ctx.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS) ?: ctx.filesDir
        val f = File(dir, name)
        f.writeBytes(bytes)
        return f.absolutePath
    }

    companion object {
        private const val CHANNEL = "orkest_go/downloads"
    }
}
