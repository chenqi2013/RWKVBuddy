import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/main.dart';

void main() {
  testWidgets(
    'long document progress distinguishes reading and final summary',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = AgentController(autoConnect: false);
      addTearDown(agent.dispose);
      agent.busy = true;
      agent.run = {
        'id': 'batch-live',
        'mode': 'rwkv',
        'status': 'running',
        'question': '分析文档',
        'messages': <Json>[],
        'batchProgress': {'total': 26, 'completed': 22, 'remainingSeconds': 68},
      };
      await tester.pumpWidget(MyApp(controller: agent));
      expect(find.textContaining('已完成 22/26 批'), findsOneWidget);
      expect(find.textContaining('预计还需 1 分 8 秒'), findsOneWidget);
      agent.run!['batchProgress'] = {'total': 26, 'completed': 26};
      agent.update();
      await tester.pump();
      expect(find.textContaining('26/26 批 · 正在汇总结论'), findsOneWidget);
      agent.run!['status'] = 'cancelled';
      agent.busy = false;
      agent.update();
      await tester.pump();
      expect(find.byKey(const Key('document-progress')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('OCR count and live status replace the first-token placeholder', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final agent = AgentController(autoConnect: false);
    addTearDown(agent.dispose);
    agent.busy = true;
    agent.run = {
      'id': 'ocr-live',
      'mode': 'rwkv',
      'status': 'running',
      'question': '识别票据',
      'team': agent.team,
      'messages': <Json>[],
      'ocrProgress': <String, dynamic>{
        'total': 30,
        'completed': 4,
        'failed': 1,
        'current': '5.jpg',
        'phase': 'waiting',
      },
    };
    await tester.pumpWidget(MyApp(controller: agent));
    expect(find.text('等待首个 token'), findsNothing);
    expect(find.text('图片 OCR 进行中'), findsOneWidget);
    expect(find.text('图片 OCR · 已识别 4/30 张 · 失败 1 张'), findsOneWidget);
    expect(find.text('5.jpg · 等待识别输出'), findsOneWidget);
    final progress = agent.run!['ocrProgress'] as Json;
    progress['phase'] = 'streaming';
    progress['generation'] = {
      'completionTokens': 200,
      'source': 'usage',
      'tokensPerSecond': 25.0,
    };
    agent.update();
    await tester.pump();
    expect(
      find.text('5.jpg · 正在识别 · 200 tokens · 25.0 tokens/s'),
      findsOneWidget,
    );
    progress['active'] = [
      {'name': '5.jpg'},
      {'name': '6.jpg'},
    ];
    agent.update();
    await tester.pump();
    expect(find.text('图片 OCR · 已识别 4/30 张 · 失败 1 张 · 并发 2 张'), findsOneWidget);
    agent.busy = false;
    agent.run!['status'] = 'cancelled';
    agent.update();
    await tester.pump();
    expect(find.text('图片 OCR · 已识别 4/30 张 · 失败 1 张 · 已中断'), findsOneWidget);
    expect(find.textContaining('5.jpg ·'), findsNothing);
    progress.addAll({'completed': 29, 'failed': 1, 'phase': 'completed'});
    agent.run!['status'] = 'partial';
    agent.update();
    await tester.pump();
    expect(find.text('图片 OCR · 已识别 29/30 张 · 失败 1 张'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
