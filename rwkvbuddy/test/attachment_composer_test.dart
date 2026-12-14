import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/main.dart';

class AttachmentController extends AgentController {
  AttachmentController() : super(autoConnect: false);
  final commands = <Json>[];
  bool failSend = false;
  @override
  void send(Json command) {
    if (failSend) {
      error = '本地服务尚未连接';
      busy = false;
    } else {
      commands.add(command);
    }
  }

  void finish(String id) {
    run = {
      'id': id,
      'question': '已发送问题',
      'status': 'completed',
      'answer': '已分析完成',
    };
    busy = false;
    update();
  }
}

void main() {
  testWidgets(
    'sent attachment chips disappear, follow-ups reuse inputs and only new files are shown',
    (tester) async {
      final agent = AttachmentController()..connected = true;
      addTearDown(agent.dispose);
      const first = 'C:/资料/原始销售.xlsx';
      const added = 'C:/资料/补充合同.docx';
      agent.addFiles([first]);
      await tester.pumpWidget(MyApp(controller: agent));
      final field = find.byKey(const Key('message-input'));
      expect(find.text('原始销售.xlsx'), findsOneWidget);
      expect(find.text('1 个附件'), findsOneWidget);
      await tester.enterText(field, '分析这份资料');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.byType(InputChip), findsNothing);
      expect(find.text('1 个附件'), findsNothing);
      expect(agent.selectedFiles, [first]);
      expect(agent.commands.last['selectedFiles'], [first]);
      expect(agent.commands.last['reuseInputs'], false);

      agent.finish('first');
      await tester.pump();
      expect(find.byType(InputChip), findsNothing);
      await tester.enterText(field, '进一步解释上面的结论');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(agent.commands.last['parentRunId'], 'first');
      expect(agent.commands.last['reuseInputs'], true);
      expect(agent.commands.last['selectedFiles'], [first]);
      expect(find.byType(InputChip), findsNothing);

      agent.finish('second');
      agent.addFiles([added, added]);
      await tester.pump();
      expect(find.byType(InputChip), findsOneWidget);
      expect(find.text('补充合同.docx'), findsOneWidget);
      expect(find.text('原始销售.xlsx'), findsNothing);
      expect(find.text('1 个附件'), findsOneWidget);
      expect(agent.selectedFiles, [first, added]);
      await tester.enterText(field, '结合补充资料分析');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(agent.commands.last['reuseInputs'], false);
      expect(agent.commands.last['selectedFiles'], [first, added]);
      expect(find.byType(InputChip), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  test('rejected or failed submissions keep pending attachments available', () {
    final agent = AttachmentController()..connected = true;
    addTearDown(agent.dispose);
    const path = 'C:/资料/合同.docx';
    agent.addFiles([path]);
    agent.groupChat = true; // Local demo cannot run a group chat.
    agent.start('请分析');
    expect(agent.pendingFiles, [path]);
    expect(agent.commands, isEmpty);
    agent.groupChat = false;
    agent.failSend = true;
    agent.start('请分析');
    expect(agent.pendingFiles, [path]);
    expect(agent.inputsChanged, true);
    agent.newTask();
    expect(agent.pendingFiles, isEmpty);
  });

  test('a rejected follow-up keeps the same conversation for retry', () {
    final agent = AttachmentController()..connected = true;
    addTearDown(agent.dispose);
    agent.finish('original');
    agent.failSend = true;
    agent.start('详细解释第二点');
    expect(agent.runId, 'original');
    expect(agent.turns, isEmpty);
    agent.failSend = false;
    agent.start('详细解释第二点');
    expect(agent.commands.single['parentRunId'], 'original');
    expect(agent.commands.single['reuseInputs'], true);
  });
}
