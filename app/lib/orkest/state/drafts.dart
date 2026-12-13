import 'package:flutter/foundation.dart';

/// 草稿随 Host 存活，折叠和展开只销毁当时的录音会话。
class DraftStore extends ChangeNotifier {
  final _drafts = <String, ({String text, int version})>{};
  int _version = 0;
  bool _disposed = false;

  ({String text, int version})? snapshot(String key) => _drafts[key];

  void set(String key, String text) {
    if (_disposed || (_drafts[key]?.text ?? '') == text) return;
    if (text.isEmpty) {
      _drafts.remove(key);
    } else {
      _drafts[key] = (text: text, version: ++_version);
    }
    notifyListeners();
  }

  VoidCallback? clearOnAccepted(String key) {
    final draft = snapshot(key);
    return draft == null ? null : () => clear(key, draft.version);
  }

  void clear(String key, int version) {
    if (_drafts[key]?.version != version) return;
    _drafts.remove(key);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _drafts.clear();
    super.dispose();
  }
}
