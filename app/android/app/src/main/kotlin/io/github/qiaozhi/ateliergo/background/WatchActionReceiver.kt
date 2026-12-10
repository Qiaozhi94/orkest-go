// Atelier 模块的原生侧（F044；T057 自 atelier-go legacy 02616953d 迁入 dsh-go 分叉，ATELIER_PATCHES 补丁 11 在 DshFlutterEngine 注册）。
package io.github.qiaozhi.ateliergo.background

import android.app.KeyguardManager
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.widget.Toast

/**
 * 提醒通知上的「允许本次 / 拒绝」（不导出：只有本 App 自己的 PendingIntent 到得了）。设备锁着时不处理：
 * Android 12+ 的按钮带 setAuthenticationRequired，系统先要求解锁；更早的版本在这里挡下。
 */
class WatchActionReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val tag = intent.getStringExtra(Notices.EXTRA_TAG) ?: return
        val button = intent.getStringExtra(Notices.EXTRA_BUTTON) ?: return
        if (intent.getStringExtra(Notices.EXTRA_TOKEN) != Notices.token) {
            // 上一个进程发的通知：按钮已经接不上了。
            Toast.makeText(context, "请打开 atelier-go 处理", Toast.LENGTH_SHORT).show()
            return
        }
        val unlocked = !context.getSystemService(KeyguardManager::class.java).isKeyguardLocked
        if (!unlocked && Build.VERSION.SDK_INT < Build.VERSION_CODES.S) {
            Toast.makeText(context, "请先解锁手机", Toast.LENGTH_SHORT).show()
            return
        }
        if (!WatchPlugin.dispatchAction(tag, button, unlocked)) {
            Toast.makeText(context, "请打开 atelier-go 处理", Toast.LENGTH_SHORT).show()
        }
    }
}
