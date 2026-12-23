import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/inference_routing.dart';
import 'package:rwkvbuddy/inference_routing_panel.dart';

class RoutingAgent extends AgentController {
  RoutingAgent() : super(autoConnect: false) {
    connected = true;
    mode = 'rwkv';
    config = {
      'id': 'edge',
      'name': '端侧视觉模型',
      'model': 'edge-vision',
      'baseUrl': 'http://127.0.0.1:8041/v1',
      'protocol': 'chat',
    };
    activeConnectionId = 'edge';
    connections = [
      {...config},
      {...cloudRoutingPreset, 'apiKey': 'private-test-cloud-key'},
    ];
  }
  final commands = <Json>[];
  @override
  void send(Json command) => commands.add(command);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test(
    'financial tasks bypass cloud setup without changing other conversations',
    () {
      for (final mode in ['hybrid', 'cloud']) {
        final agent = RoutingAgent()..inferenceRoute = mode;
        addTearDown(agent.dispose);
        agent.connections.last.remove('apiKey');
        agent.start('请做财务分析并生成网页');
        expect(agent.commands.single['privateData'], isTrue);
        expect(agent.commands.single['routing']['mode'], 'edge');
        expect(agent.commands.single['routing'].containsKey('cloud'), isFalse);
        expect(agent.commands.single['config']['model'], 'edge-vision');
        expect(agent.inferenceRoute, mode);
        agent.busy = false;
        agent.sourceMode = 'files';
        agent.selectedFiles = ['invoice_01.png'];
        agent.start('分析文件');
        expect(agent.commands.last['routing']['lockReason'], contains('财务'));
        expect(agent.commands.length, 2);
        agent.busy = false;
        agent.config['baseUrl'] = 'http://192.168.0.1:8041/v1';
        agent.start('读取发票');
        expect(agent.commands.length, 2);
        expect(agent.error, contains('仅限本机'));
      }
    },
  );

  test(
    'all-cloud uses cloud for analysis and HTML while keeping edge profile available',
    () {
      final agent = RoutingAgent();
      addTearDown(agent.dispose);
      agent.setInferenceRoute('cloud');
      agent.delegateToRwkv = true;
      agent.start('分析并生成网页');
      final request = agent.commands.last;
      expect(request['config']['model'], 'rwkv-ds41f-1017');
      expect(request['htmlConfig']['htmlTransport'], 'openai-chat');
      expect(request['routing']['mode'], 'cloud');
      expect(agent.config['model'], 'edge-vision');
      agent.busy = false;
      agent.setInferenceRoute('hybrid');
      agent.start('核对合同差异');
      expect(agent.commands.last['config']['model'], 'edge-vision');
      expect(
        agent.commands.last['routing']['cloud']['model'],
        'rwkv-ds41f-1017',
      );
      expect(agent.commands.last['routing']['mode'], 'hybrid');
      agent.busy = false;
      agent.setInferenceRoute('edge');
      agent.start('简单问题');
      expect(agent.commands.last['routing']['mode'], 'edge');
      expect(agent.commands.last['config']['model'], 'edge-vision');
    },
  );

  testWidgets(
    'settings switch routes and retain independent edge and cloud selections at narrow width',
    (tester) async {
      tester.view.physicalSize = const Size(400, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = RoutingAgent();
      addTearDown(agent.dispose);
      Json? edited;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              child: AnimatedBuilder(
                animation: agent,
                builder: (context, _) => InferenceRoutingPanel(
                  agent: agent,
                  onEditCloud: (p) => edited = p,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('端云路由'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('全云端'));
      await tester.pumpAndSettle();
      expect(agent.inferenceRoute, 'cloud');
      expect(agent.taskConfig['model'], 'rwkv-ds41f-1017');
      expect(agent.config['model'], 'edge-vision');
      await tester.tap(find.text('智能混合'));
      await tester.pumpAndSettle();
      expect(agent.inferenceRoute, 'hybrid');
      expect(find.textContaining('先由端侧模型理解'), findsOneWidget);
      await tester.tap(find.byKey(const Key('edit-cloud-routing')));
      await tester.pump();
      expect(edited?['id'], cloudRoutingPreset['id']);
      agent.busy = true;
      agent.update();
      await tester.pump();
      expect(
        tester
            .widget<SegmentedButton<String>>(
              find.byKey(const Key('inference-route-mode')),
            )
            .onSelectionChanged,
        isNull,
      );
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test(
    'one-time cloud setup uses credential storage and restores routing after restart without plaintext settings',
    () async {
      final root = await Directory.systemTemp.createTemp('buddy-cloud-import-');
      final runs = await Directory('${root.path}/runs').create();
      await File('${root.path}/cloud-connection.pending.json').writeAsString(
        jsonEncode({...cloudRoutingPreset, 'apiKey': 'private-test-cloud-key'}),
      );
      final ready = jsonEncode({
        'dataRoot': runs.path,
        'sampleWorkspace': root.path,
        'runs': [],
        'baseUrl': '',
        'model': '',
      });
      await File('${root.path}/service.mjs').writeAsString('''
import readline from 'node:readline';
import {existsSync,readFileSync,unlinkSync} from 'node:fs';
const payload=$ready;
if(existsSync('cloud-connection.pending.json'))payload.cloudBootstrap=JSON.parse(readFileSync('cloud-connection.pending.json','utf8'));
console.log(JSON.stringify({type:'service.ready',payload}));
readline.createInterface({input:process.stdin}).on('line',line=>{
 const c=JSON.parse(line);if(c.type==='cloud.bootstrap.complete')unlinkSync('cloud-connection.pending.json');
 if(c.type==='shutdown')process.exit(0);
});
''');
      final agent = AgentController(
        autoConnect: false,
        serviceEnvironment: {
          'RWKVBUDDY_SERVICE_DIR': root.path,
          'RWKVBUDDY_DATA_DIR': runs.path,
        },
      );
      addTearDown(() async {
        await agent.shutdown();
        agent.dispose();
        expect(root.parent.absolute.path, Directory.systemTemp.absolute.path);
        expect(
          root.path.split(Platform.pathSeparator).last,
          startsWith('buddy-cloud-import-'),
        );
        await root.delete(recursive: true);
      });
      Future<void> waitReady() async {
        for (var i = 0; i < 150 && !agent.connected; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
        expect(agent.connected, true);
      }

      await agent.connect();
      await waitReady();
      expect(agent.cloudConnection?['apiKey'], 'private-test-cloud-key');
      agent.setInferenceRoute('hybrid');
      await agent.savePreferences();
      final settings = File('${root.path}/settings.json');
      expect(
        await settings.readAsString(),
        isNot(contains('private-test-cloud-key')),
      );
      await agent.shutdown();
      expect(
        await File('${root.path}/cloud-connection.pending.json').exists(),
        false,
      );
      agent.inferenceRoute = 'edge';
      agent.connections = [];
      await agent.connect();
      await waitReady();
      expect(agent.inferenceRoute, 'hybrid');
      expect(agent.cloudConnection?['apiKey'], 'private-test-cloud-key');
    },
  );
}
