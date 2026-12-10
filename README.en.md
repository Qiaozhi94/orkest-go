# Orkest Go

[简体中文](README.md)

Orkest's Android client. Connect to an Orkest host to view tasks and Rooms, handle approvals and other pending items, dispatch work, and follow agent progress from your phone.

The app builds on [dsh-go](https://github.com/ccch1mneyyy/dsh-go) for the DeepSeek Harness mobile interface and remote connections. The Orkest host provides tasks, collaboration, and approvals.

## Local development

Build for Android with Flutter 3.47.7, JDK 17, and the Android SDK. From the repository root:

```sh
(cd app && flutter pub get --enforce-lockfile && flutter analyze --no-pub)
tooling/build-apk.sh --debug -f arm64 --no-companion --no-star -- --no-pub
```

## Self-hosted relay

To configure a relay, pass `ORKEST_RELAY_URL` and `ORKEST_RELAY_CERT_PEM` with Flutter's `--dart-define-from-file` option. Use your relay's HTTPS URL and the PEM certificate the app should trust.

## Attribution and license

Orkest Go uses the Orkest brand mark. The code is based on [dsh-go](https://github.com/ccch1mneyyy/dsh-go) by [ccch1mneyyy](https://github.com/ccch1mneyyy), under [AGPL-3.0](LICENSE). See the [provenance](PROVENANCE.md), [third-party notices](THIRD_PARTY_NOTICES.md), and [upstream asset terms](ASSETS.md).
