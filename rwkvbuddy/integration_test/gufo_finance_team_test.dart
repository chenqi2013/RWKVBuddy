import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/main.dart';

// Explicit opt-in: uses real files and a real inference server, with no mock.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const workspace = String.fromEnvironment('FINANCE_TEST_DIRECTORY');
  const baseUrl = String.fromEnvironment('FINANCE_TEST_API');
  testWidgets(
    'real finance team finishes all experts and host summary',
    (tester) async {
      final apiKey = Platform.environment['GUFO_API_KEY'] ?? '';
      expect(apiKey, isNotEmpty, reason: 'Set GUFO_API_KEY for the live test');
      final output = Directory('build/gufo-finance-ui-verification').absolute;
      await output.create(recursive: true);
      final session = await Directory.systemTemp.createTemp(
        'buddy-live-finance-',
      );
      final agent = AgentController(
        serviceEnvironment: {'RWKVBUDDY_DATA_DIR': '${session.path}/runs'},
      );
      addTearDown(() async {
        await agent.shutdown();
        agent.dispose();
      });
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MyApp(controller: agent),
        ),
      );
      Future<void> until(bool Function() done, Duration timeout) async {
        final deadline = DateTime.now().add(timeout);
        while (!done() && DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(milliseconds: 100));
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
        expect(done(), isTrue, reason: agent.error);
      }

      await until(() => agent.connected, const Duration(seconds: 30));
      agent.mode = 'rwkv';
      agent.groupChat = true;
      agent.team = {
        'name': '财务分析团队',
        'speakingMode': 'assigned',
        'members': [
          {
            'id': 'finance',
            'name': '财务分析师',
            'prompt': '分析所选财务资料中的收入、成本、利润、预算和现金流，保留原始单位及统计口径，标明缺失数据和待核实事项。',
          },
          {
            'id': 'analyst',
            'name': '数据分析师',
            'prompt': '核对本地表格和文档的数据口径，比较趋势、差异和异常，必要时调用计算工具，不将不同口径数据直接合并。',
          },
          {
            'id': 'risk',
            'name': '风险评估师',
            'prompt': '从保守、审慎角度检查资料里的潜在风险和不利情形，区分证据、假设和未知，给出可执行的核验清单。',
          },
        ],
      };
      agent.config = {
        'name': 'Gufo · 395',
        'baseUrl': baseUrl,
        'apiKey': apiKey,
        'protocol': 'chat',
        'model': 'qwen3.8-flash-next',
        'inferenceMode': 'online',
        'maxTokens': 16384,
        'requestTimeoutSeconds': 900,
        'concurrency': 2,
        'temperature': 0.2,
        'enableThinking': false,
        'jsonOutput': true,
      };
      agent.workspace = workspace;
      agent.sourceMode = 'directory';
      agent.inputsChanged = true;
      agent.update();
      await tester.pumpAndSettle();
      tester.testTextInput.register();
      addTearDown(tester.testTextInput.unregister);
      await tester.enterText(
        find.byType(TextField).first,
        '分析这些表格中的关键数据、变化趋势和异常，整理结论。',
      );
      await tester.pump();
      await tester.ensureVisible(find.byKey(const Key('send-message')));
      await tester.tap(find.byKey(const Key('send-message')));
      await until(() => agent.busy, const Duration(seconds: 10));
      await until(
        () => agent.run != null && !agent.busy,
        const Duration(minutes: 29),
      );
      final run = {...agent.run!, 'traces': agent.traces};
      await File(
        '${output.path}/run.json',
      ).writeAsString(const JsonEncoder.withIndent('  ').convert(run));
      await File('${output.path}/report.md').writeAsString(agent.report);
      expect(agent.error, isEmpty);
      final messages = (run['messages'] as List).cast<Map>();
      for (final role in ['finance', 'analyst', 'risk', 'host']) {
        expect(
          messages.any(
            (m) => m['roleId'] == role && m['status'] == 'completed',
          ),
          isTrue,
          reason: '$role must finish',
        );
      }
      expect(messages.last['final'], isTrue);
      expect(agent.answer.length, greaterThan(100));
      expect(
        agent.traces.where(
          (t) => t['kind'] == 'model' && t['status'] != 'completed',
        ),
        isEmpty,
      );
      final coverage = run['coverage'] as Map;
      expect(coverage['provided'], greaterThanOrEqualTo(9));
      expect(coverage['ocr'], greaterThan(0));
      expect(
        (coverage['excluded'] as List).any(
          (item) => item['path'].toString().endsWith('.xls'),
        ),
        isTrue,
      );
      expect(
        run['status'],
        'partial',
        reason: 'Legacy XLS and any unread OCR text remain explicitly excluded',
      );
      final runId = agent.runId;
      final answer = agent.answer;
      final persisted =
          jsonDecode(
                await File('${agent.dataRoot}/$runId/run.json').readAsString(),
              )
              as Map;
      expect(persisted['answer'], answer);
      expect(
        (persisted['messages'] as List).every(
          (message) => message['status'] == 'completed',
        ),
        isTrue,
      );
      agent.newTask();
      agent.load(runId);
      await until(() => agent.runId == runId, const Duration(seconds: 15));
      expect(agent.answer, answer);
      expect((agent.run!['messages'] as List).length, 4);
      expect(agent.run!['coverage']['provided'], coverage['provided']);
      await tester.pump();
      final boundary =
          capture.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File(
        '${output.path}/summary.png',
      ).writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    },
    skip: workspace.isEmpty || baseUrl.isEmpty,
    timeout: const Timeout(Duration(minutes: 35)),
  );
}
