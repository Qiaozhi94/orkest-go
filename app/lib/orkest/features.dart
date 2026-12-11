// R-012 去掉的 27 项（Orkest F044 FR-020 / T054；ATELIER_PATCHES.md 补丁 6）。
//
// 去掉 = 开关关闭，不删上游代码：每项在它的入口处（菜单项、按钮、自动弹窗、深链、后台上报）判断这里的开关。
// 正式运行时全部为 false。它们是可写的静态字段而不是常量，只为让上游自己的功能测试能在 setUp 里打开对应开关、
// 继续按上游行为测试那段代码；Orkest 的测试（test/orkest/features_test.dart）断言缺省全部关闭、入口不出现。
// 不得在 lib/ 里给它们赋值（同一测试的结构断言）。
abstract final class OrkestFeatures {
  /// The Orkest distribution is a native remote client. The upstream
  /// harness can still exercise the removed surfaces through its tests.
  static bool localEngine = false;
  static bool dshWeb = false;

  /// B11：作者托管服务器（dsh.r2049.cn）的浏览器 / 第三方账号登录。自建服务器的邮箱登录（B12）保留。
  static bool hostedRemoteLogin = false;

  /// B17：网页版远程控制台（作者的 Remote 网页）。
  static bool remoteWebConsole = false;

  /// B18：经 Remote 网页隧道打开远程主机的 DSH Web（这一段不是端到端加密）。
  static bool remoteDshWeb = false;

  /// B20：「服务由 {project} 提供」署名。
  static bool relayCredit = false;

  /// U1–U9：创意工坊（go.dshtui.com）。
  static bool workshop = false;

  /// W1–W8：论坛（forum.dshtui.com），含 dshgo://forum 深链。
  static bool forum = false;

  /// W9：社区页。
  static bool community = false;

  /// W10：点 star 提示弹窗。
  static bool starPrompt = false;

  /// W11：设置 › 关于「给 DSH Go 点个 star」。
  static bool starLink = false;

  /// W12：设置 › 关于里原作者的 B 站 / X / GitHub 外链。原作者署名那一行保留（AGPL 署名）。
  static bool authorLinks = false;

  /// AB1 / AB2：匿名使用统计与升级后的统计告知（上报到 go.dshtui.com）。
  static bool usageStats = false;

  /// Orkest 新增的界面（本机引擎页顶部的总开关等）。正式运行时为 true；上游自己的测试里为 false——
  /// 上游没有这些界面，它的 golden 与布局测试照上游的样子断言。
  static bool orkestAdditions = true;

  /// 测试用：恢复正式运行时的缺省（R-012 各项关闭、Orkest 新增界面打开）。
  static void resetForTest() {
    orkestAdditions = true;
    localEngine = false;
    dshWeb = false;
    hostedRemoteLogin = false;
    remoteWebConsole = false;
    remoteDshWeb = false;
    relayCredit = false;
    workshop = false;
    forum = false;
    community = false;
    starPrompt = false;
    starLink = false;
    authorLinks = false;
    usageStats = false;
  }

  /// 测试用：上游功能测试按上游行为跑（R-012 各项打开、Orkest 新增界面关闭）。
  static void enableAllForUpstreamTests() {
    orkestAdditions = false;
    localEngine = true;
    dshWeb = true;
    hostedRemoteLogin = true;
    remoteWebConsole = true;
    remoteDshWeb = true;
    relayCredit = true;
    workshop = true;
    forum = true;
    community = true;
    starPrompt = true;
    starLink = true;
    authorLinks = true;
    usageStats = true;
  }
}
