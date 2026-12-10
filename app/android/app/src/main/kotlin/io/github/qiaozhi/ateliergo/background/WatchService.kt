// Atelier 模块的原生侧（F044；T057 自 atelier-go legacy 02616953d 迁入 dsh-go 分叉，ATELIER_PATCHES 补丁 11 在 DshFlutterEngine 注册）。
package io.github.qiaozhi.ateliergo.background

import android.app.Service
import android.content.Context
import android.content.Intent
import android.os.Build
import android.os.IBinder

/**
 * 守候的前台服务（F044 T022，design §2 接缝 ⑤）。起停由 Dart 侧的租约表决定（lib/background/leases.dart）：
 * 每个实例带启动时的代次，`stop` 只停代次相同的实例；实例销毁时把自己的代次报回 Dart，只收回这一代的租约。
 * 服务本身不持有连接——连接在进程级引擎（dsh-go 的 DshFlutterEngine）的 Dart 侧，服务只让进程留在前台并显示常驻通知。
 * 常驻通知没有停止按钮（FR-009 / AG-14），关闭只经 App 设置里的开关。
 */
class WatchService : Service() {
    private var generation = 0L

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val g = if (intent?.action == ACTION_START) intent.getLongExtra(EXTRA_GENERATION, 0L) else 0L
        if (g != 0L) generation = g
        // startForegroundService 之后每条路径都必须及时 startForeground，否则系统把整个 App 杀掉。
        // 常驻通知与 dsh-go 的远程连接服务共用一条（OrkestOngoing，补丁 19）。
        try {
            OrkestOngoing.setWatch(this, Ongoing.from(intent))
            val n = OrkestOngoing.build(this)
            if (Build.VERSION.SDK_INT >= 34) startForeground(OrkestOngoing.ID, n, ServiceTypes.WATCH) else startForeground(OrkestOngoing.ID, n)
            OrkestOngoing.hold(OrkestOngoing.HOLDER_WATCH)
        } catch (e: Exception) {
            stopSelf()
            return START_NOT_STICKY
        }
        if (generation == 0L || generation <= stopRequested) {
            // 不是我们的启动、或这一代在 onStartCommand 之前就被要求停下了（开关连点）。
            stopSelf()
            return START_NOT_STICKY
        }
        current = this
        // 进程被杀后不自动重启：那时 Dart 侧已经没了，常驻通知会是假的。
        return START_NOT_STICKY
    }

    override fun onDestroy() {
        if (current === this) current = null
        stopForeground(Service.STOP_FOREGROUND_REMOVE)
        OrkestOngoing.release(this, OrkestOngoing.HOLDER_WATCH)
        WatchPlugin.serviceDestroyed(generation)
        super.onDestroy()
    }

    /** 常驻通知的内容（Dart 的 OngoingContent）。[publicText] 是锁屏公开版本：只有计数。 */
    class Ongoing(val title: String, val text: String, val publicText: String) {
        fun into(intent: Intent): Intent = intent.putExtra("title", title).putExtra("text", text).putExtra("publicText", publicText)

        companion object {
            fun from(intent: Intent?): Ongoing = Ongoing(
                intent?.getStringExtra("title") ?: "后台守候中",
                intent?.getStringExtra("text") ?: "",
                intent?.getStringExtra("publicText") ?: "后台守候中",
            )
        }
    }

    companion object {
        const val ACTION_START = "io.github.qiaozhi.ateliergo.action.WATCH_START"
        private const val EXTRA_GENERATION = "generation"

        @Volatile
        private var current: WatchService? = null

        /** 已要求停下的最大代次（代次在进程内单调增）。 */
        @Volatile
        private var stopRequested = 0L

        fun start(ctx: Context, generation: Long, content: Ongoing) {
            val intent = content.into(Intent(ctx, WatchService::class.java).setAction(ACTION_START).putExtra(EXTRA_GENERATION, generation))
            ctx.startForegroundService(intent)
        }

        fun update(ctx: Context, generation: Long, content: Ongoing) {
            val s = current ?: return
            if (s.generation != generation) return
            OrkestOngoing.setWatch(ctx, content)
        }

        fun stop(generation: Long) {
            if (generation > stopRequested) stopRequested = generation
            val s = current ?: return
            if (s.generation != generation) return
            s.stopForeground(Service.STOP_FOREGROUND_REMOVE)
            s.stopSelf()
        }
    }
}
