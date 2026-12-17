import 'dart:io';
import 'dart:async';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/cost_center.dart';
import 'package:rwkvbuddy/live_html_preview.dart';
import 'package:rwkvbuddy/workspace_language.dart';
import 'package:rwkvbuddy/workspace_options.dart';

class CaptureController extends AgentController {
  CaptureController() : super(autoConnect: false);
  final commands = <Json>[];
  @override
  void send(Json command) {
    commands.add(command);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test('local HTML shell has no remote CSS or HTTPS permissions', () {
    expect(livePreviewShell(), isNot(contains('https:')));
    expect(livePreviewShell(), contains("connect-src 'none'"));
    expect(
      livePreviewShell(isolated: false),
      contains('https://cdn.tailwindcss.com'),
    );
  });
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));
  test(
    'mixed run uses actual locations and prices once, including retries',
    () {
      final ledger = Ledger();
      Json call(String id, String location) => {
        'id': id,
        'name': 'm',
        'kind': 'model',
        'roleId': 'a',
        'location': location,
        'generation': {
          'promptTokens': 10000,
          'completionTokens': 5000,
          'source': 'usage',
        },
      };
      final run = <String, dynamic>{
        'id': 'r',
        'team': {
          'members': [
            {'id': 'a', 'name': '甲'},
          ],
        },
        'routing': {
          'mode': 'hybrid',
          'price': {'inputPerMillion': 1, 'outputPerMillion': 2},
        },
        'traces': [call('1', 'edge'), call('2', 'cloud'), call('3', 'edge')],
      };
      ledger.add(run);
      ledger.add(bill(run));
      expect(ledger.mode, '端云协同');
      expect(ledger.saved, r'≈ $0.04 USD');
      expect(ledger.people['甲']!.total, 30000);
      expect(ledger.cloud.total, 15000);
      expect(ledger.calls, hasLength(3));
      ledger.add({
        'id': 'other',
        'traces': [call('1', 'edge')],
      });
      expect(ledger.saved, '不可计算');
      expect(ledger.local.tokens, '45000');
      final meter = Meter()
        ..add({'source': 'estimated', 'promptTokens': 12}, null);
      expect(meter.tokens, '未回传');
      expect(meter.amount, '不可计算');
    },
  );
  test('manual local takeover is immediate, recovery does not resend', () {
    final a = CaptureController()
      ..inferenceRoute = 'cloud'
      ..busy = true
      ..useMcp = true
      ..policies = {'banner': false};
    addTearDown(a.dispose);
    a.setInferenceRoute('hybrid');
    expect(a.commands, isEmpty);
    a.networkChange('offline');
    expect(a.showBanner, isFalse);
    expect(a.inferenceRoute, 'edge');
    expect(a.useMcp, isFalse);
    expect(a.commands.single['type'], 'takeover');
    a.setInferenceRoute('cloud');
    expect(a.inferenceRoute, 'edge');
    a.networkChange('local');
    expect(a.recovered, isTrue);
    expect(a.inferenceRoute, 'edge');
    expect(a.commands, hasLength(1));
  });
  test(
    'private paths override project consent. Unapproved projects default to local',
    () {
      final a = CaptureController()
        ..projectRoot = 'D:/projects/company'
        ..policies = {
          'folders': [r'd:\projects\Company'],
        };
      addTearDown(a.dispose);
      a.projects[a.projectRoot] = {'authorized': true};
      expect(a.routingCommand['lockReason'], contains('隐私'));
      a.projectRoot = 'D:/projects/company2';
      expect(a.protectedReason, contains('未授权'));
      a.projects[a.projectRoot] = {'authorized': true};
      expect(a.protectedReason, isEmpty);
    },
  );
  test(
    'attachment count and queued state are distinct from successful inspection',
    () {
      final a = CaptureController();
      addTearDown(a.dispose);
      a.addFiles(List.generate(10, (i) => '$i.md'));
      expect(a.inspections['0.md']['state'], '待解析');
      a.addFiles(['11.md']);
      expect(a.pendingFiles.length, 10);
      expect(a.error, contains('10'));
      a.removeFile('1.md');
      expect(a.pendingFiles.length, 9);
    },
  );
  test('ten attachments per turn and no second inspection of group files', () {
    final a = CaptureController()
      ..exhibition = true
      ..connected = true;
    addTearDown(a.dispose);
    final first = List.generate(10, (i) => 'first-$i.md');
    final second = List.generate(10, (i) => 'second-$i.md');
    a.addFiles(first);
    a.start('第一轮');
    expect(a.pendingFiles, isEmpty);
    a.busy = false;
    a.run = {'id': 'old', 'status': 'completed'};
    a.addFiles(
      second,
      inspected: {
        for (final p in second) p: {'state': '已就绪', 'size': 30},
      },
    );
    expect(a.pendingFiles, second);
    expect(a.inspections[second.first]['state'], '已就绪');
    a.start('第二轮');
    expect(a.commands.last['selectedFiles'], second);
    expect(a.commands.last['parentRunId'], 'old');
  });
  test(
    'missing rates preserve measured tokens, invalid rates never become savings',
    () {
      for (final price in [null, -1, double.nan, double.infinity]) {
        final m = Meter()
          ..add(
            {'promptTokens': 6, 'completionTokens': 2},
            {'inputPerMillion': price, 'outputPerMillion': 1},
          );
        expect(m.total, 8);
        expect(m.amount, '不可计算');
        expect(m.unknownTokens, 0);
      }
      expect(Ledger('en').label, contains('Estimated savings'));
    },
  );
  test(
    'cloud preference falls back before credentials for protected projects and roles',
    () {
      final a = CaptureController()
        ..exhibition = true
        ..mode = 'rwkv'
        ..connected = true
        ..inferenceRoute = 'cloud'
        ..config = {
          'model': 'local',
          'protocol': 'chat',
          'baseUrl': 'http://127.0.0.1:8041/v1',
        };
      addTearDown(a.dispose);
      a.projectRoot = 'C:/private';
      a.start('check project');
      expect(a.commands.single['config']['model'], 'local');
      expect(a.commands.single['routing']['mode'], 'edge');
      expect(a.commands.single['routing'].containsKey('cloud'), isFalse);
      expect(a.commands.single['routing']['lockReason'], contains('未授权'));
      a.busy = false;
      a.projectRoot = '';
      a.persona = {'route': 'edge'};
      a.start('private role');
      expect(a.commands.last['routing']['lockReason'], contains('角色'));
      expect(a.inferenceRoute, 'cloud');
      expect(a.commands.last['privateData'], true);
      a.config = {'model': 'x', 'localModelId': 'x'};
      a.localModelState = {'status': 'ready', 'modelId': 'x'};
      expect(a.localStandbyStatus, '就绪');
      a.localModelState['modelId'] = 'another';
      expect(a.localStandbyStatus, '未就绪');
    },
  );
  test(
    'automatic recovery checks TCP only and manual isolation suppresses probes',
    () async {
      final a = CaptureController()
        ..exhibition = true
        ..mode = 'rwkv'
        ..connected = true
        ..inferenceRoute = 'hybrid';
      addTearDown(a.dispose);
      final runtime = File('agent-service/runtime/node.exe');
      final server =
          await Process.start(await runtime.exists() ? runtime.path : 'node', [
            '-e',
            r'''
const server=require('node:net').createServer(socket=>{
  console.log('accepted');
  socket.on('data',buffer=>console.log(buffer.length));
  socket.on('error',()=>{});
});
server.listen(0,'127.0.0.1',()=>console.log(server.address().port));
process.stdin.resume();process.stdin.on('end',()=>server.close());
''',
          ]);
      addTearDown(() async {
        await server.stdin.close();
        await server.exitCode;
      });
      final port = Completer<String>();
      final accepted = Completer<void>();
      var accepts = 0;
      final counts = <String>[];
      server.stdout
          .transform(utf8.decoder)
          .transform(const LineSplitter())
          .listen((line) {
            if (!port.isCompleted) {
              port.complete(line);
            } else if (line == 'accepted') {
              accepts++;
              if (!accepted.isCompleted) accepted.complete();
            } else {
              counts.add(line);
            }
          });
      a.connections = [
        {
          'id': a.cloudConnectionId,
          'model': 'test',
          'baseUrl': 'http://127.0.0.1:${await port.future}/v1',
        },
      ];
      a.networkChange('offline');
      await a.probeNetwork();
      expect(a.recovered, true);
      await accepted.future.timeout(const Duration(seconds: 3));
      expect(a.inferenceRoute, 'edge');
      expect(accepts, 1);
      expect(counts, isEmpty);
      expect(a.commands, isEmpty);
      a.setInferenceRoute('hybrid');
      a.networkChange('offline');
      a.setInferenceRoute('edge');
      await a.probeNetwork();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(accepts, 1);
    },
  );
  test(
    'retry costs use each call snapshot even after reopening the cost center',
    () {
      final data = <String, dynamic>{
        'id': 'run',
        'routing': {
          'price': {'inputPerMillion': 1, 'outputPerMillion': 1},
        },
        'traces': [
          for (final i in [1, 2])
            {
              'id': 't$i',
              'location': 'edge',
              'kind': 'html',
              'name': 'page',
              if (i == 2)
                'price': {'inputPerMillion': 4, 'outputPerMillion': 4},
              'generation': {'promptTokens': 1000000, 'completionTokens': 0},
            },
        ],
      };
      final ledger = Ledger()
        ..add(bill(data))
        ..add(data);
      expect(ledger.local.usd, 5);
      expect(ledger.local.count, 2);
    },
  );
  testWidgets('English project and cost dialogs, preference follows language', (
    tester,
  ) async {
    final a = CaptureController()
      ..exhibition = true
      ..uiLanguage = 'en'
      ..responseLanguage = 'auto'
      ..mode = 'rwkv';
    addTearDown(a.dispose);
    expect(ui('en', '新建专家团'), 'New team');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => workspaceOptions(context, a, project: true),
              child: const Text('Projects'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Projects'));
    await tester.pumpAndSettle();
    expect(find.text('Select project folder'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(MaterialApp(home: Scaffold(body: CostCenter(a))));
    await tester.pumpAndSettle();
    expect(find.text('Usage and costs'), findsOneWidget);
    await tester.tap(find.text('Last 7 days'));
    await tester.pumpAndSettle();
    expect(find.text('No records'), findsOneWidget);
    expect(
      tester
          .widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Last 7 days'))
          .selected,
      isTrue,
    );
    a.start('Good morning');
    expect(a.commands.last['responseLanguage'], 'en');
  });
}
