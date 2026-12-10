// dsh 会话列表的租约（BUG-20261205001、FR-016）：由抽屉持有。
import 'package:flutter/widgets.dart';

import '../../state/current_host.dart';

/// 抽屉列表挂着期间持有 dsh 会话列表的租约（BUG-20261205001）：dsh 会话只在有人持有租约时订阅（T034）。
/// 旧外壳由会话面持有（打开期间）；dsh-go 外壳里会话列在抽屉，抽屉随主壳一直挂着（收起也在树上，宽屏常驻），
/// 所以主壳在就持有——与 dsh-go 自己的会话列表一样常订阅，收起再拉开不重取（T063）。换 Host（`current.lists` 换了）时换一份。
class NativeLease extends StatefulWidget {
  const NativeLease({super.key, required this.current, required this.child});
  final CurrentHost current;
  final Widget child;

  @override
  State<NativeLease> createState() => _NativeLeaseState();
}

class _NativeLeaseState extends State<NativeLease> {
  Object? _held;
  void Function()? _release;

  @override
  void initState() {
    super.initState();
    widget.current.addListener(_sync);
    _sync();
  }

  @override
  void didUpdateWidget(NativeLease old) {
    super.didUpdateWidget(old);
    if (identical(old.current, widget.current)) return;
    old.current.removeListener(_sync);
    widget.current.addListener(_sync);
    _sync();
  }

  void _sync() {
    final native = widget.current.lists?.rooms.native;
    if (identical(native, _held)) return;
    _release?.call();
    _held = native;
    _release = native?.show();
  }

  @override
  void dispose() {
    widget.current.removeListener(_sync);
    _release?.call();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
