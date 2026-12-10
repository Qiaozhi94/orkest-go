// Orkest 契约的严格解码（F044 T009，spec IR-002 / NFR-005，design §2「域层」）。
//
// 契约形状来自 Orkest 仓导出的 `schema.json`（JSON Schema 2020-12 子集，由 TypeScript 类型检查器从源码类型导出，
// 见 test/fixtures/atelier/README.md）。App 内置同一份快照（assets/contract/schema.json，与测试夹具逐字节相同，
// tool/sync_contract.sh 一并同步）：解码时按它判定——必填字段缺失、类型不符、枚举值不认识都抛 [ContractMismatch]
// （带方法名与 RFC 6901 字段路径），多出的字段忽略；发出的参数同样按 `params.<服务>.<方法>` 校验，多一个、少一个都不发。
import 'dart:convert';

/// 返回值或参数与 App 内置的契约快照对不上（NFR-005：连接状态机据此切到 `read_only`）。
class ContractMismatch implements Exception {
  const ContractMismatch(this.method, this.path, this.reason);

  /// `orkestDispatch/answerApproval` 这类端点；参数侧为 `<端点>#params`。
  final String method;

  /// RFC 6901 指针（`/approvals/0/executionId`）；根为空串。
  final String path;
  final String reason;

  @override
  String toString() => 'ContractMismatch($method ${path.isEmpty ? '/' : path}: $reason)';
}

/// 一份 schema 快照（`$defs`）。
class ContractSchema {
  ContractSchema._(this._defs);

  factory ContractSchema.parse(String json) {
    final root = jsonDecode(json) as Map<String, Object?>;
    final defs = root[r'$defs'];
    if (defs is! Map<String, Object?>) throw const FormatException('schema.json 缺 \$defs');
    return ContractSchema._(defs);
  }

  final Map<String, Object?> _defs;

  bool has(String name) => _defs.containsKey(name);
  Iterable<String> get names => _defs.keys;

  /// 按具名契约（如 `ActionInboxEntry`）校验 [value]；不通过抛 [ContractMismatch]。
  void check(String contract, Object? value, {required String method}) {
    final def = _defs[contract];
    if (def == null) throw ContractMismatch(method, '', '快照里没有契约 $contract');
    _check(def, value, method, '');
  }

  /// 按任意形状校验（`{type: array, items: {$ref: …}}` 等）。
  void checkShape(Map<String, Object?> shape, Object? value, {required String method}) => _check(shape, value, method, '');

  /// `params.<服务>.<方法>` 的形状（客户端发出的参数）；没有即 null。
  Map<String, Object?>? paramsOf(String service, String method) => _defs['params.$service.$method'] as Map<String, Object?>?;

  /// wire 形参名：`Record<string, never>`（`{type: object, additionalProperties: false}`）的方法在门面源码里写成 `_input`，
  /// 其余是 `input`（Orkest `packages/core-service/src/remote.ts`；T002 C5 实测）。
  String wireNameOf(String service, String method) {
    final shape = paramsOf(service, method);
    if (shape == null) throw ContractMismatch('$service/$method#params', '', '快照里没有该方法的参数形状');
    final resolved = _resolve(shape);
    final empty = resolved['type'] == 'object' && resolved['additionalProperties'] == false && (resolved['properties'] == null);
    return empty ? '_input' : 'input';
  }

  /// 校验发出的参数值（不含 wire 形参名那一层）。
  void checkParams(String service, String method, Object? value) {
    final shape = paramsOf(service, method);
    final name = '$service/$method#params';
    if (shape == null) throw ContractMismatch(name, '', '快照里没有该方法的参数形状');
    _check(shape, value, name, '', params: true);
  }

  Map<String, Object?> _resolve(Map<String, Object?> shape) {
    var s = shape;
    for (var i = 0; i < 32; i++) {
      final ref = s[r'$ref'];
      if (ref is! String) return s;
      const prefix = r'#/$defs/';
      if (!ref.startsWith(prefix)) throw FormatException('不支持的 \$ref：$ref');
      final target = _defs[ref.substring(prefix.length)];
      if (target is! Map<String, Object?>) throw FormatException('\$ref 指向不存在的定义：$ref');
      s = target;
    }
    throw const FormatException(r'$ref 循环过深');
  }

  void _check(Object? rawShape, Object? value, String method, String path, {bool params = false}) {
    if (rawShape is! Map<String, Object?>) throw FormatException('形状不是对象：$path');
    final shape = _resolve(rawShape);
    if (shape.isEmpty) return; // `{}`：源码是 unknown
    ContractMismatch fail(String reason) => ContractMismatch(method, path, reason);

    if (shape.containsKey('const')) {
      if (value != shape['const']) throw fail('应为常量 ${jsonEncode(shape['const'])}，实际 ${_brief(value)}');
      return;
    }
    final anyOf = shape['anyOf'];
    if (anyOf is List) {
      final disc = shape['x-discriminator'];
      if (disc is String && value is Map) {
        final tag = value[disc];
        for (final branch in anyOf) {
          final b = _resolve(branch as Map<String, Object?>);
          final props = b['properties'] as Map<String, Object?>?;
          final lit = props?[disc] as Map<String, Object?>?;
          if (lit != null && lit['const'] == tag) {
            _check(b, value, method, path, params: params);
            return;
          }
        }
        throw fail('判别字段 $disc 的值 ${_brief(tag)} 不属于任何分支');
      }
      for (final branch in anyOf) {
        try {
          _check(branch, value, method, path, params: params);
          return;
        } on ContractMismatch {
          // 试下一个分支
        }
      }
      // 只有一个非 null 分支时（可空字段最常见）报它的具体原因与更深的路径，否则报联合不匹配。
      final nonNull = anyOf.where((b) => (b as Map)['type'] != 'null').toList();
      if (nonNull.length == 1 && value != null) _check(nonNull.single, value, method, path, params: params);
      throw fail('不匹配联合的任何分支：${_brief(value)}');
    }
    final en = shape['enum'];
    if (en is List) {
      if (!en.contains(value)) throw fail('枚举值不认识：${_brief(value)}');
      return;
    }
    final type = shape['type'];
    switch (type) {
      case 'string':
        if (value is! String) throw fail('应为字符串，实际 ${_brief(value)}');
      case 'number':
        if (value is! num) throw fail('应为数字，实际 ${_brief(value)}');
      case 'integer':
        if (value is! int) throw fail('应为整数，实际 ${_brief(value)}');
      case 'boolean':
        if (value is! bool) throw fail('应为布尔，实际 ${_brief(value)}');
      case 'null':
        if (value != null) throw fail('应为 null，实际 ${_brief(value)}');
      case 'array':
        if (value is! List) throw fail('应为数组，实际 ${_brief(value)}');
        final items = shape['items'];
        if (items != null) {
          for (var i = 0; i < value.length; i++) {
            _check(items, value[i], method, '$path/$i', params: params);
          }
        }
      case 'object':
        if (value is! Map) throw fail('应为对象，实际 ${_brief(value)}');
        final props = (shape['properties'] as Map<String, Object?>?) ?? const {};
        final required = (shape['required'] as List?)?.cast<String>() ?? const <String>[];
        for (final key in required) {
          if (!value.containsKey(key)) throw ContractMismatch(method, '$path/${_escape(key)}', '缺必填字段');
        }
        final extra = shape['additionalProperties'];
        for (final entry in value.entries) {
          final key = '${entry.key}';
          final childPath = '$path/${_escape(key)}';
          final prop = props[key];
          if (prop != null) {
            // 源码里的可选字段写成 `?: T`：值为 null 时 JSON 里通常是缺省；收到显式 null 按形状判（可空字段带 null 分支）。
            _check(prop, entry.value, method, childPath, params: params);
          } else if (extra is Map<String, Object?>) {
            _check(extra, entry.value, method, childPath, params: params);
          } else if (extra == false) {
            throw ContractMismatch(method, childPath, '不允许的字段');
          } else if (params) {
            // 发出的参数：网关拒绝多余字段（IR-002），本地先拦下。
            throw ContractMismatch(method, childPath, '门面参数里没有这个字段');
          }
          // 返回值多出的字段忽略（NFR-005）。
        }
      case null:
        return;
      default:
        throw FormatException('不支持的 type：$type（$path）');
    }
  }
}

String _escape(String key) => key.replaceAll('~', '~0').replaceAll('/', '~1');

String _brief(Object? v) {
  final s = v is String ? '"$v"' : jsonEncode(v);
  return s.length <= 60 ? s : '${s.substring(0, 60)}…';
}
