import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/cloud_providers.dart';
import 'package:rwkvbuddy/connection_settings.dart';
import 'package:rwkvbuddy/inference_routing.dart';

class _TestAgent extends AgentController {
  _TestAgent() : super(autoConnect: false);
  final requests = <Json>[];

  @override
  Future<void> savePreferences() async {}

  @override
  Future<Json> testConnection(
    Json draft, {
    bool generate = false,
    bool healthOnly = false,
  }) async {
    requests.add({...draft, 'generate': generate});
    return generate
        ? {'ok': true, 'summary': '已验证生成'}
        : {
            'ok': true,
            'summary': '列表已返回',
            'models': ['account-model'],
          };
  }
}

void main() {
  test('unavailable model discovery does not imply failed inference', () {
    expect(
      AgentController.cloudHealth({
        'ok': false,
        'listUnavailable': true,
      }, 'demo'),
      'unlisted',
    );
    expect(AgentController.cloudHealth({'ok': false}, 'demo'), 'unavailable');
  });

  Future<_TestAgent> open(WidgetTester tester) async {
    final agent = _TestAgent();
    addTearDown(agent.dispose);
    tester.view.physicalSize = const Size(980, 1800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      MaterialApp(home: ConnectionSettings(agent: agent)),
    );
    await tester.tap(find.text('云端 API'));
    await tester.pumpAndSettle();
    return agent;
  }

  Finder field(String name) => find.widgetWithText(TextField, name);
  Future<void> tap(WidgetTester tester, String name) async {
    final target = find.text(name);
    await tester.ensureVisible(target);
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets(
    'cloud setup supports manual IDs and tests without copying credentials between vendors',
    (tester) async {
      final agent = await open(tester);
      for (final p in cloudProviders) {
        expect(find.byKey(ValueKey('cloud-preset-${p.id}')), findsOneWidget);
      }
      await tap(tester, 'Google Gemini');
      expect(tester.widget<TextField>(field('API Key')).obscureText, isTrue);
      expect(
        tester.widget<TextField>(field('服务地址')).controller!.text,
        endsWith('/v1beta/openai'),
      );
      await tester.enterText(field('API Key'), 'test-key');
      await tap(tester, '测试生成');
      expect(agent.requests, isEmpty);
      await tap(tester, '切换到智能混合');
      await tap(tester, '测试连接 / 获取模型');
      expect(agent.requests.single['generate'], isFalse);
      await tester.enterText(field('模型 ID'), 'my-model');
      await tap(tester, '测试生成');
      expect(agent.requests.last['generate'], isTrue);
      expect(agent.requests.last['model'], 'my-model');
      expect(find.text('已验证生成'), findsOneWidget);
      await tap(tester, '保存并切换到全云端');
      expect(agent.inferenceRoute, 'cloud');
      expect(agent.taskConfig['model'], 'my-model');
      expect(agent.taskConfig['cloudProvider'], 'gemini');
      expect(agent.taskConfig['apiKey'], 'test-key');
      expect(agent.htmlConnection!['htmlTransport'], 'openai-chat');
      expect(agent.routingCommand['cloud']['executionLocation'], 'cloud');
      await tap(tester, 'DeepSeek');
      expect(
        tester.widget<TextField>(field('API Key')).controller!.text,
        isEmpty,
      );
      await tap(tester, '保存配置');
      expect(find.textContaining('请填写 API Key'), findsOneWidget);
      await tester.enterText(field('API Key'), 'another-test-key');
      await tap(tester, '保存配置');
      expect(agent.taskConfig['cloudProvider'], 'gemini');
      expect(agent.connections.last['cloudProvider'], 'deepseek');
      await tap(tester, '本地 API');
      expect(find.text('DeepSeek'), findsNothing);
      expect(find.text('Google Gemini'), findsNothing);
    },
  );

  testWidgets(
    'private session permits saving credentials without activating or probing cloud',
    (tester) async {
      final agent = await open(tester);
      agent.privateData = true;
      await tap(tester, 'OpenAI');
      await tap(tester, 'gpt-5-mini');
      await tester.enterText(field('API Key'), 'test-key');
      expect(find.text('保存并切换到全云端'), findsNothing);
      expect(find.text('切换到智能混合'), findsNothing);
      await tap(tester, '保存配置');
      expect(agent.inferenceRoute, 'edge');
      expect(agent.requests, isEmpty);
      expect(agent.connections.last['model'], 'gpt-5-mini');
      expect(agent.connections.last['inferenceMode'], 'online');
      expect(agent.connections.last['protocol'], 'chat');
    },
  );

  test(
    'legacy cloud addresses and local API keep separate routing assignments',
    () async {
      final agent = _TestAgent();
      addTearDown(agent.dispose);
      expect(providerFor(cloudRoutingPreset).id, 'rwkv');
      await agent.saveConnection({
        'id': 'edge',
        'baseUrl': 'http://127.0.0.1:8041/v1',
        'model': 'local',
      });
      await agent.saveConnection({
        'id': 'legacy',
        'baseUrl': 'https://example.test/v1',
        'model': 'remote',
      }, activate: false);
      agent.activateConnection('legacy');
      expect(agent.taskConfig['model'], 'remote');
      expect(agent.activeConnectionId, 'edge');
      agent.activateConnection('edge');
      expect(agent.taskConfig['model'], 'local');
      expect(agent.cloudConnectionId, 'legacy');
    },
  );
}
