// Atelier 模块的原生侧（F044；T057 自 atelier-go legacy 02616953d 迁入 dsh-go 分叉，ATELIER_PATCHES 补丁 11 在 DshFlutterEngine 注册）。
package io.github.qiaozhi.ateliergo.background

import android.content.pm.ServiceInfo

/**
 * 前台服务类型的常量表（F044 design §2 接缝 ⑤）：Kotlin 里只有这里引用 `ServiceInfo` 的类型常量。
 * 清单里与之对应的声明只有一处（`AndroidManifest.xml` 的 WatchService，`specialUse` + 子类型说明），
 * 权限 FOREGROUND_SERVICE / FOREGROUND_SERVICE_SPECIAL_USE / POST_NOTIFICATIONS 也只在清单那一段。
 * 以后加别的租约种类（如本机引擎）时在这张表上加一行、清单上加一处。
 */
object ServiceTypes {
    /** `watch` 租约（后台守候）：保持当前 Host 的收件箱连接、发提醒；没有时长上限，所以不用 dataSync。 */
    val WATCH: Int = ServiceInfo.FOREGROUND_SERVICE_TYPE_SPECIAL_USE
}
