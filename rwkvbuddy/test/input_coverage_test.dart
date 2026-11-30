import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/trace_view.dart';

void main() {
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
      expect(find.text('分析范围 · 共 5 个文件'), findsOneWidget);
      expect(find.textContaining('不能据此判断全部文件无风险'), findsOneWidget);
      expect(find.textContaining('图片 OCR 1 个'), findsOneWidget);
      await tester.tap(find.text('分析范围 · 共 5 个文件'));
      await tester.pumpAndSettle();
      expect(find.textContaining('发票.png · 图片尚未进行 OCR'), findsOneWidget);
      expect(find.text('未读取：合同.xlsx'), findsOneWidget);
      expect(find.text('仅部分正文：流水.csv'), findsOneWidget);
      expect(find.textContaining('这不代表重复入账'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
