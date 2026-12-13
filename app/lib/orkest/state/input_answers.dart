/// 单选提交选项 ID，多选提交 ID 数组，自由题提交文本。外屏和作答页共用。
String inputQuestionId(Map<String, Object?> question, int index) => question['id'] as String? ?? '$index';

List<Map> inputOptions(Map<String, Object?> question) =>
    ((question['options'] as List?) ?? const []).whereType<Map>().toList();

String inputOptionId(Map option) => (option['id'] as String?) ?? (option['label'] as String);

Map<String, Object?>? inputAnswersOf(
  List<Map<String, Object?>> questions,
  Map<String, Set<String>> picked,
  String Function(String id) textOf,
) {
  if (questions.isEmpty) return null;
  final answers = <String, Object?>{};
  for (final (index, question) in questions.indexed) {
    final id = inputQuestionId(question, index);
    if (inputOptions(question).isEmpty) {
      final text = textOf(id).trim();
      if (text.isEmpty) return null;
      answers[id] = text;
    } else {
      final values = picked[id];
      if (values == null || values.isEmpty) return null;
      answers[id] = question['multiSelect'] == true ? values.toList() : values.first;
    }
  }
  return answers;
}
