// Atelier 模块的原生侧（F044；T057 自 atelier-go legacy 02616953d 迁入 dsh-go 分叉，ATELIER_PATCHES 补丁 11 在 DshFlutterEngine 注册）。
package io.github.qiaozhi.ateliergo.voice

import android.Manifest
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.speech.RecognitionListener
import android.speech.RecognitionService
import android.speech.RecognizerIntent
import android.speech.SpeechRecognizer
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry

/**
 * 语音输入的原生侧（F044 T017，FR-011）：通道 `orkest_go/voice` 与事件 `orkest_go/voice/events`，Dart 侧是
 * lib/voice/voice_platform.dart。参照 dsh-go@53dc28a2 的 voice/VoicePlugin.kt 新写（去掉麦克风仲裁、诊断与流式 PCM 分接）。
 *
 * 两种听法，一次只有一个：
 * - `startRecognizer`：系统 [SpeechRecognizer]（它自己录音）；`stop` 请它给出最终文本，文本经事件 `final` 回来。
 * - `startRecorder`：16 kHz 单声道 PCM16（[PcmRecorder]，只在内存里，不落盘，NFR-004）；`stop` 直接返回 PCM 字节。
 *
 * 方法：capabilities、requestPermission（granted / denied / blocked）、startRecognizer、startRecorder、stop、cancel。
 * 事件（带 `session`）：partial、final、error（code）、end。只做识别，不做语音合成（FR-012 已删除）。
 */
class VoicePlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler, EventChannel.StreamHandler,
    PluginRegistry.RequestPermissionsResultListener {

    private lateinit var app: Context
    private var methods: MethodChannel? = null
    private var events: EventChannel? = null
    private var sink: EventChannel.EventSink? = null
    private var activity: ActivityPluginBinding? = null
    private var pendingPermission: MethodChannel.Result? = null
    private val main = Handler(Looper.getMainLooper())

    private var recognizer: SpeechRecognizer? = null
    private var recorder: PcmRecorder? = null

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        app = binding.applicationContext
        methods = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
        events = EventChannel(binding.binaryMessenger, EVENTS).also { it.setStreamHandler(this) }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        methods?.setMethodCallHandler(null)
        events?.setStreamHandler(null)
        methods = null
        events = null
        sink = null
        releaseAll()
    }

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding
        binding.addRequestPermissionsResultListener(this)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        activity?.removeRequestPermissionsResultListener(this)
        activity = null
        pendingPermission?.success("denied")
        pendingPermission = null
        releaseAll()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "capabilities" -> {
                val available = hasDefaultRecognizer()
                result.success(mapOf(
                    "recognizer" to available,
                    "recognizerUnavailable" to if (available) null else DEFAULT_RECOGNIZER_UNAVAILABLE,
                ))
            }
            "requestPermission" -> requestPermission(result)
            "startRecognizer" -> startRecognizer(sessionOf(call), call.argument<String>("language"), call.argument<Boolean>("live") == true, result)
            "startRecorder" -> startRecorder(
                call.argument<Number>("maxSeconds")?.toInt() ?: MAX_SECONDS,
                sessionOf(call),
                call.argument<Boolean>("live") == true,
                call.argument<Boolean>("streamPcm") == true,
                result,
            )
            "stop" -> stop(result)
            "cancel" -> {
                releaseAll()
                result.success(null)
            }
            else -> result.notImplemented()
        }
    }

    private fun sessionOf(call: MethodCall): Long = call.argument<Number>("session")?.toLong() ?: 0L

    private fun hasPermission(): Boolean =
        app.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun requestPermission(result: MethodChannel.Result) {
        if (hasPermission()) return result.success("granted")
        val host = activity?.activity ?: return result.success("denied")
        if (pendingPermission != null) return result.error("busy", "a permission request is open", null)
        pendingPermission = result
        host.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQ_PERMISSION)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray): Boolean {
        if (requestCode != REQ_PERMISSION) return false
        val result = pendingPermission ?: return true
        pendingPermission = null
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        val host = activity?.activity
        result.success(
            when {
                granted -> "granted"
                // 拒绝且「不再询问」：只能去系统设置里打开。
                host != null && !host.shouldShowRequestPermissionRationale(Manifest.permission.RECORD_AUDIO) -> "blocked"
                else -> "denied"
            },
        )
        return true
    }

    // ── 系统听写 ──────────────────────────────────────────────────────────────

    // SpeechRecognizer.isRecognitionAvailable 只确认有可发现的服务。默认调用还需要系统选中其中一个。
    private fun hasDefaultRecognizer(): Boolean {
        val configured = Settings.Secure.getString(app.contentResolver, VOICE_RECOGNITION_SERVICE)
        val selected = configured?.let(ComponentName::unflattenFromString) ?: return false
        val intent = Intent(RecognitionService.SERVICE_INTERFACE).setPackage(selected.packageName)
        return app.packageManager.queryIntentServices(intent, 0).any { candidate ->
            val info = candidate.serviceInfo ?: return@any false
            info.enabled && info.exported && ComponentName(info.packageName, info.name) == selected
        }
    }

    private fun startRecognizer(session: Long, language: String?, live: Boolean, result: MethodChannel.Result) {
        releaseAll()
        if (!hasPermission()) return result.error("permission", "microphone permission required", null)
        if (!hasDefaultRecognizer()) return result.error(DEFAULT_RECOGNIZER_UNAVAILABLE, null, null)
        val context: Context = activity?.activity ?: app
        val created = try {
            SpeechRecognizer.createSpeechRecognizer(context)
        } catch (e: Exception) {
            return result.error("recognizer", e.message ?: "could not create recognizer", null)
        }
        recognizer = created
        val intent = Intent(RecognizerIntent.ACTION_RECOGNIZE_SPEECH).apply {
            putExtra(RecognizerIntent.EXTRA_LANGUAGE_MODEL, RecognizerIntent.LANGUAGE_MODEL_FREE_FORM)
            putExtra(RecognizerIntent.EXTRA_PARTIAL_RESULTS, true)
            putExtra(RecognizerIntent.EXTRA_MAX_RESULTS, 1)
            putExtra(RecognizerIntent.EXTRA_CALLING_PACKAGE, app.packageName)
            val silence = if (live) 2000L else 5000L
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_COMPLETE_SILENCE_LENGTH_MILLIS, silence)
            putExtra(RecognizerIntent.EXTRA_SPEECH_INPUT_POSSIBLY_COMPLETE_SILENCE_LENGTH_MILLIS, silence)
            if (!language.isNullOrEmpty()) putExtra(RecognizerIntent.EXTRA_LANGUAGE, language)
        }
        try {
            created.setRecognitionListener(Listener(created, session, live))
            created.startListening(intent)
        } catch (e: Exception) {
            releaseRecognizer()
            return result.error("recognizer", e.message ?: "could not start recognizer", null)
        }
        result.success(null)
    }

    /** 一个识别器的回调；被替换之后的旧回调不再上报。 */
    private inner class Listener(private val owner: SpeechRecognizer, private val session: Long, private val live: Boolean) : RecognitionListener {
        private fun current() = recognizer === owner

        override fun onReadyForSpeech(params: Bundle?) {}
        private var began = false

        override fun onBeginningOfSpeech() {
            began = true
            if (live && current()) emit(session, mapOf("type" to "speech"))
        }

        override fun onRmsChanged(rmsdB: Float) {
            if (live && began && current() && rmsdB >= 2f) emit(session, mapOf("type" to "speech"))
        }
        override fun onBufferReceived(buffer: ByteArray?) {}
        override fun onEndOfSpeech() {}
        override fun onEvent(eventType: Int, params: Bundle?) {}

        override fun onError(error: Int) {
            if (!current()) return
            emit(session, mapOf("type" to "error", "code" to error))
            releaseRecognizer()
            emit(session, mapOf("type" to "end"))
        }

        override fun onResults(results: Bundle?) {
            if (!current()) return
            emit(session, mapOf("type" to "final", "text" to firstText(results)))
            releaseRecognizer()
            emit(session, mapOf("type" to "end"))
        }

        override fun onPartialResults(partialResults: Bundle?) {
            if (!current()) return
            val text = firstText(partialResults)
            if (text.isNotEmpty()) emit(session, mapOf("type" to "partial", "text" to text))
        }
    }

    private fun firstText(bundle: Bundle?): String =
        bundle?.getStringArrayList(SpeechRecognizer.RESULTS_RECOGNITION)?.firstOrNull()?.trim() ?: ""

    private fun releaseRecognizer() {
        val r = recognizer ?: return
        recognizer = null
        try {
            r.cancel()
        } catch (e: Exception) {
        }
        try {
            r.destroy()
        } catch (e: Exception) {
        }
    }

    // ── 录音（本机模型 / 云端识别） ─────────────────────────────────────────────

    private fun startRecorder(maxSeconds: Int, session: Long, live: Boolean, streamPcm: Boolean, result: MethodChannel.Result) {
        releaseAll()
        if (!hasPermission()) return result.error("permission", "microphone permission required", null)
        val r = PcmRecorder(
            maxSeconds.coerceIn(1, MAX_SECONDS),
            onSilence = if (live) ({ emit(session, mapOf("type" to "silence")) }) else null,
            onPcm = if (streamPcm) ({ frame -> emit(session, mapOf("type" to "pcm", "bytes" to frame)) }) else null,
        )
        val started = try {
            r.start()
        } catch (e: Exception) {
            false
        }
        if (!started) {
            r.discard()
            return result.error("audio", "the microphone could not be opened", null)
        }
        recorder = r
        result.success(null)
    }

    private fun stop(result: MethodChannel.Result) {
        recognizer?.let { current ->
            try {
                current.stopListening()
            } catch (e: Exception) {
                releaseRecognizer()
                return result.error("recognizer", e.message ?: "could not stop recognizer", null)
            }
            return result.success(null)
        }
        val r = recorder ?: return result.success(null)
        recorder = null
        // 等录音线程收尾、必要时重采样：放到后台线程，结果回主线程。
        Thread {
            val pcm = try {
                r.finish()
            } catch (e: Exception) {
                null
            }
            main.post {
                if (pcm == null) result.error("audio", "could not finish recording", null) else result.success(pcm)
            }
        }.start()
    }

    private fun releaseAll() {
        releaseRecognizer()
        val r = recorder ?: return
        recorder = null
        Thread { r.discard() }.start()
    }

    private fun emit(session: Long, event: Map<String, Any?>) {
        main.post { sink?.success(event + ("session" to session)) }
    }

    companion object {
        private const val CHANNEL = "orkest_go/voice"
        private const val EVENTS = "orkest_go/voice/events"
        private const val REQ_PERMISSION = 4402
        private const val VOICE_RECOGNITION_SERVICE = "voice_recognition_service"
        private const val DEFAULT_RECOGNIZER_UNAVAILABLE = "default-recognizer-unavailable"

        /** DeepSeek 整段识别收 ≤ 120 s，留一点余量（本机模型同一上限）。 */
        private const val MAX_SECONDS = 118
    }
}
