/// Display aliases for app-owned labels saved by earlier versions.
/// Never pass Note bodies, chat messages, or user names through these helpers.
abstract final class LegacyLabels {
  static String masteryState(String value) =>
      const {
        '未评估': 'Not Assessed',
        '初步了解': 'Introduced',
        '需要巩固': 'Needs Practice',
        '已通过测评': 'Assessment Passed',
        '长期稳定掌握': 'Retained Mastery',
      }[value] ??
      value;

  static String kbIssue(String value) {
    if (value == '未配置文本模型：原文检索库可用，但知识点与学情分析需要配置后重建') {
      return 'AI extraction was not run. Source search is available; configure a model and rebuild for knowledge points and learning analysis.';
    }
    final page = RegExp(r'^《(.+)》第 (\d+) 页没有可提取文字，需要 OCR$').firstMatch(value);
    if (page != null) {
      return '${page[1]}, page ${page[2]}: no extractable text; retry OCR';
    }
    return value;
  }

  static String heuristicChapter(String value, int start, int end) {
    if (RegExp(r'^第 \d+–\d+ 页（自动分段，未识别到章节标题）$').hasMatch(value)) {
      return 'Pages $start-$end (automatic segment; no chapter heading detected)';
    }
    if (RegExp(r'^前言与目录（第 1–\d+ 页）$').hasMatch(value)) {
      return 'Front Matter (pages 1-$end)';
    }
    return value;
  }
}
