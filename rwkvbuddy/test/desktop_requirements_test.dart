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
    await tester.pumpWidget(MaterialApp(home: CostCenter(a)));
    await tester.pumpAndSettle();
    expect(find.text('Usage and costs'), findsOneWidget);
    await tester.tap(find.text('Last 7 days'));
    await tester.pumpAndSettle();
    expect(find.text('No records'), findsOneWidget);
    a.start('Good morning');
    expect(a.commands.last['responseLanguage'], 'en');
  });
}
