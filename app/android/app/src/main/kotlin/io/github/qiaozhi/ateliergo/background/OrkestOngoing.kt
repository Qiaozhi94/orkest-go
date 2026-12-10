// ATELIER PATCH 19（用户 2026-12-04）：Orkest Go 只有一条常驻通知。
package io.github.qiaozhi.ateliergo.background

import android.app.Notification
import android.app.NotificationManager
import android.content.Context
import io.github.ccch1mneyyy.dsh_app.R
import io.github.ccch1mneyyy.dsh_app.i18n.AppStrings

/**
 * Orkest Go 唯一的常驻通知：标题「Orkest Go」，正文「正在运行中」；守候开着且锁屏实时活动有待办时，
 * 守候服务把正文换成「正在运行中 · N 件事等你」（Dart 的 `OngoingContent`）。
 *
 * 两个前台服务共用它（同一个通知 id，同一个 [build]）：
 * - dsh-go 的远程连接服务 `RemoteBackgroundService`（上游，补丁 19 改成用这里）；
 * - Atelier 的守候服务 [WatchService]。
 *
 * 任一服务停下（`stopForeground(REMOVE)`）都可能把这条通知撤掉，所以停下的一方 [release] 之后，
 * 若另一方还在前台就按当前内容重新发一次；没有服务在前台时绝不发（否则会留下一条去不掉的常驻通知）。
 * 所有调用都在主线程（服务回调、方法通道），这里仍加锁以防万一。
 */
object OrkestOngoing {
    const val ID = 4401
    const val HOLDER_REMOTE = "remote"
    const val HOLDER_WATCH = "watch"

    /** 上游远程连接服务原来的渠道（「远程连接」）：不再使用，从系统设置里清掉。 */
    private const val LEGACY_REMOTE_CHANNEL = "dsh-remote-background"

    private val holders = mutableSetOf<String>()
    private var watch: WatchService.Ongoing? = null

    /** 当前内容的通知；[watch] 为空时是默认的「正在运行中」。 */
    @Synchronized
    fun build(ctx: Context): Notification {
        Notices.ensureChannels(ctx)
        ctx.getSystemService(NotificationManager::class.java).deleteNotificationChannel(LEGACY_REMOTE_CHANNEL)
        val c = watch
        val text = c?.text?.ifEmpty { null } ?: RUNNING
        val publicText = c?.publicText?.ifEmpty { null } ?: RUNNING
        val public = Notification.Builder(ctx, Notices.CHANNEL_WATCH)
            .setSmallIcon(R.drawable.ic_stat_dsh)
            .setContentTitle(AppStrings.APP_NAME)
            .setContentText(publicText)
            .build()
        return Notification.Builder(ctx, Notices.CHANNEL_WATCH)
            .setSmallIcon(R.drawable.ic_stat_dsh)
            .setContentTitle(AppStrings.APP_NAME)
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setCategory(Notification.CATEGORY_STATUS)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(public)
            .setContentIntent(Notices.openApp(ctx, null, ID))
            .build()
    }

    /** [who] 已经用 [ID] 进了前台。 */
    @Synchronized
    fun hold(who: String) {
        holders += who
    }

    /** [who] 离开前台：另一方还在前台就补发一次（它的通知可能随这一方的 REMOVE 被撤掉了）。 */
    @Synchronized
    fun release(ctx: Context, who: String) {
        if (!holders.remove(who)) return
        if (who == HOLDER_WATCH) watch = null
        refresh(ctx)
    }

    /** 守候服务的内容（null = 回到默认）；有服务在前台时立即更新通知。 */
    @Synchronized
    fun setWatch(ctx: Context, content: WatchService.Ongoing?) {
        watch = content
        refresh(ctx)
    }

    @Synchronized
    private fun refresh(ctx: Context) {
        if (holders.isEmpty()) return
        ctx.getSystemService(NotificationManager::class.java).notify(ID, build(ctx))
    }

    private const val RUNNING = "正在运行中"
}
