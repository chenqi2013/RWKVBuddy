import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/agent_templates.dart';
import 'package:rwkvbuddy/main.dart';

class TestAgent extends AgentController {
  TestAgent() : super(autoConnect: false);
  Json? command;
  @override
  void send(Json command) {
    this.command = command;
  }
}

void main() {
  test(
    'decode and install data-only templates, share experts and scope the active role',
    () async {
      final agent = TestAgent()..mode = 'rwkv';
      addTearDown(agent.dispose);
      final dir = await Directory.systemTemp.createTemp('buddy-templates-');
      addTearDown(() => dir.delete(recursive: true));
      agent.dataRoot = '${dir.path}/runs';
      final raw = {
        ...agentTemplates.first,
        'id': 'demo',
        'extensions': {'folder': 'anything'},
        'command': 'no',
      };
      final template = decodeAgentTemplate(utf8.encode(jsonEncode(raw)));
      await expectLater(
        downloadAgentTemplate('file:///invalid.json'),
        throwsFormatException,
      );
      expect(template.containsKey('extensions'), isFalse);
      expect(template.containsKey('command'), isFalse);
      agent.toolToken = 'not-in-settings';
      await agent.installTemplate(template);
      final prefs = await File('${dir.path}/settings.json').readAsString();
      expect(prefs, isNot(contains(agent.toolToken)));
      expect(jsonDecode(prefs)['installedTemplates'].length, 1);
      expect(agent.availableExperts.single['name'], '门店经营顾问');
      await expectLater(agent.installTemplate(template), throwsStateError);
      agent.useTemplate(template);
      agent.start('你好');
      expect(agent.command?['persona']['name'], '门店经营顾问');
      expect(agent.command?.containsKey('extensions'), false);
      agent.busy = false;
      agent.useFolder = agent.useMcp = true;
      agent.useTemplate(agentTemplates.firstWhere((t) => t['id'] == 'finance'));
      agent.config['baseUrl'] = 'http://127.0.0.1:8041/v1';
      agent.config['model'] = 'local';
      agent.start('复盘');
      expect(agent.command?['privateData'], isTrue);
      expect(agent.command?['routing']['mode'], 'edge');
      expect(agent.command?.containsKey('extensions'), false);
      expect(agent.command?.containsKey('persona'), false);
      expect(agent.command?['team']['speakingMode'], 'sequential');
      expect(agent.command?['team']['members'].length, 3);
      agent.busy = false;
      agent.newTask();
      expect(agent.persona, isNull);
      expect(agent.groupChat, isFalse);
      await agent.removeTemplate('demo');
      expect(agent.availableExperts, isEmpty);
    },
  );

  test(
    'invalid templates cannot enable tools or register reserved identities',
    () {
      for (final item in [
        {...agentTemplates.first, 'mode': 'execute'},
        {...agentTemplates.first, 'id': '../../a'},
        {
          ...agentTemplates.first,
          'members': [
            {'name': '主持人', 'prompt': 'a'},
          ],
        },
        {...agentTemplates.first, 'members': []},
      ]) {
        expect(() => parseAgentTemplate(item), throwsFormatException);
      }
      expect(
        () => decodeAgentTemplate(List.filled(maxTemplateBytes + 1, 0)),
        throwsFormatException,
      );
    },
  );

  testWidgets(
    'center installs roles and workflows and opens current-chat settings',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final agent = TestAgent()..mode = 'rwkv';
      addTearDown(agent.dispose);
      await tester.pumpWidget(
        MaterialApp(home: WorkspacePage(controller: agent)),
      );
      await tester.tap(find.text('智能体中心'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('use-retail')));
      await tester.pumpAndSettle();
      expect(agent.persona?['name'], '门店经营顾问');
      expect(agent.installedTemplates.length, 1);
      expect(find.text(agentTemplates.first['starter']), findsOneWidget);
      await tester.tap(find.text('智能体中心'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('行业工作流'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('use-finance')));
      await tester.pumpAndSettle();
      expect(agent.groupChat, isTrue);
      expect(agent.team['name'], '月度经营复盘');
      expect(agent.availableExperts.length, 4);
      await tester.tap(find.text('外部工具'));
      await tester.pumpAndSettle();
      expect(find.text('外部 MCP 服务（仅本地模式已禁用）'), findsOneWidget);
      final mcp = tester.widget<SwitchListTile>(
        find.widgetWithText(SwitchListTile, '外部 MCP 服务（仅本地模式已禁用）'),
      );
      expect(mcp.onChanged, isNull);
      expect(find.text('本机数据统计'), findsOneWidget);
      expect(
        tester
            .widget<ButtonStyleButton>(
              find.byKey(const Key('statistics-install')),
            )
            .onPressed,
        isNotNull,
      );
      expect(find.text('选择授权文件夹'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'approval cannot be replayed and tool access resets on new task',
    (tester) async {
      final agent = TestAgent()
        ..mode = 'rwkv'
        ..useMcp = true
        ..toolUrl = 'https://example.org/mcp';
      addTearDown(agent.dispose);
      agent.start('提交');
      expect(agent.command, isNull);
      expect(agent.error, contains('仅本地'));
      agent.inferenceRoute = 'hybrid';
      agent.connections = [
        {'id': agent.cloudConnectionId, 'apiKey': 'test'},
      ];
      agent.start('提交');
      expect(agent.command?['extensions']['url'], agent.toolUrl);
      final request = {
        'runId': '',
        'requestId': 'once',
        'name': 'mcp.add',
        'target': agent.toolUrl,
        'args': {'code': 'TEST'},
        'action': '写入',
      };
      agent.pendingApproval = request;
      await tester.pumpWidget(
        MaterialApp(home: WorkspacePage(controller: agent)),
      );
      await tester.pump();
      expect(find.text('安全确认 · 写入'), findsOneWidget);
      await tester.tap(find.text('拒绝'));
      await tester.pump();
      expect(agent.command, {
        'type': 'tool.decision',
        'runId': '',
        'requestId': 'once',
        'approved': false,
      });
      agent.decideTool(request, true);
      expect(agent.command?['approved'], false);
      agent.busy = false;
      agent.newTask();
      expect(agent.useMcp, false);
      await tester.pump();
    },
  );
}
