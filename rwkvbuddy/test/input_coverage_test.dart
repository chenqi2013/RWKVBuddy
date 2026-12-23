import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/trace_view.dart';

void main() {
  testWidgets('a completed attachment answer still shows rejected inputs', (
    tester,
  ) async {
    final summary = InputCoverage.forTurn({
      'status': 'completed',
      'attachments': [
        {'name': '正常.xls', 'status': 'parsed'},
        {'name': '损坏.xls', 'status': 'rejected', 'error': '文件损坏'},
      ],
    });
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: InputCoverage(coverage: summary!)),
      ),
    );
    expect(find.textContaining('已读取 1/2 个文件 · 1 个文件未能读取'), findsOneWidget);
    await tester.tap(find.text('资料使用情况 · 共 2 个文件'));
    await tester.pumpAndSettle();
    expect(find.text('无法处理：损坏.xls · 文件损坏'), findsOneWidget);
  });

  testWidgets('short coverage details stay at the left edge on a wide card', (
    tester,
  ) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: InputCoverage(
            coverage: {
              'total': 3,
              'parsed': 2,
              'provided': 1,
              'covered': 2,
              'excluded': [
                {'path': '旧表.xls', 'reason': '格式不支持'},
              ],
              'unread': [],
              'incomplete': [],
              'duplicates': [],
              'reused': [
                {'path': '副本.png', 'sourcePath': '原件.png', 'partial': false},
              ],
            },
          ),
        ),
      ),
    );
    expect(find.textContaining('本轮已提供 2/3 个文件 · 1 个文件未能读取'), findsOneWidget);
    final title = find.text('资料使用情况 · 共 3 个文件');
    await tester.tap(title);
    await tester.pumpAndSettle();
    final left = tester.getTopLeft(title).dx;
    expect(
      tester.getTopLeft(find.text('无法处理：旧表.xls · 格式不支持')).dx,
      closeTo(left, .1),
    );
    expect(
      tester.getTopLeft(find.text('相同内容已复用：副本.png → 原件.png')).dx,
      closeTo(left, .1),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'partial coverage exposes unread reasons and duplicate limitations',
    (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: InputCoverage(
              coverage: {
                'total': 5,
                'parsed': 3,
                'ocr': 1,
                'provided': 2,
                'covered': 3,
                'reused': [
                  {
                    'path': '副本.xlsx',
                    'sourcePath': '原件.xlsx',
                    'partial': false,
                  },
                ],
                'partial': true,
                'excluded': [
                  {'path': '发票.png', 'reason': '图片尚未进行 OCR'},
                ],
                'unread': ['合同.xlsx'],
                'incomplete': ['流水.csv'],
                'duplicates': [
                  ['原件.xlsx', '副本.xlsx'],
                ],
              },
            ),
          ),
        ),
      );
      expect(find.text('资料使用情况 · 共 5 个文件'), findsOneWidget);
      expect(find.textContaining('结论范围以本轮实际获得的正文为准'), findsOneWidget);
      expect(find.textContaining('图片 OCR 1 个'), findsOneWidget);
      await tester.tap(find.text('资料使用情况 · 共 5 个文件'));
      await tester.pumpAndSettle();
      expect(find.textContaining('发票.png · 图片尚未进行 OCR'), findsOneWidget);
      expect(find.text('可按需查阅：合同.xlsx'), findsOneWidget);
      expect(find.text('本轮使用节选：流水.csv'), findsOneWidget);
      expect(find.textContaining('不等于解析失败'), findsOneWidget);
      expect(find.text('相同内容已复用：副本.xlsx → 原件.xlsx'), findsOneWidget);
      final left = tester.getTopLeft(find.text('资料使用情况 · 共 5 个文件')).dx;
      for (final label in [
        '无法处理：发票.png · 图片尚未进行 OCR',
        '可按需查阅：合同.xlsx',
        '本轮使用节选：流水.csv',
        '相同内容已复用：副本.xlsx → 原件.xlsx',
      ]) {
        expect(tester.getTopLeft(find.text(label)).dx, closeTo(left, .1));
      }
      expect(find.textContaining('这不代表重复入账'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
