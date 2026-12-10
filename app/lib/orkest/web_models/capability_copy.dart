// 移植自 Orkest `packages/contracts/src/capability-copy.ts` 的 `publicReason`（Orkest commit 50607004；F014 T024）。
//
// 执行器原因的界面版：去掉带内部编号（Feature / 调研 / ADR）的括注与破折号尾注，事实本身原样保留。`quotaOf` 的标题经它。
// 必须与 test/orkest/fixtures/web/format.json 同步（lockstep）。

/// 内部编号：属于文档，不得出现在界面文案里。
final _internalId = RegExp(r'F0\d{2}|R-0\d{2}|ADR-?\d{4}');
final _mergePrefix = RegExp(r'^声明 (?:true|false)，探测 (?:true|false)（以探测为准）：');
final _paren = RegExp(r'[（(][^（）()]*[）)]');
// web 写作 `/\s*——[^——]*$/`：字符类里重复的「—」等于一个。
final _dashTail = RegExp(r'\s*——[^—]*$');

/// web `publicReason`。
String publicReason(String reason) => reason
    .replaceFirst(_mergePrefix, '')
    .replaceAllMapped(_paren, (m) => _internalId.hasMatch(m[0]!) ? '' : m[0]!)
    .replaceFirstMapped(_dashTail, (m) => _internalId.hasMatch(m[0]!) ? '' : m[0]!)
    .trim();
