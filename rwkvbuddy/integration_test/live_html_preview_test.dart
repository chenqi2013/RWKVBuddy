import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rwkvbuddy/live_html_preview.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'WebView renders an incomplete document, updates it, then displays verified HTML',
    (tester) async {
      var renders = 0;
      var html =
          '<!DOCTYPE html><html><head><title>预览测试</title></head><body><h1>第一段已生成</h1>';
      var verified = false;
      late StateSetter update;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                update = setState;
                return LiveHtmlPreview(
                  html: html,
                  verified: verified,
                  status: verified ? 'completed' : 'running',
                  onRendered: () => renders++,
                );
              },
            ),
          ),
        ),
      );
      Future<void> waitFor(bool Function() condition) async {
        final deadline = DateTime.now().add(const Duration(seconds: 45));
        while (!condition() && DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(milliseconds: 100));
          await Future<void>.delayed(const Duration(milliseconds: 30));
        }
        expect(
          condition(),
          isTrue,
          reason: 'Native WebView did not acknowledge rendering',
        );
      }

      await waitFor(() => renders > 0);
      expect(find.text('实时预览 · 生成中，内容尚未核对'), findsOneWidget);
      final first = renders;
      update(
        () => html += '<table><tr><td>销售额</td><td>100000</td></tr></table>',
      );
      await waitFor(() => renders > first);
      final second = renders;
      await tester.tap(find.text('暂停预览'));
      await tester.pump();
      update(() {
        html += '</body></html>';
        verified = true;
      });
      await waitFor(() => renders > second);
      expect(find.text('网页预览 · 内容核对已通过'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
