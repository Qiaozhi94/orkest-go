# Orkest Go

[English](README.en.md)

Orkest 的 Android 客户端。连接运行 Orkest 的主机，在手机上查看任务和 Room、接收和处理待办、派工，并跟踪成员执行进度。

客户端基于 [dsh-go](https://github.com/ccch1mneyyy/dsh-go)，由此获得 DeepSeek Harness 的移动界面和远程连接能力。Orkest 主机提供任务、成员协作和审批功能。

## 本地开发

Android 构建需要 Flutter 3.47.7、JDK 17 和 Android SDK。从仓库根目录执行：

```sh
(cd app && flutter pub get --enforce-lockfile && flutter analyze --no-pub)
tooling/build-apk.sh --debug -f arm64 --no-companion --no-star -- --no-pub
```

## 自建中继

需要中继时，用 Flutter 的 `--dart-define-from-file` 传入 `ORKEST_RELAY_URL` 和 `ORKEST_RELAY_CERT_PEM`。两项分别填写自建中继的 HTTPS 地址和用于固定信任的证书 PEM。

## 来源与许可

Orkest Go 使用 Orkest 的品牌标志。代码基于 [dsh-go](https://github.com/ccch1mneyyy/dsh-go)，原作者 [ccch1mneyyy](https://github.com/ccch1mneyyy)。详见 [AGPL-3.0](LICENSE)、[来源记录](PROVENANCE.md)、[第三方许可证](THIRD_PARTY_NOTICES.md)及[上游素材授权说明](ASSETS.md)。
