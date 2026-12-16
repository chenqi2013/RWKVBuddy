import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/main.dart';
import 'package:rwkvbuddy/team_chat.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    final font = File('C:/Windows/Fonts/msyh.ttc');
    if (await font.exists()) {
      final bytes = ByteData.sublistView(await font.readAsBytes());
      for (final family in [
        'PingFang SC',
        'Microsoft YaHei',
        'Roboto',
        'Ahem',
        'FlutterTest',
      ]) {
        final loader = FontLoader(family)..addFont(Future.value(bytes));
        await loader.load();
      }
      final icons = FontLoader('MaterialIcons');
      icons.addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
      await icons.load();
    }
  });

  for (final width in [420.0, 820.0, 1200.0]) {
    testWidgets(
      'role cards keep independent progress, status and tables at $width',
      (tester) async {
        tester.view.physicalSize = Size(width, 1800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final agent = AgentController(autoConnect: false);
        addTearDown(agent.dispose);
        final turn = <String, dynamic>{
          'id': 'cards',
          'status': 'running',
          'team': {...agent.team, 'speakingMode': 'parallel'},
          'messages': [
            {
              'id': 'one',
              'roleId': 'strategy',
              'name': '策划',
              'status': 'completed',
              'content':
                  '### 核心结论\n优先处理已核实的差异。\n\n| 项目 | 结果 |\n| --- | --- |\n| 预算 | 1200 元 |\n\n- 核对来源 [E1]',
            },
            {
              'id': 'two',
              'roleId': 'copywriter',
              'name': '文案',
              'status': 'running',
            },
            {
              'id': 'three',
              'roleId': 'designer',
              'name': '设计',
              'status': 'failed',
              'error': '请重试该请求',
            },
          ],
        };
        agent.run = turn;
        agent.traces = [
          {
            'id': 'two-model',
            'kind': 'model',
            'roleId': 'copywriter',
            'messageId': 'two',
            'status': 'running',
            'phase': 'queued',
            'input': {},
            'answerPreview': '- 已整理目标\n- 正在核对内容',
          },
        ];
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: TeamConversation(
                  agent: agent,
                  turn: turn,
                  trace: const Text('公共资料'),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final first = tester.getTopLeft(
          find.byKey(const ValueKey('role-column-strategy')),
        );
        final second = tester.getTopLeft(
          find.byKey(const ValueKey('role-column-copywriter')),
        );
        if (width >= 660) {
          expect(first.dy, second.dy);
          expect(second.dx, greaterThan(first.dx));
        } else {
          expect(second.dy, greaterThan(first.dy));
        }
        expect(find.text('等待模型资源'), findsOneWidget);
        for (final id in ['one', 'two', 'three']) {
          final card = tester.getRect(find.byKey(ValueKey('role-message-$id')));
          final badge = tester.getRect(find.byKey(ValueKey('role-status-$id')));
          expect(card.right - badge.right, closeTo(14, .1));
        }
        expect(find.text('研发 · 等待发言'), findsOneWidget);
        expect(find.text('请重试该请求'), findsOneWidget);
        expect(find.byType(Table), findsOneWidget);
        for (final entry in {
          'one': const Color(0xFF15803D),
          'two': const Color(0xFFB45309),
          'three': const Color(0xFFDC2626),
        }.entries) {
          final material = tester.widget<Material>(
            find.byKey(ValueKey('role-message-${entry.key}')),
          );
          final border = (material.shape! as RoundedRectangleBorder).side;
          expect(border.color, entry.value);
          expect(border.width, 2);
        }
        expect(roleStatusColor('失败'), isNot(roleStatusColor('已完成')));
        agent.traces.last['phase'] = 'streaming';
        agent.run!['status'] = 'interrupted';
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: TeamConversation(
                  agent: agent,
                  turn: turn,
                  trace: const Text('公共资料'),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(find.text('已中断'), findsOneWidget);
        final stopped = tester.widget<Material>(
          find.byKey(const ValueKey('role-message-two')),
        );
        expect(
          (stopped.shape! as RoundedRectangleBorder).side.color,
          const Color(0xFFC2410C),
        );
        expect(find.byType(CircularProgressIndicator), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'each row divides all available width without reserving empty role slots',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 2200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = AgentController(autoConnect: false);
      addTearDown(agent.dispose);
      for (final count in [1, 2, 3, 5, 6]) {
        final members = <Json>[
          for (var index = 0; index < count; index++)
            {'id': 'member-$index', 'name': '专家$index', 'prompt': '核对资料'},
        ];
        final turn = <String, dynamic>{
          'id': 'width-$count',
          'status': 'completed',
          'team': {'name': '测试团队', 'members': members},
          'messages': <Json>[],
        };
        agent.run = turn;
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: TeamConversation(
                  agent: agent,
                  turn: turn,
                  trace: const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final grid = tester.getRect(
          find.byKey(ValueKey('role-grid-width-$count')),
        );
        final rows = <double, List<Rect>>{};
        for (final member in members) {
          final card = tester.getRect(
            find.byKey(ValueKey('role-column-${member['id']}')),
          );
          rows.putIfAbsent(card.top, () => []).add(card);
        }
        for (final row in rows.values) {
          expect(row.first.left, closeTo(grid.left, .1));
          expect(row.last.right, closeTo(grid.right, .1));
          for (final card in row) {
            expect(card.width, closeTo(row.first.width, .1));
          }
        }
        expect(tester.takeException(), isNull);
      }
    },
  );

  testWidgets(
    'desktop group uses available width and keeps usage visible with structured cards',
    (tester) async {
      tester.view.physicalSize = const Size(1600, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = AgentController(autoConnect: false)..groupChat = true;
      addTearDown(agent.dispose);
      agent.run = {
        'id': 'preview',
        'question': '请各位分析方案，列出预算、执行步骤和待确认事项。',
        'status': 'running',
        'mode': 'rwkv',
        'team': {...agent.team, 'speakingMode': 'parallel'},
        'messages': [
          {
            'id': 'one',
            'roleId': 'strategy',
            'name': '策划',
            'status': 'completed',
            'content':
                '### 建议分阶段推进\n先确认用户和目标，再安排预算。\n\n| 阶段 | 交付物 |\n| --- | --- |\n| 预热 | 活动预告 |\n| 发布 | 产品介绍 |\n| 复盘 | 数据总结 |\n\n### 待确认\n- 预算总额\n- 活动截止时间',
          },
          {
            'id': 'two',
            'roleId': 'copywriter',
            'name': '文案',
            'status': 'running',
          },
          {
            'id': 'three',
            'roleId': 'designer',
            'name': '设计',
            'status': 'completed',
            'content':
                '### 信息呈现\n1. 首屏突出产品价值和关键数据。\n2. 以表格对比方案。\n3. 为待办设置负责人和期限。',
          },
          {
            'id': 'four',
            'roleId': 'developer',
            'name': '研发',
            'status': 'running',
          },
        ],
      };
      agent.traces = [
        {
          'id': 'one-model',
          'roleId': 'strategy',
          'messageId': 'one',
          'kind': 'model',
          'status': 'completed',
          'input': {},
          'generation': {
            'promptTokens': 12000,
            'completionTokens': 800,
            'source': 'usage',
          },
        },
        {
          'id': 'two-model',
          'roleId': 'copywriter',
          'messageId': 'two',
          'kind': 'model',
          'status': 'running',
          'phase': 'streaming',
          'input': {},
          'progress': '正在整理发布文案与行动建议。',
          'answerPreview': '### 发布文案\n- 突出核心价值\n- 用具体案例解释收益',
          'generation': {
            'completionTokens': 320,
            'source': 'estimated',
            'tokensPerSecond': 26.0,
          },
        },
        {
          'id': 'four-model',
          'roleId': 'developer',
          'messageId': 'four',
          'kind': 'model',
          'status': 'running',
          'phase': 'queued',
          'input': {},
        },
      ];
      final capture = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: capture,
          child: MyApp(controller: agent),
        ),
      );
      await tester.pump(const Duration(milliseconds: 350));
      final first = tester.getTopLeft(
        find.byKey(const ValueKey('role-column-strategy')),
      );
      final third = tester.getTopLeft(
        find.byKey(const ValueKey('role-column-designer')),
      );
      expect(third.dy, greaterThan(first.dy));
      expect(third.dx, closeTo(first.dx, .1));
      final last = tester.getRect(
        find.byKey(const ValueKey('role-column-developer')),
      );
      expect(last.right, closeTo(1600 - 28, .1));
      expect(find.text('≈ 13,120 tokens'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.runAsync(() async {
        final boundary =
            capture.currentContext!.findRenderObject()!
                as RenderRepaintBoundary;
        final picture = await boundary.toImage(pixelRatio: 1);
        final bytes = await picture.toByteData(format: ui.ImageByteFormat.png);
        final output = File('build/ui-screenshots/parallel-role-cards.png');
        await output.parent.create(recursive: true);
        await output.writeAsBytes(bytes!.buffer.asUint8List());
        picture.dispose();
      });
      // Wide desktop windows must use the full pane instead of a centered cap.
      tester.view.physicalSize = const Size(2600, 1100);
      await tester.pump();
      final wideGrid = tester.getRect(
        find.byKey(const ValueKey('role-grid-preview')),
      );
      expect(wideGrid.left, closeTo(248 + 28, .1));
      expect(wideGrid.right, closeTo(2600 - 28, .1));
      final wideFirst = tester.getSize(
        find.byKey(const ValueKey('role-column-strategy')),
      );
      final wideLast = tester.getRect(
        find.byKey(const ValueKey('role-column-developer')),
      );
      expect(wideLast.width, closeTo(wideFirst.width, .1));
      expect(wideFirst.width, closeTo((wideGrid.width - 12) / 2, .1));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
