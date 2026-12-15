import 'dart:io';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/main.dart';
import 'package:rwkvbuddy/workspace_controls.dart';
import 'package:rwkvbuddy/workspace_language.dart';

class Harness extends AgentController {
  Harness() : super(autoConnect: false) {
    connected = true;
    mode = 'rwkv';
    config = {'model': 'test', 'baseUrl': 'http://127.0.0.1:8041/v1'};
  }
  Json? command;
  @override
  void send(Json value) {
    command = value;
  }
}

void main() {
  test(
    'real service keeps exhibition state separate and restores saved language and session preferences',
    () async {
      final folder = await Directory.systemTemp.createTemp(
        'buddy-session-check-',
      );
      final prefs = File('${folder.path}/settings.json');
      await prefs.writeAsString(
        jsonEncode({
          'uiLanguage': 'fr',
          'responseLanguage': 'ru',
          'mode': 'local',
          'toolFolder': 'personal',
          'autoLoadLocal': false,
        }),
      );
      final a = AgentController(
        autoConnect: false,
        serviceEnvironment: {'RWKVBUDDY_DATA_DIR': '${folder.path}/runs'},
      );
      addTearDown(() async {
        await a.shutdown();
        a.dispose();
        expect(folder.parent.absolute.path, Directory.systemTemp.absolute.path);
        await folder.delete(recursive: true);
      });
      await a.connect();
      for (int n = 0; n < 150 && !a.connected; n++) {
        await Future<void>.delayed(const Duration(milliseconds: 60));
      }
      expect(a.connected, true, reason: a.error);
      expect(a.uiLanguage, 'fr');
      expect(a.responseLanguage, 'ru');
      expect(a.autoLoadLocal, false);
      a.toolFolder = 'personal';
      expect(await a.exhibitionSession('enter'), true, reason: a.error);
      expect(a.toolFolder, isEmpty);
      a.setLanguage('es');
      a.toolFolder = 'visitor';
      a.setWorkspace(folder.path);
      expect(await a.exhibitionSession('reset'), true, reason: a.error);
      expect(a.workspace, isEmpty);
      expect(a.uiLanguage, 'fr');
      expect(a.toolFolder, isEmpty);
      expect(await a.exhibitionSession('exit'), true, reason: a.error);
      expect(a.toolFolder, 'personal');
      expect(a.exhibition, false);
      expect(await prefs.readAsString(), isNot(contains('visitor')));
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
  test(
    'file drop selects inputs without sending and preserves the normal attachment limit',
    () async {
      final a = Harness();
      addTearDown(a.dispose);
      final dir = await Directory.systemTemp.createTemp('buddy-drops-');
      addTearDown(() => dir.delete(recursive: true));
      final f = await File('${dir.path}/材料.txt').writeAsString('文档');
      await acceptDrop(a, [f.path, f.path]);
      expect(a.pendingFiles, [f.path]);
      expect(a.command, isNull);
      await acceptDrop(a, [dir.path]);
      expect(a.workspace, dir.path);
      expect(a.sourceMode, 'directory');
      await acceptDrop(a, [dir.path, f.path]);
      expect(a.error, isNotEmpty);
    },
  );
  test(
    'concierge selects collaboration for complex work and respects forced modes',
    () {
      expect(delegationPlan('auto', '你好', 0), isNull);
      expect(delegationPlan('solo', '综合分析多份合同', 3), isNull);
      expect(delegationPlan('auto', '分析并复核合同', 2)?['name'], '合同审阅团队');
      expect(delegationPlan('team', '设计一个页面', 0)?['speakingMode'], 'parallel');
      final a = Harness();
      addTearDown(a.dispose);
      a.setLanguage('fr', response: true);
      a.privateData = true;
      a.startManaged('分析销售数据', delegationPlan('team', '分析销售数据', 2));
      expect(a.command?['team']['name'], '财务分析团队');
      expect(a.command?['responseLanguage'], 'fr');
      expect(a.command?['privateData'], true);
      expect(a.groupChat, false);
    },
  );
  test('all localized labels have all translations', () {
    for (final list in labels.values) {
      expect(list.length, 4);
      expect(list.every((s) => s.isNotEmpty), true);
    }
  });
  for (final lang in languages.keys) {
    testWidgets('workbench controls and demo layout $lang', (tester) async {
      final a = Harness()..uiLanguage = lang;
      addTearDown(a.dispose);
      for (final size in [
        const Size(1366, 850),
        const Size(720, 720),
        const Size(390, 640),
      ]) {
        await tester.binding.setSurfaceSize(size);
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await tester.pumpWidget(
          MaterialApp(home: WorkspacePage(controller: a)),
        );
        a.exhibition = size.width < 1000;
        a.concierge = 'team';
        a.inferenceRoute = 'hybrid';
        a.update();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('quick-route')), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
    });
  }
  testWidgets('confirmation can cancel or run solo before dispatch', (
    tester,
  ) async {
    final a = Harness()..concierge = 'team';
    addTearDown(a.dispose);
    await tester.pumpWidget(MaterialApp(home: WorkspacePage(controller: a)));
    final field = find.byType(EditableText).first;
    await tester.enterText(field, '分析合同');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(a.command, isNull);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(a.command, isNull);
    await tester.tap(field);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    await tester.tap(find.text('单兵处理'));
    await tester.pumpAndSettle();
    expect(a.command?['question'], '分析合同');
    expect(a.command?['team'], isNull);
  });
}
