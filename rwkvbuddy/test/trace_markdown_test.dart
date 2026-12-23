import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/trace_view.dart';

void main() {
  testWidgets('document traces show batch totals and local statistics', (
    tester,
  ) async {
    final agent = AgentController(autoConnect: false);
    addTearDown(agent.dispose);
    agent.run = {'id': 'current', 'status': 'completed'};
    agent.traces = [
      {
        'id': 'batch',
        'kind': 'model',
        'status': 'completed',
        'name': 'test-model',
        'input': {
          'documentBatch': {'step': 'read', 'index': 2, 'total': 7},
        },
      },
      {
        'id': 'table',
        'kind': 'model',
        'status': 'completed',
        'name': 'test-model',
        'input': {
          'tableSummary': {
            'all': {'count': 1502},
            'byMonth': List.filled(13, {}),
          },
        },
      },
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [TraceView(agent: agent, onExport: () {})],
          ),
        ),
      ),
    );
    expect(find.textContaining('第 2/7 批'), findsOneWidget);
    expect(find.text('解读本机统计结果'), findsOneWidget);
    expect(find.textContaining('1502 条记录 · 13 个月'), findsOneWidget);
    agent.traces = [
      {
        'id': 'mixed',
        'kind': 'model',
        'status': 'completed',
        'name': 'test-model',
        'input': {
          'evidence': [
            {'id': 'E5', 'path': 'F-6/流水.xls'},
          ],
          'tableSummaries': [
            {
              'id': 'E5',
              'all': {'count': 1502},
              'byMonth': List.filled(13, {}),
            },
          ],
          'sourceTexts': [
            {'path': 'other.txt', 'excerpt': '其他资料'},
          ],
        },
      },
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [TraceView(agent: agent, onExport: () {})],
          ),
        ),
      ),
    );
    expect(find.text('综合分析本机统计与其他资料'), findsOneWidget);
    expect(find.textContaining('F-6/流水.xls · 本机已逐行统计 1502'), findsOneWidget);
    expect(find.textContaining('other.txt · 4 字符片段'), findsOneWidget);
  });

  testWidgets(
    'only the page saved with default layout shows a warning, with raw diagnostics in details',
    (tester) async {
      final agent = AgentController(autoConnect: false);
      addTearDown(agent.dispose);
      final page = <String, dynamic>{
        'status': 'completed',
        'fileId': 'saved',
        'layoutTraceId': 'design',
        'designFallback': true,
      };
      const raw = '推理失败，请查看服务日志';
      final trace = <String, dynamic>{
        'id': 'design',
        'kind': 'html',
        'name': 'rwkv-g1n-7b-4119',
        'status': 'failed',
        'error': raw,
        'input': {'purpose': 'data-report-layout', 'pageIndex': 0},
      };
      agent.run = {
        'id': 'current',
        'status': 'partial',
        'htmlGeneration': {
          'pages': [
            page,
            {'status': 'failed'},
          ],
        },
      };
      agent.traces = [
        trace,
        {
          ...trace,
          'id': 'other',
          'error': '其他网页未能保存',
          'input': {'purpose': 'data-report-layout', 'pageIndex': 1},
        },
      ];
      Future<void> render() => tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [TraceView(agent: agent, onExport: () {})],
            ),
          ),
        ),
      );
      await render();
      expect(find.byIcon(Icons.warning_amber_rounded), findsOneWidget);
      expect(find.textContaining('已使用默认布局'), findsOneWidget);
      expect(find.text(raw), findsNothing);
      expect(find.text('其他网页未能保存'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('details-design')));
      await tester.pumpAndSettle();
      expect(find.textContaining(raw, findRichText: true), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('details-design')));
      await tester.pumpAndSettle();
      page['status'] = 'failed';
      await render();
      expect(find.byIcon(Icons.warning_amber_rounded), findsNothing);
      expect(find.text(raw), findsOneWidget);
      page['status'] = 'completed';
      page.remove('layoutTraceId');
      await render();
      expect(find.textContaining('已使用默认布局'), findsOneWidget);
    },
  );

  testWidgets('only retries of the same generation resolve a model error', (
    tester,
  ) async {
    final agent = AgentController(autoConnect: false);
    addTearDown(agent.dispose);
    const error = '模型持续重复空白和标点，已停止本次输出。';
    final trace = <String, dynamic>{
      'id': 'first',
      'answerPreview': '未完成的草稿',
      'kind': 'model',
      'name': 'Qwen4',
      'status': 'failed',
      'error': error,
      'context': {'generationId': 'one'},
      'input': {'question': '评价销售数据'},
    };
    final other = <String, dynamic>{
      'id': 'second',
      'kind': 'model',
      'name': 'Qwen4',
      'status': 'completed',
      'context': {'generationId': 'other'},
      'input': {'question': '评价销售数据'},
    };
    agent.run = {'id': 'run', 'status': 'running'};
    agent.traces = [trace, other];
    Future<void> render() => tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [TraceView(agent: agent, onExport: () {})],
          ),
        ),
      ),
    );
    await render();
    expect(find.text(error), findsOneWidget);
    other['context'] = trace['context'];
    other['status'] = 'running';
    await render();
    expect(find.textContaining('正在重新请求。'), findsOneWidget);
    expect(find.text(error), findsNothing);
    other['status'] = 'failed';
    other['error'] = '重试仍未完成';
    await render();
    expect(find.text(error), findsOneWidget);
    expect(find.text('重试仍未完成'), findsOneWidget);
    other.remove('error');
    other['status'] = 'completed';
    await render();
    expect(find.textContaining('自动重试已成功'), findsNothing);
    expect(find.textContaining('未完成的草稿', findRichText: true), findsNothing);
    expect(find.text('调用详情'), findsOneWidget);
    expect(find.textContaining(error, findRichText: true), findsNothing);
    await tester.tap(find.byKey(const ValueKey('details-second')));
    await tester.pumpAndSettle();
    expect(find.textContaining('自动重试已成功'), findsOneWidget);
    expect(find.textContaining(error, findRichText: true), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'file retries distinguish recovery, success and final failure while preserving original errors',
    (tester) async {
      final agent = AgentController(autoConnect: false);
      addTearDown(agent.dispose);
      const error = '财务汇总.xlsx：工作簿需要 1–8 个工作表';
      final failed = <String, dynamic>{
        'id': 'failed-file',
        'kind': 'tool',
        'name': 'files.create',
        'status': 'failed',
        'input': {
          'files': [
            {'name': '财务汇总.xlsx', 'content': '表格文字'},
          ],
        },
        'error': error,
      };
      final repair = <String, dynamic>{
        'id': 'repair',
        'kind': 'model',
        'name': 'rwkv',
        'status': 'completed',
        'input': {
          'deliveryFeedback': {'attempt': 1},
        },
        'output': '{"answer":"已提交"}',
      };
      final created = <String, dynamic>{
        'id': 'created-file',
        'kind': 'tool',
        'name': 'files.create',
        'status': 'completed',
        'input': {},
        'output': jsonEncode({
          'files': [
            {'name': '财务汇总.xlsx'},
          ],
        }),
      };
      agent.run = {'id': 'run', 'status': 'running'};
      agent.traces = [failed, repair];
      Future<void> render({Json? turn}) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: ListView(
                children: [
                  TraceView(agent: agent, turn: turn, onExport: () {}),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
      }

      await render();
      expect(find.textContaining('正在请求模型修正'), findsOneWidget);
      expect(find.text(error), findsNothing);
      agent.run!['status'] = 'completed';
      agent.traces.add(created);
      await render();
      expect(find.textContaining('后续已修复并生成文件'), findsOneWidget);
      expect(find.textContaining('正在请求模型修正'), findsNothing);
      expect(failed['status'], 'failed');
      expect(failed['error'], error);
      await tester.tap(find.byKey(const ValueKey('details-failed-file')));
      await tester.pumpAndSettle();
      expect(find.text(error), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('details-failed-file')));
      await tester.pumpAndSettle();
      final historical = <String, dynamic>{
        'id': 'older',
        'status': 'completed',
        'traces': [failed, repair, created],
      };
      agent.traces = [];
      await render(turn: historical);
      expect(find.textContaining('后续已修复并生成文件'), findsOneWidget);
      historical['traces'] = [
        failed,
        repair,
        {...created, 'output': '{"files":[{"name":"其他.xlsx"}]}'},
      ];
      await render(turn: historical);
      expect(find.textContaining('后续已修复并生成文件'), findsNothing);
      expect(find.text(error), findsOneWidget);
      historical['status'] = 'partial';
      historical['traces'] = [failed, repair];
      await render(turn: historical);
      expect(find.textContaining('正在请求模型修正'), findsNothing);
      expect(find.text(error), findsOneWidget);
    },
  );

  testWidgets(
    'history keeps recovered attempts in the final project step only',
    (tester) async {
      final agent = AgentController(autoConnect: false);
      addTearDown(agent.dispose);
      final model = <String, dynamic>{
        'kind': 'model',
        'name': 'Qwen4',
        'status': 'failed',
        'context': {'generationId': 'report'},
        'input': {'project': {}},
      };
      final turn = <String, dynamic>{
        'id': 'history',
        'status': 'partial',
        'traces': [
          {...model, 'id': 'a', 'error': '生成中断'},
          {
            ...model,
            'id': 'b',
            'error': '模型报告在句子中间结束',
            'errorCode': 'REPORT_INCOMPLETE',
          },
          {
            ...model,
            'id': 'c',
            'status': 'completed',
            'input': {'project': {}, 'reportRecovery': true},
          },
          {...model, 'id': 'd', 'context': {}, 'error': '独立请求失败'},
          {...model, 'id': 'e', 'context': {}, 'status': 'completed'},
        ],
      };
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: TraceView(agent: agent, turn: turn, onExport: () {}),
            ),
          ),
        ),
      );
      expect(find.text('独立请求失败'), findsOneWidget);
      expect(find.text('调用详情'), findsNWidgets(2));
      expect(find.textContaining('重新整理结论'), findsNothing);
      expect(
        find.textContaining('模型报告在句子中间结束', findRichText: true),
        findsNothing,
      );
      await tester.tap(find.byKey(const ValueKey('details-c')));
      await tester.pumpAndSettle();
      expect(find.textContaining('重新整理结论'), findsOneWidget);
      expect(find.textContaining('生成中断', findRichText: true), findsOneWidget);
      expect(
        find.textContaining('REPORT_INCOMPLETE', findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining('模型报告在句子中间结束', findRichText: true),
        findsOneWidget,
      );
    },
  );

  testWidgets('format recovery is shown separately from token truncation', (
    tester,
  ) async {
    final agent = AgentController(autoConnect: false);
    addTearDown(agent.dispose);
    agent.traces = [
      {
        'id': 'json-retry',
        'kind': 'model',
        'name': 'test-model',
        'status': 'completed',
        'input': {'question': '你是哪一家模型？', 'jsonRecovery': true},
        'output': '{"answer":"公开回答"}',
      },
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [TraceView(agent: agent, onExport: () {})],
          ),
        ),
      ),
    );
    expect(find.textContaining('已启用 JSON 输出模式'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('details-json-retry')));
    await tester.pumpAndSettle();
    expect(find.text('返回格式不符合要求，已启用 JSON 输出模式重新请求'), findsOneWidget);
    expect(find.textContaining('输出超限后重试'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('file reads render Markdown and retain exact raw text and JSON', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final agent = AgentController(autoConnect: false);
    addTearDown(agent.dispose);
    const content =
        '# 工程介绍\n\n支持 **文件分析** 与 `read_file`。\n\n'
        '| 模块 | 技术 |\n| --- | --- |\n| 界面 | Flutter |\n\n'
        '```text\napp/\n  src/\n```\n';
    agent.traces = [
      {
        'id': 'read-md',
        'kind': 'tool',
        'name': 'read_file',
        'status': 'completed',
        'input': {'path': 'README.MD'},
        'output': jsonEncode({
          'path': 'README.MD',
          'startLine': 1,
          'endLine': 12,
          'text': content,
        }),
      },
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            children: [TraceView(agent: agent, onExport: () {})],
          ),
        ),
      ),
    );
    expect(find.byType(MarkdownBody), findsOneWidget);
    expect(find.byType(Table), findsOneWidget);
    expect(find.text('工程介绍'), findsOneWidget);
    expect(find.text(content), findsNothing);
    await tester.tap(find.byKey(const ValueKey('source-read-md')));
    await tester.pumpAndSettle();
    expect(find.byType(MarkdownBody), findsNothing);
    expect(find.text(content), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('details-read-md')));
    await tester.pumpAndSettle();
    expect(find.text('文件正文'), findsOneWidget);
    expect(find.text('原始输出'), findsNothing);
    final raw = find.byKey(const ValueKey('raw-output-read-md'));
    await tester.ensureVisible(raw);
    await tester.tap(raw);
    await tester.pumpAndSettle();
    expect(find.text('原始输出'), findsOneWidget);
    expect(find.textContaining('"text": "# 工程介绍\\n'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'source code stays literal while public progress and drafts render Markdown',
    (tester) async {
      final agent = AgentController(autoConnect: false);
      addTearDown(agent.dispose);
      agent.traces = [
        {
          'id': 'code',
          'kind': 'tool',
          'name': 'read_file',
          'status': 'completed',
          'input': {'path': 'main.py'},
          'output': jsonEncode({
            'path': 'main.py',
            'text': '# heading\nvalue = "**literal**"',
          }),
        },
        {
          'id': 'model',
          'kind': 'model',
          'name': 'qwen',
          'status': 'running',
          'input': {'project': {}},
          'progress': '正在读取 **说明文档**。',
          'answerPreview': '## 项目功能\n\n- 文件分析\n- 成果导出',
        },
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: ListView(
              children: [TraceView(agent: agent, onExport: () {})],
            ),
          ),
        ),
      );
      expect(find.text('# heading\nvalue = "**literal**"'), findsOneWidget);
      expect(find.byType(MarkdownBody), findsNWidgets(2));
      expect(find.text('项目功能'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
