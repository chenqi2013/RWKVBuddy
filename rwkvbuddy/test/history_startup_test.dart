import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/main.dart';

const oldId = '11111111-1111-4111-8111-111111111111';
const newId = '22222222-2222-4222-8222-222222222222';

class StartupController extends AgentController {
  StartupController() : super(autoConnect: false);
  final commands = <Json>[];
  @override
  void send(Json command) => commands.add(command);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});

  for (final cached in [true, false]) {
    test(
      'startup ${cached ? 'shows cached history before service ready' : 'recovers from corrupt cache'}',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'buddy-history-startup-',
        );
        final data = await Directory('${root.path}/runs').create();
        final old = {
          'id': oldId,
          'question': '缓存中的历史',
          'createdAt': '2026-12-01T00:00:00Z',
          'status': 'completed',
        };
        final fresh = {
          'id': newId,
          'question': '服务端最新历史',
          'createdAt': '2026-12-02T00:00:00Z',
          'status': 'completed',
        };
        await File('${data.path}/history-index.json').writeAsString(
          cached
              ? jsonEncode({
                  'version': 1,
                  'runs': [old],
                  'entries': [],
                })
              : '{damaged',
        );
        final payload = jsonEncode({
          'sampleWorkspace': root.path,
          'dataRoot': data.path,
          'baseUrl': '',
          'model': '',
          'runs': [fresh],
        });
        await File('${root.path}/service.mjs').writeAsString('''
import readline from 'node:readline';
const input = readline.createInterface({input: process.stdin});
input.on('line', line => { if (JSON.parse(line).type === 'shutdown') process.exit(0); });
setTimeout(() => process.stdout.write(JSON.stringify({type:'service.ready',payload:$payload})+'\\n'), 1000);
''');
        final agent = AgentController(
          autoConnect: false,
          serviceEnvironment: {
            'RWKVBUDDY_SERVICE_DIR': root.path,
            'RWKVBUDDY_DATA_DIR': data.path,
          },
        );
        addTearDown(() async {
          await agent.shutdown();
          agent.dispose();
          expect(root.parent.absolute.path, Directory.systemTemp.absolute.path);
          expect(
            root.path.split(Platform.pathSeparator).last,
            startsWith('buddy-history-startup-'),
          );
          await root.delete(recursive: true);
        });
        final cacheSeen = Completer<void>();
        final ready = Completer<void>();
        agent.addListener(() {
          if (agent.history.any((row) => row['id'] == oldId) &&
              !cacheSeen.isCompleted) {
            cacheSeen.complete();
          }
          if (agent.connected && !ready.isCompleted) ready.complete();
        });
        await agent.connect();
        if (cached) {
          await cacheSeen.future.timeout(const Duration(seconds: 5));
          expect(agent.connected, isFalse);
          expect(agent.historyLoading, isTrue);
          expect(agent.history.single['id'], oldId);
        }
        await ready.future.timeout(const Duration(seconds: 8));
        expect(agent.history.single['id'], newId);
        expect(agent.historyLoading, isFalse);
        expect(agent.error, isEmpty);
        if (!cached) expect(cacheSeen.isCompleted, isFalse);
      },
    );
  }

  testWidgets(
    'loading is explicit and cached items become usable when the service connects',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = StartupController()..historyLoading = true;
      addTearDown(agent.dispose);
      await tester.pumpWidget(MyApp(controller: agent));
      expect(find.text('正在加载历史记录…'), findsOneWidget);
      expect(find.text('从一个想法开始'), findsNothing);
      agent.history = [
        {
          'id': oldId,
          'question': '缓存历史条目',
          'createdAt': '2026-12-01T00:00:00Z',
        },
      ];
      agent.update();
      await tester.pump();
      await tester.tap(find.text('缓存历史条目'));
      expect(agent.commands, isEmpty);
      agent.connected = true;
      agent.historyLoading = false;
      agent.update();
      await tester.pump();
      await tester.tap(find.text('缓存历史条目'));
      expect(agent.commands.single, {'type': 'load', 'runId': oldId});
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
