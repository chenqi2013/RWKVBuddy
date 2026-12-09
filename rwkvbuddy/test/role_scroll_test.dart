import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/team_chat.dart';

void main() {
  testWidgets(
    'live roles keep a compact process, respect collapse and prioritize completed answers',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = AgentController(autoConnect: false);
      addTearDown(agent.dispose);
      final turn = <String, dynamic>{
        'id': 'scroll',
        'status': 'running',
        'team': {
          ...agent.team,
          'members': (agent.team['members'] as List).take(2).toList(),
        },
        'messages': [
          {'id': 'a', 'roleId': 'strategy', 'name': '策划', 'status': 'running'},
          {
            'id': 'b',
            'roleId': 'copywriter',
            'name': '文案',
            'status': 'running',
          },
        ],
      };
      agent.run = turn;
      for (final role in {'a': 'strategy', 'b': 'copywriter'}.entries) {
        for (var index = 0; index < 8; index++) {
          agent.traces.add({
            'id': '${role.key}-tool-$index',
            'roleId': role.value,
            'messageId': role.key,
            'kind': 'tool',
            'name': 'calculator',
            'status': 'completed',
            'input': {'expression': '$index+1'},
            'output': jsonEncode({'result': index + 1}),
          });
        }
        agent.traces.add({
          'id': '${role.key}-model',
          'roleId': role.value,
          'messageId': role.key,
          'kind': 'model',
          'name': 'test-model',
          'status': 'running',
          'phase': 'streaming',
          'input': {},
          'progress': '核对本轮资料',
          'answerPreview': List.generate(
            30,
            (i) => '- ${role.key} 数据结论 $i',
          ).join('\n\n'),
        });
      }
      Widget screen() => MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: TeamConversation(
              agent: agent,
              turn: turn,
              trace: const SizedBox.shrink(),
            ),
          ),
        ),
      );
      Future<void> follow() async {
        for (var frame = 0; frame < 24; frame++) {
          await tester.pump(const Duration(milliseconds: 32));
        }
      }

      Finder view(String kind, String role) =>
          find.byKey(ValueKey('role-$kind-scroll-${turn['id']}-$role'));
      ScrollController controller(String kind, String role) =>
          tester.widget<SingleChildScrollView>(view(kind, role)).controller!;
      void atBottom(String kind, String role) {
        final scroll = controller(kind, role);
        expect(scroll.position.maxScrollExtent, greaterThan(100));
        expect(scroll.offset, closeTo(scroll.position.maxScrollExtent, 1));
      }

      await tester.pumpWidget(screen());
      await follow();
      expect(find.byKey(const ValueKey('role-traces-a')), findsOneWidget);
      expect(find.byKey(const ValueKey('role-traces-b')), findsOneWidget);
      for (final role in ['a', 'b']) {
        atBottom('process', role);
        atBottom('answer', role);
        expect(
          tester.getSize(view('process', role)).height,
          lessThanOrEqualTo(120),
        );
        expect(
          tester.getSize(view('process', role)).height,
          lessThan(tester.getSize(view('answer', role)).height),
        );
      }
      final processHeight = tester.getSize(view('process', 'a')).height;
      // New output must reach both scroll areas without moving another role.
      agent.traces.add({
        'id': 'a-new-tool',
        'roleId': 'strategy',
        'messageId': 'a',
        'kind': 'tool',
        'name': 'calculator',
        'status': 'completed',
        'input': {'expression': '9+1'},
        'output': '{"result":10}',
      });
      agent.traces.firstWhere(
        (trace) => trace['id'] == 'a-model',
      )['answerPreview'] += '\n\n${'新增结论\n\n' * 12}';
      await tester.pumpWidget(screen());
      await follow();
      atBottom('process', 'a');
      atBottom('answer', 'a');
      expect(tester.getSize(view('process', 'a')).height, processHeight);

      await tester.drag(view('answer', 'a'), const Offset(0, 220));
      await tester.pump(const Duration(milliseconds: 300));
      final paused = controller('answer', 'a').offset;
      expect(controller('answer', 'a').position.extentAfter, greaterThan(100));
      for (final role in ['a', 'b']) {
        agent.traces.firstWhere(
          (trace) => trace['id'] == '$role-model',
        )['answerPreview'] += '\n\n${'继续生成\n\n' * 12}';
      }
      await tester.pumpWidget(screen());
      await follow();
      expect(controller('answer', 'a').offset, closeTo(paused, 1));
      atBottom('answer', 'b');
      await tester.drag(view('answer', 'a'), const Offset(0, -10000));
      await follow();
      atBottom('answer', 'a');

      // New steps update the same region and respect a manual collapse.
      final panel = find.byKey(const ValueKey('role-process-scroll-a'));
      await tester.tap(
        find.descendant(of: panel, matching: find.byType(ListTile)).first,
      );
      await follow();
      expect(find.byKey(const ValueKey('role-traces-a')), findsNothing);
      agent.traces.add({
        'id': 'a-next-tool',
        'roleId': 'strategy',
        'messageId': 'a',
        'kind': 'tool',
        'name': 'calculator',
        'status': 'completed',
        'input': {'expression': '10+1'},
        'output': '{"result":11}',
      });
      await tester.pumpWidget(screen());
      await follow();
      expect(find.byKey(const ValueKey('role-traces-a')), findsNothing);
      await tester.tap(
        find.descendant(of: panel, matching: find.byType(ListTile)).first,
      );
      await follow();
      expect(find.byKey(const ValueKey('role-traces-a')), findsOneWidget);
      atBottom('process', 'a');

      // The last submitted text is followed once; loading history starts at top.
      turn['status'] = 'completed';
      for (final message in turn['messages'] as List) {
        message['status'] = 'completed';
        message['content'] =
            '${agent.traces.firstWhere((trace) => trace['id'] == '${message['id']}-model')['answerPreview']}\n\n最终结论';
      }
      for (final trace in agent.traces) {
        trace['status'] = 'completed';
      }
      await tester.pumpWidget(screen());
      await follow();
      atBottom('answer', 'a');
      atBottom('answer', 'b');
      expect(find.byKey(const ValueKey('role-traces-a')), findsNothing);
      expect(find.byKey(const ValueKey('role-traces-b')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      turn['id'] = 'history';
      await tester.pumpWidget(screen());
      await tester.pump(const Duration(milliseconds: 300));
      expect(controller('answer', 'a').offset, 0);
      expect(find.byKey(const ValueKey('role-traces-a')), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
