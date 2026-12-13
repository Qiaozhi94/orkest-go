// Atelier 模块的原生侧（F044；T057 自 atelier-go legacy 02616953d 迁入 dsh-go 分叉，ATELIER_PATCHES 补丁 11 在 DshFlutterEngine 注册）。
package io.github.qiaozhi.ateliergo.voice

import android.annotation.SuppressLint
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.SystemClock
import io.github.ccch1mneyyy.dsh_app.nativemedia.SpeechGate
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.max

/**
 * 按住说话的录音（F044 T017，design §5「语音」）：16 kHz 单声道 PCM16LE，**只在内存里**（不写文件，NFR-004），
 * [finish] 交出字节后即清空自己的缓冲。设备不给 16 kHz 时按 48 / 44.1 kHz 录、交出前重采样。录满 [maxSeconds] 自行停止。
 * 参照 dsh-go@53dc28a2 的 voice/WavRecorder.kt 新写（不带 WAV 头、不分接流式 PCM、不报音量）。
 */
class PcmRecorder(
    private val maxSeconds: Int,
    private val onSilence: (() -> Unit)? = null,
    private val onPcm: ((ByteArray) -> Unit)? = null,
) {
    private var record: AudioRecord? = null
    private var thread: Thread? = null
    private var rate = TARGET_RATE
    private val pcm = ByteArrayOutputStream()

    @Volatile
    private var running = false

    @Volatile
    private var failure: IOException? = null

    /** 打开麦克风开始录；打不开返回 false。调用方先查过 RECORD_AUDIO。 */
    @SuppressLint("MissingPermission")
    fun start(): Boolean {
        val sources = intArrayOf(MediaRecorder.AudioSource.VOICE_RECOGNITION, MediaRecorder.AudioSource.MIC)
        for (source in sources) for (candidate in intArrayOf(TARGET_RATE, 48000, 44100)) {
            val min = AudioRecord.getMinBufferSize(candidate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT)
            if (min <= 0) continue
            val r = try {
                AudioRecord(source, candidate, AudioFormat.CHANNEL_IN_MONO, AudioFormat.ENCODING_PCM_16BIT, max(min, candidate / 5 * 2))
            } catch (e: Exception) {
                continue
            }
            if (r.state != AudioRecord.STATE_INITIALIZED) {
                r.release()
                continue
            }
            val started = try {
                r.startRecording()
                r.recordingState == AudioRecord.RECORDSTATE_RECORDING
            } catch (e: Exception) {
                false
            }
            if (!started) {
                r.release()
                continue
            }
            record = r
            rate = candidate
            running = true
            thread = Thread({ capture(r) }, "atelier-go-voice").also { it.start() }
            return true
        }
        return false
    }

    private fun capture(r: AudioRecord) {
        val frameSize = (rate * SpeechGate.FRAME_MS / 1000).toInt()
        val chunk = ShortArray(if (onSilence == null) frameSize * 3 else frameSize)
        val gate = if (onSilence == null) null else SpeechGate(endSilenceMilliseconds = 2000)
        var filled = 0
        val bytes = ByteBuffer.allocate(chunk.size * 2).order(ByteOrder.LITTLE_ENDIAN)
        val limit = maxSeconds.toLong() * rate
        var captured = 0L
        while (running) {
            val n = try {
                r.read(chunk, filled, chunk.size - filled)
            } catch (e: RuntimeException) {
                if (running) failure = IOException("could not read microphone", e)
                break
            }
            if (!running) break
            if (n < 0) {
                failure = IOException("could not read microphone ($n)")
                break
            }
            if (n == 0) continue
            filled += n
            if (gate != null && filled < chunk.size) continue
            val take = minOf(filled.toLong(), limit - captured).toInt()
            filled = 0
            bytes.clear()
            for (i in 0 until take) bytes.putShort(chunk[i])
            synchronized(pcm) { pcm.write(bytes.array(), 0, take * 2) }
            if (onPcm != null) {
                val portion = if (rate == TARGET_RATE) bytes.array().copyOf(take * 2) else {
                    val sampled = resample(chunk.copyOf(take), rate, TARGET_RATE)
                    ByteBuffer.allocate(sampled.size * 2).order(ByteOrder.LITTLE_ENDIAN).apply {
                        for (sample in sampled) putShort(sample)
                    }.array()
                }
                onPcm.invoke(portion)
            }
            if (gate?.consume(SpeechGate.levelOf(chunk, take), SystemClock.elapsedRealtime()) == SpeechGate.Edge.END) {
                onSilence?.invoke()
                break
            }
            captured += take
            if (captured >= limit) break
        }
        running = false
    }

    /** 停止并交出 16 kHz PCM16LE（可能为空）。 */
    fun finish(): ByteArray {
        stopCapture()
        failure?.let {
            wipe()
            throw it
        }
        val raw = synchronized(pcm) { pcm.toByteArray() }
        wipe()
        if (rate == TARGET_RATE || raw.size < 2) return raw
        val samples = ShortArray(raw.size / 2)
        ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(samples)
        raw.fill(0)
        val out = resample(samples, rate, TARGET_RATE)
        samples.fill(0)
        val buffer = ByteBuffer.allocate(out.size * 2).order(ByteOrder.LITTLE_ENDIAN)
        for (s in out) buffer.putShort(s)
        out.fill(0)
        return buffer.array()
    }

    /** 停止并丢掉录音。 */
    fun discard() {
        stopCapture()
        wipe()
    }

    private fun wipe() {
        synchronized(pcm) { pcm.reset() }
    }

    private fun stopCapture() {
        running = false
        val r = record
        record = null
        try {
            r?.stop()
        } catch (e: Exception) {
        }
        try {
            thread?.join(1000)
        } catch (e: InterruptedException) {
        }
        thread = null
        try {
            r?.release()
        } catch (e: Exception) {
        }
    }

    /** 每个输出样本取它对应的源区间平均（粗略低通后抽取）。 */
    private fun resample(input: ShortArray, from: Int, to: Int): ShortArray {
        val outLength = (input.size.toLong() * to / from).toInt()
        val out = ShortArray(outLength)
        val step = from.toDouble() / to
        for (i in 0 until outLength) {
            val start = (i * step).toInt()
            val end = minOf(input.size, max(start + 1, ((i + 1) * step).toInt()))
            var sum = 0L
            for (j in start until end) sum += input[j]
            out[i] = (sum / (end - start)).toInt().toShort()
        }
        return out
    }

    private companion object {
        const val TARGET_RATE = 16000
    }
}
