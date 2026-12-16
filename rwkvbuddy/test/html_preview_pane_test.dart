import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/html_preview_pane.dart';
import 'package:rwkvbuddy/live_html_preview.dart';
import 'package:rwkvbuddy/main.dart';

class PreviewAgent extends AgentController {
  PreviewAgent() : super(autoConnect: false);
  final reads = <String, Completer<Json>>{};
  @override
  Future<Json> readHtmlDocument(String id, String fileId) =>
      (reads[fileId] = Completer<Json>()).future;
}

const pageOne =
    '<!doctype html><html><head></head><body><h1>报告一</h1></body></html>';
const pageTwo =
    '<!doctype html><html><head></head><body><h1>报告二</h1></body></html>';

Json completedRun(String id) => {
  'id': id,
  'status': 'completed',
  'question': '生成分析网页',
  'answer': '保留的分析结论',
  'workspace': '',
  'deliverables': [
    {'id': 'one', 'name': '报告一.html', 'format': 'html', 'bytes': 100},
    {'id': 'two', 'name': '报告二.html', 'format': 'html', 'bytes': 100},
  ],
};

void main() {
  test(
    'late file reads cannot replace another selected page or reopen a closed pane',
    () async {
      final agent = PreviewAgent();
      addTearDown(agent.dispose);
      final first = agent.openHtml('history', 'one');
      expect(agent.webPreview?['loading'], true);
      final second = agent.openHtml('history', 'two');
      agent.reads['two']!.complete({
        'ok': true,
        'html': pageTwo,
        'file': {'id': 'two', 'name': '报告二.html'},
      });
      await second;
      agent.reads['one']!.complete({
        'ok': true,
        'html': pageOne,
        'file': {'id': 'one', 'name': '报告一.html'},
      });
      await first;
      expect(agent.webPreview?['html'], pageTwo);
      final pending = agent.openHtml('history', 'one');
      agent.closeWebPreview();
      agent.reads['one']!.complete({'ok': false, 'summary': '未找到'});
      await pending;
      expect(agent.webPreview, isNull);
    },
  );

  testWidgets(
    'open webpage shows a resizable right pane, switches files, expands and closes',
    (tester) async {
      tester.view.physicalSize = const Size(1500, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = PreviewAgent()..run = completedRun('saved');
      addTearDown(agent.dispose);
      await tester.pumpWidget(MyApp(controller: agent));
      await tester.pump();
      await tester.tap(find.text('打开网页').first);
      await tester.pump();
      expect(find.text('正在读取网页…'), findsOneWidget);
      final pane = find.byType(HtmlPreviewPane);
      expect(tester.getTopLeft(pane).dx, greaterThan(700));
      expect(find.text('保留的分析结论'), findsOneWidget);
      agent.reads['one']!.complete({
        'ok': true,
        'html': pageOne,
        'file': {'id': 'one', 'name': '报告一.html'},
      });
      await tester.pump();
      final preview = find.descendant(
        of: pane,
        matching: find.byType(LiveHtmlPreview),
      );
      expect(tester.widget<LiveHtmlPreview>(preview).html, pageOne);
      expect(tester.widget<LiveHtmlPreview>(preview).fillAvailableSpace, true);
      await tester.tap(
        find.descendant(of: pane, matching: find.text('报告二.html')).first,
      );
      await tester.pump();
      agent.reads['two']!.complete({
        'ok': true,
        'html': pageTwo,
        'file': {'id': 'two', 'name': '报告二.html'},
      });
      await tester.pump();
      expect(tester.widget<LiveHtmlPreview>(preview).html, pageTwo);
      final resize = find.byWidgetPredicate(
        (w) => w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn,
      );
      final previousWidth = tester.getSize(pane).width;
      await tester.drag(resize, const Offset(-80, 0));
      await tester.pump();
      expect(tester.getSize(pane).width, greaterThan(previousWidth));
      await tester.tap(find.byTooltip('展开预览'));
      await tester.pump();
      expect(tester.getSize(pane).width, 1500);
      await tester.tap(find.byTooltip('恢复分栏'));
      await tester.pump();
      expect(find.text('保留的分析结论'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭网页预览'));
      await tester.pump();
      expect(pane, findsNothing);
      expect(agent.run?['answer'], '保留的分析结论');
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'offline read displays an error and retry, narrow pane closes back to chat',
    (tester) async {
      tester.view.physicalSize = const Size(600, 900);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = AgentController(autoConnect: false)
        ..run = completedRun('saved');
      addTearDown(agent.dispose);
      await tester.pumpWidget(MyApp(controller: agent));
      await tester.pump();
      await tester.tap(find.text('打开网页').first);
      await tester.pump();
      expect(find.text('本地执行服务尚未连接，请连接后重试'), findsOneWidget);
      expect(find.text('重试读取网页'), findsOneWidget);
      expect(find.text('正在读取网页…'), findsNothing);
      expect(tester.getSize(find.byType(HtmlPreviewPane)).width, 600);
      await tester.tap(find.text('重试读取网页'));
      await tester.pump();
      expect(find.text('本地执行服务尚未连接，请连接后重试'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭网页预览'));
      await tester.pump();
      expect(find.text('保留的分析结论'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'selected generating page follows live content and page switches independently',
    (tester) async {
      tester.view.physicalSize = const Size(1500, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = AgentController(autoConnect: false);
      addTearDown(agent.dispose);
      agent.run = {
        'id': 'live',
        'status': 'running',
        'question': '网页',
        'answer': '结论',
        'htmlGeneration': {
          'status': 'running',
          'pages': [
            for (var i = 0; i < 3; i++)
              {'pageIndex': i, 'status': 'running', 'contentMode': 'free-html'},
          ],
        },
      };
      await tester.pumpWidget(MyApp(controller: agent));
      await tester.pump();
      await tester.ensureVisible(
        find.byKey(const ValueKey('open-html-live-1')),
      );
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('open-html-live-1')));
      await tester.pump();
      final pane = find.byType(HtmlPreviewPane);
      final preview = find.descendant(
        of: pane,
        matching: find.byType(LiveHtmlPreview),
      );
      expect(tester.widget<LiveHtmlPreview>(preview).html, '');
      agent.htmlPagePreviews[1] = {'html': pageTwo, 'verified': false};
      agent.update();
      await tester.pump();
      expect(tester.widget<LiveHtmlPreview>(preview).html, pageTwo);
      agent.htmlPagePreviews[0] = {'html': pageOne, 'verified': true};
      await tester.tap(find.descendant(of: pane, matching: find.text('网页 1')));
      await tester.pump();
      expect(tester.widget<LiveHtmlPreview>(preview).html, pageOne);
      expect(tester.widget<LiveHtmlPreview>(preview).verified, true);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
