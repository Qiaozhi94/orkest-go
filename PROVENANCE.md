# PROVENANCE

本仓的来源记录（Atelier F044 design §1、ADR-0015）。

## 底座

- 2026-11-30 起，`main` 以 [ccch1mneyyy/dsh-go](https://github.com/ccch1mneyyy/dsh-go) 的 `578b0432b`（2026-11-30「Merge pull request #2260 from ccch1mneyyy/feat/haptics-sound」）为分叉起点，保留上游全部历史；之后经 `upstream` 远端定期合并。对上游文件的改动见 `ATELIER_PATCHES.md`。
- 2026-12-17（Orkest F063）：完整合并上游 `dsh-go v2.0.0`（`1d00824ab`），保留完整上游提交历史；补丁 10 与补丁 17 已由上游吸收退役。
- 上游以 AGPL-3.0 发布（`LICENSE`）；第三方组件见 `THIRD_PARTY_NOTICES.md`；品牌与吉祥物素材的条件见 `ASSETS.md`（本仓的处理见 `ATELIER_PATCHES.md` 补丁 2）。复用的上游文件保留其版权头。

## 分叉前的 atelier-go

- 分叉前的最后一个 `main` 是 `0261695`（「chore: 版本 0.0.5+5——T048 外屏改版真机核对用的正式包」），保存在 tag `legacy/atelier-go-v1` 与分支 `legacy-atelier-go-v1`。
- 分叉前已完成、未合入 main 的 F052 T040 修复在分支 `feat/f052-activation-gate`（`b8fdbf9`，交互激活版本闸改为按语义版本判 ≥ 0.2.2），T057 迁入 vendored `dsh_client` 时一并带上。
- 分叉前 `PROVENANCE.md` 记录的「从 dsh-go 复制的文件」（约 51k 行）随分叉作废：底座本身就是 dsh-go。

## 迁入记录（F044 T057 起逐条补）

| 迁入到 | 来自（legacy/atelier-go-v1） | 迁入提交 | 改动摘要 |
|---|---|---|---|
| `app/lib/atelier/` | `lib/`（`02616953d`；api、app、background、diag、dsh_sessions、security、speech、state、ui、voice 等） | T057 | 连接改借 dsh-go 当前连接的 `DshClient`（`AtelierHosts` + `HostRegistry(clients:)`，不再构造连接）；配对、carrier、选路、`transport/` 与 `emergency/` 不迁；App 锁去掉，外屏锁屏看系统 keyguard（`security/device_lock.dart`），高风险动作走本机认证（Q-035；`security/local_auth.dart` 改为原生通道 `atelier_go/auth`，不用 `local_auth` 插件）；新增 `mount/`（工作模式挂载，Q-032）与 `ui/shell/shell_hooks.dart`（dsh-go 的模式键、远程主机、App 设置入口）；`NoAtelier`、`ReadOnly(whitelist)` 两种新状态 |
| `app/test/atelier/` | `test/`（`02616953d`） | T057 | import 改为 `package:dsh_app/atelier/…`；替身 Host 给 `DshClient`（不再给 carrier）；配对、网关 403、证书钉住、App 锁的用例随功能删除；与上游重复的语音试验用例不迁；新增 `mount/atelier_mode_test.dart`；结构断言的扫描范围改为 `lib/atelier/` |
| `app/test/atelier/dsh_client_activation_gate_test.dart` | `test/vendored/dsh_client_activation_gate_test.dart`（`feat/f052-activation-gate` `b8fdbf9`） | T057 | 原样迁入（改 fake_dsh 路径）；对应 `ATELIER_PATCHES.md` 补丁 10 |
| `app/android/app/src/main/kotlin/io/github/qiaozhi/ateliergo/` | `android/app/src/main/kotlin/io/github/qiaozhi/ateliergo/`（`02616953d`） | T057 | `WatchPlugin` 加 `keyguardLocked` / `requestUnlock`（T048 删除：外屏不在锁屏上显示，用户 2026-12-02）；通知渠道与通知 id 加 Atelier 前缀 / 换号避开 dsh-go；下载通道从 `MainActivity` 挪成引擎级 `DownloadsPlugin`；新增 `AuthPlugin`（本机认证）；`AppEngine` 不迁（用 dsh-go 的 `DshFlutterEngine`，补丁 11） |
| `app/android/app/src/main/res/drawable/ic_atelier_stat_watch.xml` | `res/drawable/ic_stat_watch.xml` | T057 | 改名避免与 dsh-go 资源同名 |
| `app/tool/atelier/gen_dto.dart`、`atelier/tool/sync_contract.sh` | `tool/gen_dto.dart`、`tool/sync_contract.sh` | T057 | 路径改为 `app/lib/atelier/api/`、`app/test/atelier/fixtures/`、`app/assets/atelier/contract/` |

## 照 dsh-go 私有件仿写（不改上游文件）

| 仿写到 | 照的上游件 | 提交 | 改动摘要 |
|---|---|---|---|
| `app/lib/atelier/ui/widgets/combo_sheet.dart` 的 `_ModelGrid` / `_ModelCard` / `_CheckMark` / `_ExecutorBar` | `app/lib/ui/chat/model_sheet.dart` 的 `_ModelGrid` / `_ModelCard` / `_CheckMark` / `_ChannelBar`（MIT，CikeSeven，dsh-go@`861a280eb` 所在底座） | Atelier BUG-20261206001 | 数据由 `ModelInfo` 换成 Atelier 组合（执行器 → 模型 → 深度）；模型卡副行写「CLI 默认」或置灰原因，不可选的卡半透明、点不动；执行器条的不可选执行器名后加「·」；上游是私有件，所以照写一份而不是改上游可见性 |

## Orkest 品牌迁移（F044 T066、T067）

品牌改用桌面 Orkest 的标志。客户端与测试分别迁入 `app/lib/orkest/`、`app/test/orkest/`，延续上面的来源记录。Android 仍以原 application ID 和签名覆盖旧版。
