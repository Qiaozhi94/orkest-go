// Orkest Go 的自动更新源（Orkest F044 T059，FR-013 / AC-016，Q-033；ATELIER_PATCHES 补丁 16）。
//
// dsh-go 的自动更新（下载、续传、sha256 校验、PackageInstaller 安装）照用，只换来源与连接：
// - 只问 xa 中继同一入口的 `/releases/latest.json`（svc 上 `atelier/release/build_release.sh` 构建后同步，格式即上游
//   `update.json` schema 1：版本带构建号、arm64 一个 APK、相对地址、sha256）；
// - 不问 GitHub（API、Release 文件、加速镜像），不开 beta 通道；manifest 里没有 sha256 的包不下载——上游此时去 GitHub
//   取 `SHA256SUMS`，这里没有任何镜像能改写那个地址，于是以 `noChecksum` 失败；
// - 每个请求经中继的钉住客户端（`relay_trust.dart`）：只连中继那一个 host:port、只走 https、TLS 只信内置证书并核对指纹、
//   不走代理。manifest 指向别处的地址、或重定向到别处，在连接之前就被拒绝。
import '../../update/update_config.dart';
import '../../update/update_http.dart';
import '../relay/relay_trust.dart';

/// xa 上更新包所在的路径（nginx 的 `location /releases/`）。
const orkestReleasesPath = '/releases/';

/// svc 同步过去的 manifest 文件名。
const orkestUpdateManifestName = 'latest.json';

/// [relay] 那个入口的 `/releases/latest.json`；没配置中继时为 null。
Uri? orkestUpdateManifest(OrkestRelayConfig? relay) =>
    relay?.origin.replace(path: '$orkestReleasesPath$orkestUpdateManifestName');

/// 只有 xa 一个来源：没有 GitHub API、没有镜像（GitHub 地址一律改写不出可下载的地址）、没有 beta 通道。
UpdateSources orkestUpdateSources(OrkestRelayConfig? relay) =>
    UpdateSources(feed: orkestUpdateManifest(relay), useGithubApi: false, mirrors: const []);

/// 每个请求一个钉住的客户端（[IoUpdateHttp] 用完即关）。
UpdateHttp orkestUpdateHttp(OrkestRelayConfig? relay) =>
    IoUpdateHttp(clientFactory: () => orkestRelayHttpClient(relay));
