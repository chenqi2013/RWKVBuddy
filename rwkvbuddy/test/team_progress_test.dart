import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/main.dart';
import 'package:rwkvbuddy/team_chat.dart';
import 'package:rwkvbuddy/trace_view.dart';

void main() {
  testWidgets('queued peers never hide live group tokens and counts reconcile', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final agent = AgentController(autoConnect: false);
    addTearDown(agent.dispose);
    agent.run = {
      'id': 'live',
      'mode': 'rwkv',
      'question': '讨论',
      'status': 'running',
      'team': agent.team,
      'messages': <Json>[],
    };
    agent.traces = [
      {
        'id': 'first',
        'kind': 'model',
        'roleId': 'strategy',
        'status': 'running',
        'phase': 'waiting',
        'input': {},
      },
      {
        'id': 'queued',
        'kind': 'model',
        'roleId': 'copywriter',
        'status': 'running',
        'phase': 'queued',
        'input': {},
      },
    ];
    await tester.pumpWidget(MyApp(controller: agent));
    expect(find.byKey(const Key('generation-speed')), findsOneWidget);
    expect(find.text('等待首个 token'), findsOneWidget);
    agent.traces.first['generation'] = {
      'completionTokens': 2,
      'source': 'estimated',
      'tokensPerSecond': null,
    };
    agent.traces.first['phase'] = 'streaming';
    agent.update();
    await tester.pump();
    expect(find.text('≈ 2 tokens · 等待生成'), findsOneWidget);
    agent.traces.first['generation'] = {
      'completionTokens': 12,
      'source': 'estimated',
      'tokensPerSecond': 10.0,
    };
    agent.update();
    await tester.pump();
    expect(find.text('≈ 12 tokens · ≈ 10.0 tokens/s'), findsOneWidget);
    // Another request becomes active while the first finishes. Total count stays,
    // but its old speed must not be reported as the current generation speed.
    agent.traces.first['status'] = 'completed';
    agent.traces.first['generation'] = {
      'completionTokens': 8,
      'source': 'usage',
      'tokensPerSecond': 6.0,
    };
    agent.update();
    await tester.pump();
    expect(find.text('8 tokens · 排队中'), findsOneWidget);
    agent.traces.last['phase'] = 'streaming';
    agent.traces.last['generation'] = {
      'completionTokens': 4,
      'source': 'tokens',
      'tokensPerSecond': 5.0,
    };
    agent.update();
    await tester.pump();
    expect(find.text('12 tokens · 5.0 tokens/s'), findsOneWidget);
    agent.traces.add({
      'id': 'third',
      'kind': 'model',
      'status': 'running',
      'generation': {
        'completionTokens': 3,
        'source': 'tokens',
        'tokensPerSecond': 2.0,
      },
      'input': {},
    });
    expect(agent.generationSpeed?['tokensPerSecond'], 7.0);
    expect(agent.generationSpeed?['completionTokens'], 15);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  });

  for (final history in [false, true]) {
    testWidgets(
      'role process isolates tools, errors and planning in ${history ? 'history' : 'live'} group',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 2000);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        final agent = AgentController(autoConnect: false);
        addTearDown(agent.dispose);
        final turn = <String, dynamic>{
          'id': 'group',
          'status': 'running',
          'team': agent.team,
          'messages': [
            {
              'id': 'a',
              'roleId': 'strategy',
              'name': '策划',
              'status': 'running',
            },
            {
              'id': 'b',
              'roleId': 'developer',
              'name': '研发',
              'status': 'running',
            },
          ],
        };
        final records = <Json>[
          {
            'id': 'prep',
            'name': 'input.read',
            'kind': 'read',
            'roleId': null,
            'status': 'completed',
            'input': {'sourceMode': 'text'},
            'output': {},
          },
          {
            'id': 'allocation',
            'name': 'qwen',
            'kind': 'model',
            'roleId': 'host',
            'status': 'completed',
            'input': {'members': []},
            'progress': '按职责分配',
            'output': {},
          },
          {
            'id': 'a-tool',
            'name': 'calculator',
            'kind': 'tool',
            'roleId': 'strategy',
            'messageId': 'a',
            'status': 'completed',
            'input': {'expression': '12*3'},
            'output': {'result': 36},
          },
          {
            'id': 'a-model',
            'name': 'qwen',
            'kind': 'model',
            'roleId': 'strategy',
            'messageId': 'a',
            'status': 'running',
            'phase': 'streaming',
            'input': {},
            'generation': {'completionTokens': 7, 'source': 'usage'},
          },
          {
            'id': 'b-tool',
            'name': 'read_file',
            'kind': 'tool',
            'roleId': 'developer',
            'messageId': 'b',
            'status': 'failed',
            'input': {'path': '研发专属.txt'},
            'error': '研发读取失败',
          },
        ];
        if (history) {
          turn['traces'] = records;
          agent.run = {'id': 'other'};
          agent.traces = [
            {'id': 'unrelated', 'kind': 'model'},
          ];
        } else {
          agent.run = turn;
          agent.traces = records;
        }
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SingleChildScrollView(
                child: TeamConversation(
                  agent: agent,
                  turn: turn,
                  trace: TraceView(
                    agent: agent,
                    turn: turn,
                    sharedOnly: true,
                    onExport: () {},
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        // Process details are opt-in so parallel cards prioritize the answers.
        for (final id in ['a', 'b']) {
          await tester.tap(
            find
                .descendant(
                  of: find.byKey(ValueKey('role-process-group-$id')),
                  matching: find.byType(ListTile),
                )
                .first,
          );
          await tester.pump(const Duration(milliseconds: 300));
        }
        final a = find.byKey(const ValueKey('role-traces-a'));
        final b = find.byKey(const ValueKey('role-traces-b'));
        expect(
          find.descendant(of: a, matching: find.textContaining('12*3 = 36')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: a, matching: find.textContaining('7 tokens')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: a, matching: find.textContaining('研发读取失败')),
          findsNothing,
        );
        expect(
          find.descendant(of: b, matching: find.textContaining('研发读取失败')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: b, matching: find.textContaining('12*3')),
          findsNothing,
        );
        expect(find.text('公共资料准备'), findsOneWidget);
        final planning = find.byKey(
          const ValueKey('role-process-group-planning-group'),
        );
        await tester.tap(
          find.descendant(of: planning, matching: find.text('执行过程 · 1 步')),
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.byKey(const ValueKey('role-traces-planning-group')),
          findsOneWidget,
        );
        expect(tester.widget<TraceView>(a).traceIds, {'a-tool', 'a-model'});
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
