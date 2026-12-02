import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/main.dart';
import 'package:rwkvbuddy/usage_summary.dart';

void main() {
  test(
    'new and empty saved settings use reference rates while custom prices survive',
    () {
      final agent = AgentController(autoConnect: false);
      addTearDown(agent.dispose);
      expect(agent.usageComparison, defaultUsageComparison);
      expect(resolveUsageComparison({}), defaultUsageComparison);
      expect(
        resolveUsageComparison({'inputPerMillion': -1}),
        defaultUsageComparison,
      );
      final custom = {
        'name': '我的单价',
        'inputPerMillion': 0,
        'outputPerMillion': 2.5,
      };
      expect(resolveUsageComparison(custom), custom);
    },
  );

  test('usage sums model requests including retries and OCR once', () {
    final usage = TokenUsage(
      [
        {
          'kind': 'model',
          'status': 'failed',
          'generation': {
            'promptTokens': 1000,
            'completionTokens': 100,
            'source': 'usage',
          },
        },
        {
          'kind': 'model',
          'generation': {
            'promptTokens': 2000,
            'completionTokens': 200,
            'source': 'usage',
          },
        },
        {
          'kind': 'tool',
          'generation': {'completionTokens': 999},
        },
      ],
      ocr: {'promptTokens': 3000, 'completionTokens': 300, 'source': 'usage'},
    );
    expect(usage.total, 6600);
    expect(usage.inputComplete, isTrue);
    expect(
      usage.referenceCost({'inputPerMillion': 1, 'outputPerMillion': 2}),
      closeTo(.0072, .00000001),
    );
    expect(tokenCount(1234567), '1,234,567');
    final partial = TokenUsage([
      {
        'kind': 'model',
        'generation': {'completionTokens': 12, 'source': 'estimated'},
      },
    ]);
    expect(partial.inputComplete, isFalse);
    expect(partial.estimated, isTrue);
    expect(partial.total, 12);
    final partialOcr = TokenUsage(
      [],
      ocr: {'promptTokens': 150, 'completionTokens': 7, 'inputComplete': false},
    );
    expect(partialOcr.total, 157);
    expect(partialOcr.inputComplete, isFalse);
  });

  testWidgets(
    'usage discloses missing input, never invents savings, and prices can be saved',
    (tester) async {
      final agent = AgentController(autoConnect: false);
      addTearDown(agent.dispose);
      final records = <Json>[
        {
          'kind': 'model',
          'generation': {'completionTokens': 500, 'source': 'estimated'},
        },
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListenableBuilder(
              listenable: agent,
              builder: (context, _) => UsageSummary(
                agent: agent,
                turn: {'id': 'one'},
                records: records,
              ),
            ),
          ),
        ),
      );
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      for (final width in [420.0, 1200.0]) {
        tester.view.physicalSize = Size(width, 900);
        await tester.pump();
        final panel = tester.getRect(
          find.byKey(const ValueKey('usage-summary-one')),
        );
        final edit = tester.getRect(
          find.byKey(const ValueKey('usage-edit-one')),
        );
        expect(panel.right - edit.right, closeTo(17, .1));
        expect(tester.takeException(), isNull);
      }
      expect(find.text('≈ 500 tokens'), findsOneWidget);
      expect(find.textContaining('部分输入 token 未回传'), findsOneWidget);
      expect(find.textContaining('预计节省'), findsNothing);
      expect(find.text('云端 API 费用参考'), findsOneWidget);
      expect(find.text('≈ \$0.000300'), findsOneWidget);
      await tester.tap(find.text('调整对比单价'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('usage-input-price')))
            .controller!
            .text,
        '0.15',
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('usage-output-price')))
            .controller!
            .text,
        '0.6',
      );
      await tester.enterText(find.byKey(const Key('usage-input-price')), '-1');
      await tester.enterText(find.byKey(const Key('usage-output-price')), '2');
      await tester.tap(find.text('保存单价'));
      await tester.pump();
      expect(find.text('请输入大于或等于 0 的有效美元单价'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('usage-input-price')), '1');
      await tester.tap(find.text('保存单价'));
      await tester.pumpAndSettle();
      expect(agent.usageComparison['inputPerMillion'], 1);
      expect(find.text('云端 API 费用参考'), findsOneWidget);
      expect(find.text('≈ \$0.001000'), findsOneWidget);
      expect(find.textContaining('预计节省'), findsNothing);
      agent.setUsageComparison({...agent.usageComparison, 'selfHosted': true});
      await tester.pump();
      expect(find.text('预计节省云端 API 费用'), findsOneWidget);
      await tester.tap(find.text('调整对比单价'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('恢复默认'));
      await tester.pumpAndSettle();
      expect(agent.usageComparison, defaultUsageComparison);
      expect(find.text('≈ \$0.000300'), findsOneWidget);
      expect(find.textContaining('预计节省'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 350));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'settings and usage panel edit the same prices without losing the settings page',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = AgentController(autoConnect: false);
      addTearDown(agent.dispose);
      agent.run = {
        'id': 'settings-prices',
        'question': '测试费用',
        'status': 'completed',
        'mode': 'rwkv',
      };
      await tester.pumpWidget(MyApp(controller: agent));
      await tester.tap(find.byTooltip('模型服务'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('settings-usage-prices')));
      await tester.pumpAndSettle();
      expect(find.text('费用对比单价'), findsOneWidget);
      await tester.enterText(find.byKey(const Key('usage-input-price')), '2.5');
      await tester.enterText(
        find.byKey(const Key('usage-output-price')),
        '3.5',
      );
      await tester.tap(find.text('保存单价'));
      await tester.pumpAndSettle();
      expect(agent.usageComparison['inputPerMillion'], 2.5);
      expect(find.byKey(const Key('settings-usage-prices')), findsOneWidget);
      await tester.tap(find.byTooltip('关闭设置'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('输入 \$2.5 / 百万，输出 \$3.5 / 百万'),
        findsOneWidget,
      );
      await tester.tap(
        find.byKey(const ValueKey('usage-edit-settings-prices')),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('usage-input-price')))
            .controller!
            .text,
        '2.5',
      );
      expect(
        tester
            .widget<TextField>(find.byKey(const Key('usage-output-price')))
            .controller!
            .text,
        '3.5',
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
