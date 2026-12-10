import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/main.dart';

class KeyboardController extends AgentController {
  KeyboardController() : super(autoConnect: false);
  final questions = <String>[];
  @override
  void start(String question) => questions.add(question);
}

void main() {
  for (final mode in ['home', 'follow-up', 'group']) {
    testWidgets('Enter sends once in $mode and preserves existing shortcuts', (
      tester,
    ) async {
      final agent = KeyboardController()..connected = true;
      addTearDown(agent.dispose);
      if (mode == 'group') agent.groupChat = true;
      if (mode == 'follow-up') {
        agent.run = {
          'id': 'previous',
          'question': '上一轮',
          'answer': '结论',
          'status': 'completed',
        };
      }
      await tester.pumpWidget(MyApp(controller: agent));
      final field = find.byKey(const Key('message-input'));
      final input = tester.widget<TextField>(field).controller!;
      await tester.enterText(field, '本轮问题');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyRepeatEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(agent.questions, ['本轮问题']);
      expect(input.text, isEmpty);
      await tester.enterText(field, '数字键盘发送');
      await tester.sendKeyEvent(LogicalKeyboardKey.numpadEnter);
      expect(agent.questions.last, '数字键盘发送');
      for (final modifier in [
        LogicalKeyboardKey.controlLeft,
        LogicalKeyboardKey.metaLeft,
      ]) {
        await tester.enterText(field, '兼容快捷键');
        await tester.sendKeyDownEvent(modifier);
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.sendKeyUpEvent(modifier);
      }
      expect(agent.questions, ['本轮问题', '数字键盘发送', '兼容快捷键', '兼容快捷键']);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets(
    'Shift+Enter inserts a newline and Enter sends the complete multiline prompt',
    (tester) async {
      final agent = KeyboardController()..connected = true;
      addTearDown(agent.dispose);
      await tester.pumpWidget(MyApp(controller: agent));
      final field = find.byKey(const Key('message-input'));
      final input = tester.widget<TextField>(field).controller!;
      await tester.enterText(field, '第一行');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      expect(agent.questions, isEmpty);
      expect(input.text, '第一行\n');
      await tester.enterText(field, '${input.text}第二行');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(agent.questions, ['第一行\n第二行']);
      expect(input.text, isEmpty);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('Enter during IME composition confirms text without sending', (
    tester,
  ) async {
    final agent = KeyboardController()..connected = true;
    addTearDown(agent.dispose);
    await tester.pumpWidget(MyApp(controller: agent));
    final field = find.byKey(const Key('message-input'));
    await tester.enterText(field, '中文');
    final input = tester.widget<TextField>(field).controller!;
    input.value = const TextEditingValue(
      text: '中文',
      selection: TextSelection.collapsed(offset: 2),
      composing: TextRange(start: 0, end: 2),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(agent.questions, isEmpty);
    expect(input.text, '中文');
    input.value = input.value.copyWith(composing: TextRange.empty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(agent.questions, ['中文']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Enter does not send empty, disconnected or busy prompts', (
    tester,
  ) async {
    final agent = KeyboardController()..connected = true;
    addTearDown(agent.dispose);
    await tester.pumpWidget(MyApp(controller: agent));
    final field = find.byKey(const Key('message-input'));
    final input = tester.widget<TextField>(field).controller!;
    await tester.enterText(field, '   ');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    agent.connected = false;
    await tester.enterText(field, '暂未连接');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(input.text, '暂未连接');
    agent.connected = true;
    agent.busy = true;
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    expect(input.text, '暂未连接');
    expect(agent.questions, isEmpty);
    expect(tester.takeException(), isNull);
  });
}
