// Atelier 模块的原生侧（F044；T057 自 atelier-go legacy 02616953d 迁入 dsh-go 分叉，ATELIER_PATCHES 补丁 11 在 DshFlutterEngine 注册）。
package io.github.qiaozhi.ateliergo.background

import android.Manifest
import android.app.KeyguardManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.embedding.engine.plugins.activity.ActivityAware
import io.flutter.embedding.engine.plugins.activity.ActivityPluginBinding
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.PluginRegistry
import io.github.ccch1mneyyy.dsh_app.MainActivity
import io.github.ccch1mneyyy.dsh_app.R
import java.util.UUID

/**
 * 守候的原生侧（F044 T022，FR-009 / AG-14）：通道 `orkest_go/watch`，Dart 侧是 lib/background/watch_platform.dart。
 *
 * Dart → 这里：`permission`（Android 13+ 的 POST_NOTIFICATIONS）、`start` / `update` / `stop`（前台服务，带代次）、
 * `post` / `settle` / `cancel` / `cancelAll`（提醒通知）、`launchLink`（冷启动带来的深链，取一次即清）。
 * 这里 → Dart：`serviceDestroyed {generation}`、`action {tag, button, unlocked}`、`link {uri}`。
 *
 * 提醒通知一律 VISIBILITY_PRIVATE，公开版本只有 Dart 给的 publicText（类别、成员名、Host 名）；锁着（或灭屏）时连正文也换成
 * 公开文字，解锁（USER_PRESENT）后才换回完整内容，不看用户「锁屏显示全部内容」的系统设置。
 */
class WatchPlugin : FlutterPlugin, ActivityAware, MethodChannel.MethodCallHandler,
    PluginRegistry.NewIntentListener, PluginRegistry.RequestPermissionsResultListener {

    private lateinit var app: Context
    private var channel: MethodChannel? = null
    private var activity: ActivityPluginBinding? = null
    private var permissionResult: MethodChannel.Result? = null
    private var ready = false
    private var pendingLink: String? = null
    private var screenReceiver: BroadcastReceiver? = null

    private class Button(val id: String, val label: String)
    private class Post(val title: String, val body: String, val publicText: String, val link: String, val buttons: List<Button>)

    /** 还挂着按钮的提醒（锁屏 / 解锁时按需重画）；已写回结果的在 [results]（只为留标题）。 */
    private val posts = HashMap<String, Post>()
    private val results = HashMap<String, Post>()

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        app = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, CHANNEL).also { it.setMethodCallHandler(this) }
        instance = this
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        channel?.setMethodCallHandler(null)
        channel = null
        if (instance === this) instance = null
        screenReceiver?.let { app.unregisterReceiver(it) }
        screenReceiver = null
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        try {
            when (call.method) {
                "permission" -> requestPermission(result)
                "start" -> {
                    WatchService.start(app, generationOf(call), ongoingOf(call))
                    result.success(null)
                }
                "update" -> {
                    WatchService.update(app, generationOf(call), ongoingOf(call))
                    result.success(null)
                }
                "stop" -> {
                    WatchService.stop(generationOf(call))
                    result.success(null)
                }
                "post" -> {
                    post(call)
                    result.success(null)
                }
                "settle" -> {
                    settle(call.argument<String>("tag") ?: "", call.argument<String>("text") ?: "")
                    result.success(null)
                }
                "cancel" -> {
                    val tag = call.argument<String>("tag") ?: ""
                    posts.remove(tag)
                    results.remove(tag)
                    nm().cancel(tag, REMINDER_ID)
                    result.success(null)
                }
                "cancelAll" -> {
                    posts.clear()
                    results.clear()
                    for (n in nm().activeNotifications) if (n.id == REMINDER_ID) nm().cancel(n.tag, n.id)
                    result.success(null)
                }
                "launchLink" -> {
                    ready = true
                    val l = pendingLink
                    pendingLink = null
                    result.success(l)
                }
                else -> result.notImplemented()
            }
        } catch (e: Exception) {
            // 例如 Android 12+ 在后台启动前台服务（ForegroundServiceStartNotAllowedException）。
            result.error(call.method, e.message ?: e.javaClass.simpleName, null)
        }
    }

    private fun generationOf(call: MethodCall): Long = call.argument<Number>("generation")?.toLong() ?: 0L

    private fun ongoingOf(call: MethodCall) = WatchService.Ongoing(
        call.argument<String>("title") ?: "后台守候中",
        call.argument<String>("text") ?: "",
        call.argument<String>("publicText") ?: "后台守候中",
    )

    private fun nm(): NotificationManager = app.getSystemService(NotificationManager::class.java)

    // ---------------------------------------------------------------- 通知权限

    private fun requestPermission(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < 33 || app.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED) {
            result.success(nm().areNotificationsEnabled())
            return
        }
        val act = activity?.activity
        if (act == null) {
            result.success(false)
            return
        }
        if (permissionResult != null) {
            result.error("busy", "正在请求通知权限", null)
            return
        }
        permissionResult = result
        act.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQ_PERMISSION)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray): Boolean {
        if (requestCode != REQ_PERMISSION) return false
        val r = permissionResult ?: return true
        permissionResult = null
        val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
        r.success(granted && nm().areNotificationsEnabled())
        return true
    }

    // ---------------------------------------------------------------- 提醒通知

    private fun post(call: MethodCall) {
        val tag = call.argument<String>("tag") ?: return
        val buttons = (call.argument<List<Map<String, Any?>>>("buttons") ?: emptyList()).mapNotNull { b ->
            val id = b["id"] as? String ?: return@mapNotNull null
            val label = b["label"] as? String ?: return@mapNotNull null
            Button(id, label)
        }
        val p = Post(
            call.argument<String>("title") ?: "",
            call.argument<String>("body") ?: "",
            call.argument<String>("publicText") ?: "atelier-go",
            call.argument<String>("link") ?: "",
            buttons,
        )
        results.remove(tag)
        posts[tag] = p
        watchScreen()
        render(tag, p, hiddenNow())
    }

    /** 锁着或灭屏：正文也只写公开文字。 */
    private fun hiddenNow(): Boolean =
        app.getSystemService(KeyguardManager::class.java).isKeyguardLocked || !app.getSystemService(PowerManager::class.java).isInteractive

    private fun render(tag: String, p: Post, hidden: Boolean) {
        Notices.ensureChannels(app)
        val public = Notification.Builder(app, Notices.CHANNEL_REMINDERS)
            .setSmallIcon(R.drawable.ic_atelier_stat_watch)
            .setContentTitle(p.publicText)
            .build()
        val body = if (hidden) "解锁后查看详情" else p.body
        val builder = Notification.Builder(app, Notices.CHANNEL_REMINDERS)
            .setSmallIcon(R.drawable.ic_atelier_stat_watch)
            .setContentTitle(if (hidden) p.publicText else p.title)
            .setContentText(body.lineSequence().firstOrNull() ?: "")
            .setStyle(Notification.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setOnlyAlertOnce(true)
            .setCategory(Notification.CATEGORY_REMINDER)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(public)
            .setContentIntent(Notices.openApp(app, p.link, tag.hashCode()))
        for (b in p.buttons) {
            val open = b.id == "open"
            // Android 12 以前按钮不能要求解锁：锁着时不出审批按钮（接收端也会再挡）。
            if (!open && hidden && Build.VERSION.SDK_INT < Build.VERSION_CODES.S) continue
            val pi = if (open) Notices.openApp(app, p.link, tag.hashCode()) else actionIntent(tag, b.id)
            val action = Notification.Action.Builder(null, b.label, pi)
            if (!open && Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) action.setAuthenticationRequired(true)
            builder.addAction(action.build())
        }
        nm().notify(tag, REMINDER_ID, builder.build())
    }

    private fun settle(tag: String, text: String) {
        val p = posts.remove(tag) ?: results[tag] ?: return
        results[tag] = p
        Notices.ensureChannels(app)
        val public = Notification.Builder(app, Notices.CHANNEL_REMINDERS)
            .setSmallIcon(R.drawable.ic_atelier_stat_watch)
            .setContentTitle(p.publicText)
            .build()
        val n = Notification.Builder(app, Notices.CHANNEL_REMINDERS)
            .setSmallIcon(R.drawable.ic_atelier_stat_watch)
            .setContentTitle(p.publicText)
            .setContentText(text)
            .setOnlyAlertOnce(true)
            .setAutoCancel(true)
            .setTimeoutAfter(5_000)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setPublicVersion(public)
            .setContentIntent(Notices.openApp(app, p.link, tag.hashCode()))
            .build()
        nm().notify(tag, REMINDER_ID, n)
    }

    private fun actionIntent(tag: String, button: String): PendingIntent {
        val intent = Intent(app, WatchActionReceiver::class.java)
            // data 每个按钮不同，两条通知的按钮不会共用一个 PendingIntent。
            .setData(Uri.Builder().scheme("ateliergo-action").authority(button).appendPath(tag).build())
            .putExtra(Notices.EXTRA_TAG, tag)
            .putExtra(Notices.EXTRA_BUTTON, button)
            .putExtra(Notices.EXTRA_TOKEN, Notices.token)
        return PendingIntent.getBroadcast(app, 0, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }

    /** 灭屏时把还挂着的提醒换成公开文字，解锁后换回完整内容（不再响铃）。只重画仍在通知栏里的。 */
    private fun watchScreen() {
        if (screenReceiver != null) return
        val receiver = object : BroadcastReceiver() {
            override fun onReceive(context: Context, intent: Intent) {
                val hidden = when (intent.action) {
                    Intent.ACTION_SCREEN_OFF -> true
                    Intent.ACTION_USER_PRESENT -> false
                    else -> return
                }
                val active = nm().activeNotifications.filter { it.id == REMINDER_ID }.mapNotNull { it.tag }.toSet()
                for ((tag, p) in posts.toList()) if (tag in active) render(tag, p, hidden)
            }
        }
        // 只收系统广播（灭屏 / 解锁）：NOT_EXPORTED 照样收得到系统发的，别的 App 发不进来。
        val filter = IntentFilter(Intent.ACTION_SCREEN_OFF).apply { addAction(Intent.ACTION_USER_PRESENT) }
        if (Build.VERSION.SDK_INT >= 33) app.registerReceiver(receiver, filter, Context.RECEIVER_NOT_EXPORTED) else app.registerReceiver(receiver, filter)
        screenReceiver = receiver
    }

    // ---------------------------------------------------------------- 深链与快捷方式

    override fun onAttachedToActivity(binding: ActivityPluginBinding) {
        activity = binding
        binding.addOnNewIntentListener(this)
        binding.addRequestPermissionsResultListener(this)
        val launch = binding.activity.intent ?: return
        if (launch.getBooleanExtra(EXTRA_TAKEN, false)) return
        if ((launch.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) return
        if (take(launch)) launch.putExtra(EXTRA_TAKEN, true)
    }

    override fun onDetachedFromActivityForConfigChanges() = onDetachedFromActivity()

    override fun onReattachedToActivityForConfigChanges(binding: ActivityPluginBinding) = onAttachedToActivity(binding)

    override fun onDetachedFromActivity() {
        activity?.removeOnNewIntentListener(this)
        activity?.removeRequestPermissionsResultListener(this)
        activity = null
        permissionResult?.success(false)
        permissionResult = null
    }

    override fun onNewIntent(intent: Intent): Boolean = take(intent)

    /** 本 App 自己的入口：快捷方式「新建任务」、通知（带本进程的 token；上一个进程发的通知只打开 App）。 */
    private fun take(intent: Intent): Boolean {
        val link = when (intent.action) {
            ACTION_NEW_TASK -> "orkestgo://start"
            Notices.ACTION_OPEN -> if (intent.getStringExtra(Notices.EXTRA_TOKEN) == Notices.token) intent.dataString else null
            else -> null
        } ?: return false
        if (ready) channel?.invokeMethod("link", mapOf("uri" to link)) else pendingLink = link
        return true
    }

    companion object {
        private const val CHANNEL = "orkest_go/watch"
        private const val REMINDER_ID = 4400
        private const val REQ_PERMISSION = 4401
        private const val EXTRA_TAKEN = "io.github.qiaozhi.ateliergo.extra.TAKEN"
        const val ACTION_NEW_TASK = "io.github.qiaozhi.ateliergo.action.NEW_TASK"

        @Volatile
        private var instance: WatchPlugin? = null

        fun serviceDestroyed(generation: Long) {
            instance?.channel?.invokeMethod("serviceDestroyed", mapOf("generation" to generation))
        }

        /** 通知按钮 → Dart；Dart 侧不在（引擎没了）返回 false。 */
        fun dispatchAction(tag: String, button: String, unlocked: Boolean): Boolean {
            val c = instance?.channel ?: return false
            c.invokeMethod("action", mapOf("tag" to tag, "button" to button, "unlocked" to unlocked))
            return true
        }
    }
}

/** 通知渠道与打开 App 的 PendingIntent（常驻通知与提醒共用）。 */
object Notices {
    const val CHANNEL_WATCH = "atelier-watch"
    const val CHANNEL_REMINDERS = "atelier-reminders"
    const val ACTION_OPEN = "io.github.qiaozhi.ateliergo.action.OPEN"
    const val EXTRA_TAG = "tag"
    const val EXTRA_BUTTON = "button"
    const val EXTRA_TOKEN = "token"

    /** 本进程发出的通知带它；上一个进程留下的通知（按钮与深链）据此认出来、不执行。 */
    val token: String = UUID.randomUUID().toString()

    fun ensureChannels(ctx: Context) {
        val nm = ctx.getSystemService(NotificationManager::class.java)
        // 渠道 id 不变，名称与说明随补丁 19 更新（对已有渠道再建一次只改名称与说明）。
        nm.createNotificationChannel(NotificationChannel(CHANNEL_WATCH, "常驻通知", NotificationManager.IMPORTANCE_LOW).apply {
            description = "Orkest Go 运行时常驻；开启锁屏实时活动时显示「N 件事等你」"
            lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            setShowBadge(false)
        })
        if (nm.getNotificationChannel(CHANNEL_REMINDERS) == null) {
            nm.createNotificationChannel(NotificationChannel(CHANNEL_REMINDERS, "等你处理", NotificationManager.IMPORTANCE_HIGH).apply {
                description = "新的待批准、提问与推荐"
                lockscreenVisibility = Notification.VISIBILITY_PRIVATE
            })
        }
    }

    /** 打开 App；[link] 非空时带上深链（本进程 token），主壳解锁后直达。 */
    fun openApp(ctx: Context, link: String?, requestCode: Int): PendingIntent {
        val intent = Intent(ctx, MainActivity::class.java)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        if (!link.isNullOrEmpty()) {
            intent.setAction(ACTION_OPEN).setData(Uri.parse(link)).putExtra(EXTRA_TOKEN, token)
        }
        return PendingIntent.getActivity(ctx, requestCode, intent, PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
    }
}
