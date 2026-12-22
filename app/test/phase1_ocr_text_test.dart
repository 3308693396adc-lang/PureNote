import 'package:flutter_test/flutter_test.dart';
import 'package:recording/scan/scan_service.dart';

void main() {
  test('CJK glyph spacing from Windows OCR is collapsed without joining Latin', () {
    expect(normalizeOcrText('录 音 助 手'), '录音助手');
    expect(
      normalizeOcrText('Recording 录 音 助 手 第 一 阶 段 验 收'),
      'Recording 录音助手第一阶段验收',
    );
    expect(
      normalizeOcrText('Mixed 中 英 文 OCR 2026 测 试 样 例'),
      'Mixed 中英文 OCR 2026 测试样例',
    );
    expect(
      normalizeOcrText('Book 笔 记 本 Note 记 录 快 速 跳 转'),
      'Book 笔记本 Note 记录快速跳转',
    );
  });

  test('full-width punctuation loses surrounding OCR spaces but lines survive', () {
    expect(
      normalizeOcrText('专 注 计 时 Focus Timer 23 ： 59'),
      '专注计时 Focus Timer 23：59',
    );
    expect(normalizeOcrText('第一行\n第 二 行'), '第一行\n第二行');
    expect(normalizeOcrText('Hello world, keep  spaces'), 'Hello world, keep  spaces');
  });

  test('captured Windows OCR output becomes readable mixed text', () {
    const raw =
        'Recording 录 音 助 手 第 一 阶 段 验 收\n'
        'Mixed 中 英 文 OCR 2026 测 试 样 例\n'
        'Book 笔 记 本 Note 记 录 快 速 跳 转\n'
        'AI 表 格 TabIe 渲 染 Render 正 常\n'
        '专 注 计 时 Focus Timer 23 ： 59';
    expect(
      normalizeOcrText(raw),
      'Recording 录音助手第一阶段验收\n'
      'Mixed 中英文 OCR 2026 测试样例\n'
      'Book 笔记本 Note 记录快速跳转\n'
      'AI 表格 TabIe 渲染 Render 正常\n'
      '专注计时 Focus Timer 23：59',
    );
  });
}
