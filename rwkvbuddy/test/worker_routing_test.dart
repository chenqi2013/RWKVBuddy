import 'package:flutter/material.dart';
import 'dart:io';
import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/connection_settings.dart';

class WorkerAgent extends AgentController {
  WorkerAgent() : super(autoConnect: false) {
    connected = true;
    mode = 'rwkv';
    config = {
      'id': 'main',
      'model': 'vision-main',
      'baseUrl': 'http://127.0.0.1:18083/v1',
      'protocol': 'chat',
    };
    connections = [
      {...config},
    ];
    activeConnectionId = 'main';
  }
  final commands = <Json>[];
  @override
  void send(Json command) => commands.add(command);
  @override
  Future<void> detectWorker() async {
    await saveConnection({
      'id': 'rwkv-subtasks',
      'model': 'rwkv-g1n-1b-6859',
      'baseUrl': 'http://192.168.0.47:7861/v1',
      'workerBatch': true,
    }, activate: false);
    configureWorker(true, 'rwkv-subtasks');
  }
}

void main() {
  test(
    'old single-worker settings migrate to concurrent chat while preserving the main model',
    () async {
      FlutterSecureStorage.setMockInitialValues({});
      final root = await Directory.systemTemp.createTemp(
        'buddy-worker-migration-',
      );
      final runs = await Directory('${root.path}/runs').create();
      final main = {
        'id': 'main',
        'model': 'vision-main',
        'baseUrl': 'http://127.0.0.1:18083/v1',
        'protocol': 'chat',
      };
      await File('${root.path}/settings.json').writeAsString(
        jsonEncode({
          'config': main,
          'mode': 'rwkv',
          'connections': [
            main,
            {
              'id': 'rwkv-subtasks',
              'model': 'rwkv-g1n-7b-4119',
              'baseUrl': 'http://127.0.0.1:7861/v1',
              'workerBatch': true,
              'concurrency': 1,
            },
          ],
          'activeConnectionId': 'main',
          'delegateToRwkv': true,
          'htmlMaxCharacters': 12000,
          'workerConnectionId': 'rwkv-subtasks',
        }),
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
import {writeFileSync} from 'node:fs';
console.log(JSON.stringify({type:'service.ready',payload:$ready}));
readline.createInterface({input:process.stdin}).on('line',line=>{const c=JSON.parse(line);
 if(c.type==='run')writeFileSync('received.json',line);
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
          startsWith('buddy-worker-migration-'),
        );
        await root.delete(recursive: true);
      });
      await agent.connect();
      for (var n = 0; n < 120 && !agent.connected; n++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(agent.connected, true);
      expect(agent.htmlPageCount, 1);
      expect(agent.htmlMaxCharacters, 8000);
      expect(agent.htmlBindData, true);
      agent.setHtmlPageCount(5);
      agent.setHtmlMaxCharacters(12000);
      agent.setHtmlBindData(false);
      await agent.savePreferences();
      final savedLengthSettings = jsonDecode(
        await File('${root.path}/settings.json').readAsString(),
      );
      expect(savedLengthSettings['htmlMaxCharacters'], 12000);
      expect(savedLengthSettings['htmlLengthPolicyVersion'], 2);
      expect(savedLengthSettings['htmlBindData'], false);
      expect(
        jsonDecode(
          await File('${root.path}/settings.json').readAsString(),
        )['htmlPageCount'],
        5,
      );
      await agent.shutdown();
      agent.htmlPageCount = 1;
      agent.htmlMaxCharacters = 8000;
      await agent.connect();
      for (var n = 0; n < 120 && !agent.connected; n++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      expect(agent.connected, true);
      expect(agent.htmlPageCount, 5);
      expect(agent.htmlMaxCharacters, 12000);
      expect(agent.htmlBindData, false);
      expect(agent.workerConnection!['workerConcurrency'], 6);
      expect(agent.workerConnection!['workerTransport'], 'chat');
      agent.start('分别整理资料');
      final received = File('${root.path}/received.json');
      for (var n = 0; n < 120 && !await received.exists(); n++) {
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
      final command = jsonDecode(await received.readAsString());
      expect(command['htmlConfig']['workerConcurrency'], 6);
      expect(command['htmlPageCount'], 5);
      expect(command['htmlMaxCharacters'], 12000);
      expect(command['htmlBindData'], false);
      expect(command['config']['model'], 'vision-main');
    },
  );
  testWidgets(
    'enables RWKV delegation without replacing the main vision connection and permits disabling',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({});
      tester.view.physicalSize = const Size(1000, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = WorkerAgent();
      addTearDown(agent.dispose);
      await tester.pumpWidget(
        MaterialApp(home: ConnectionSettings(agent: agent)),
      );
      await tester.tap(find.text('Inkling 分析与 RWKV 网页'));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.byKey(const Key('detect-rwkv-worker')));
      await tester.tap(find.byKey(const Key('detect-rwkv-worker')));
      await tester.pumpAndSettle();
      expect(agent.delegateToRwkv, true);
      expect(agent.workerConnection!['model'], 'rwkv-g1n-1b-6859');
      expect(agent.config['model'], 'vision-main');
      expect(agent.activeConnectionId, 'main');
      expect(find.text('根据问题按需生成网页'), findsOneWidget);
      expect(find.textContaining('本次上限 8000 字符'), findsOneWidget);
      expect(find.textContaining('Top K 500'), findsOneWidget);
      final bindingSwitch = find.byKey(const Key('html-bind-data'));
      await tester.ensureVisible(bindingSwitch);
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(bindingSwitch).value, true);
      await tester.tap(bindingSwitch);
      await tester.pumpAndSettle();
      expect(agent.htmlBindData, false);
      final countSelector = find.byKey(const Key('html-page-count'));
      await tester.ensureVisible(countSelector);
      await tester.pumpAndSettle();
      expect(tester.widget<DropdownButton<int>>(countSelector).value, 1);
      await tester.tap(countSelector);
      await tester.pumpAndSettle();
      await tester.tap(find.text('5 个网页').last);
      await tester.pumpAndSettle();
      expect(agent.htmlPageCount, 5);
      expect(find.textContaining('生成 5 个网页'), findsOneWidget);
      final limitSelector = find.byKey(const Key('html-max-characters'));
      await tester.ensureVisible(limitSelector);
      await tester.pumpAndSettle();
      expect(tester.widget<DropdownButton<int>>(limitSelector).value, 8000);
      await tester.tap(limitSelector);
      await tester.pumpAndSettle();
      await tester.tap(find.text('16000 字符').last);
      await tester.pumpAndSettle();
      expect(agent.htmlMaxCharacters, 16000);
      agent.busy = true;
      agent.update();
      await tester.pump();
      expect(
        tester.widget<DropdownButton<int>>(countSelector).onChanged,
        isNull,
      );
      expect(
        tester.widget<DropdownButton<int>>(limitSelector).onChanged,
        isNull,
      );
      expect(tester.widget<SwitchListTile>(bindingSwitch).onChanged, isNull);
      agent.busy = false;
      agent.update();
      await tester.pump();
      await tester.ensureVisible(
        find.byKey(const Key('rwkv-delegation-switch')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('rwkv-delegation-switch')));
      await tester.pumpAndSettle();
      expect(agent.delegateToRwkv, false);
      expect(agent.config['model'], 'vision-main');
      agent.configureWorker(true, 'missing');
      await tester.pump();
      await tester.ensureVisible(
        find.byKey(const Key('rwkv-delegation-switch')),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('rwkv-delegation-switch')));
      await tester.pumpAndSettle();
      expect(agent.delegateToRwkv, false);
    },
  );
  test(
    'new requests and retries use the selected page count without changing model connections',
    () {
      final agent = WorkerAgent();
      addTearDown(agent.dispose);
      agent.connections.add({
        'id': 'html',
        'model': 'rwkv',
        'baseUrl': 'http://localhost:7861/v1',
      });
      agent.configureWorker(true, 'html');
      agent.start('生成网页');
      expect(agent.commands.last['htmlPageCount'], 1);
      expect(agent.commands.last['htmlMaxCharacters'], 8000);
      expect(agent.commands.last['htmlBindData'], true);
      agent.busy = false;
      agent.setHtmlPageCount(4);
      agent.setHtmlMaxCharacters(24000);
      agent.setHtmlBindData(false);
      agent.start('再做一份');
      expect(agent.commands.last['htmlPageCount'], 4);
      expect(agent.commands.last['htmlMaxCharacters'], 24000);
      expect(agent.commands.last['htmlBindData'], false);
      agent.busy = false;
      agent.setHtmlPageCount(2);
      agent.setHtmlMaxCharacters(8000);
      agent.run = {'id': 'retry', 'answer': '已完成分析'};
      agent.retryHtml();
      expect(agent.commands.last['type'], 'html.retry');
      expect(agent.commands.last['htmlPageCount'], 2);
      expect(agent.commands.last['htmlMaxCharacters'], 8000);
      expect(agent.commands.last['htmlBindData'], false);
      expect(agent.config['model'], 'vision-main');
    },
  );
}
