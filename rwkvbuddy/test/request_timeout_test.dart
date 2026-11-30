import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/connection_settings.dart';

class _ConnectionRecorder extends AgentController {
  _ConnectionRecorder() : super(autoConnect: false);
  Json? saved;
  @override
  Future<void> saveConnection(Json profile, {bool activate = true}) async {
    saved = profile;
  }
}

void main() {
  testWidgets(
    'long request timeout and larger output allowance are saved together',
    (tester) async {
      final agent = _ConnectionRecorder();
      addTearDown(agent.dispose);
      tester.view.physicalSize = const Size(1200, 2000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(home: ConnectionSettings(agent: agent)),
      );
      await tester.tap(find.text('新建连接').last);
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, '服务地址'),
        'http://127.0.0.1:8000/v1',
      );
      final list = find.byType(ListView).last;
      await tester.scrollUntilVisible(
        find.text('生成与并发参数'),
        250,
        scrollable: find
            .descendant(of: list, matching: find.byType(Scrollable))
            .first,
      );
      await tester.ensureVisible(find.text('生成与并发参数'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('生成与并发参数'));
      await tester.pumpAndSettle();
      final timeout = find.byKey(const Key('model-request-timeout'));
      await tester.ensureVisible(timeout);
      await tester.tap(timeout);
      await tester.pumpAndSettle();
      await tester.tap(find.text('30 分钟').last);
      await tester.pumpAndSettle();
      final tokens = find.byWidgetPredicate(
        (widget) =>
            widget is DropdownButtonFormField<int> &&
            widget.decoration.labelText == '单次最大输出 Token',
      );
      await tester.ensureVisible(tokens);
      await tester.tap(tokens);
      await tester.pumpAndSettle();
      await tester.tap(find.text('16384').last);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('保存并使用'));
      await tester.tap(find.text('保存并使用'));
      await tester.pumpAndSettle();
      expect(agent.saved?['requestTimeoutSeconds'], 1800);
      expect(agent.saved?['maxTokens'], 16384);
      expect(tester.takeException(), isNull);
    },
  );
}
