import 'dart:io';
import 'dart:convert';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/main.dart';
import 'package:rwkvbuddy/live_html_preview.dart';

class HtmlSavePicker extends FileSelectorPlatform {
  String? path;
  String? suggestedName;
  @override
  Future<FileSaveLocation?> getSaveLocation({
    List<XTypeGroup>? acceptedTypeGroups,
    SaveDialogOptions options = const SaveDialogOptions(),
  }) async {
    suggestedName = options.suggestedName;
    return path == null ? null : FileSaveLocation(path!);
  }
}

void main() {
  testWidgets('three variants show their own previews and downloads', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1500, 1200);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final agent = AgentController(autoConnect: false);
    addTearDown(agent.dispose);
    agent.run = {
      'id': 'three',
      'question': '网页',
      'status': 'completed',
      'answer': '分析',
      'htmlGeneration': {
        'status': 'completed',
        'completedCount': 3,
        'pages': [
          for (var i = 0; i < 3; i++)
            {
              'pageIndex': i,
              'status': 'completed',
              'fileId': 'file$i',
              'contentMode': 'free-html',
            },
        ],
      },
      'deliverables': [
        for (var i = 0; i < 3; i++)
          {
            'id': 'file$i',
            'format': 'html',
            'name': '网页${i + 1}.html',
            'bytes': 100,
          },
      ],
    };
    for (var i = 0; i < 3; i++)
      agent.htmlPagePreviews[i] = {
        'html': '<!DOCTYPE html><html><head></head><body>page$i</body></html>',
        'verified': true,
      };
    await tester.pumpWidget(MyApp(controller: agent));
    await tester.pump();
    expect(find.text('3 个网页并发生成 · 已完成 3/3'), findsOneWidget);
    final previews = tester
        .widgetList<LiveHtmlPreview>(find.byType(LiveHtmlPreview))
        .toList();
    expect(previews.length, 3);
    for (var i = 0; i < 3; i++) {
      expect(previews[i].html, contains('page$i'));
      expect(find.byKey(ValueKey('download-html-three-$i')), findsOneWidget);
    }
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
  testWidgets(
    'complete unverified HTML can be saved as a UTF-8 draft, but partial HTML cannot',
    (tester) async {
      tester.view.physicalSize = const Size(1000, 1000);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = AgentController(autoConnect: false);
      addTearDown(agent.dispose);
      final root = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('buddy-html-download-'),
      ))!;
      addTearDown(() => root.delete(recursive: true));
      final originalPicker = FileSelectorPlatform.instance;
      final picker = HtmlSavePicker();
      FileSelectorPlatform.instance = picker;
      addTearDown(() => FileSelectorPlatform.instance = originalPicker);
      agent.run = {
        'id': 'draft-page',
        'question': '制作网页',
        'answer': '正式分析',
        'status': 'completed',
        'htmlGeneration': {'status': 'running', 'documentComplete': false},
      };
      agent.htmlPreview = '<!DOCTYPE html><html><head></head><body>营收';
      await tester.pumpWidget(MyApp(controller: agent));
      await tester.pump();
      expect(find.text('下载草稿 HTML'), findsNothing);

      const html =
          '<!DOCTYPE html><html><head><meta charset="utf-8"></head><body><table><tr><td>华东营收 780,000</td></tr></table><script>const n=1;</script></body></html>';
      agent.htmlPreview = html;
      agent.run!['htmlGeneration'] = {
        'status': 'failed',
        'documentComplete': true,
        'error': '内容尚未通过核对',
      };
      agent.update();
      await tester.pump();
      final button = find.byKey(const ValueKey('download-html-draft-page'));
      await tester.ensureVisible(button);
      await tester.tap(button); // Cancelling the save dialog is harmless.
      await tester.pump();
      expect(picker.suggestedName, '分析网页-草稿-draft.html');
      expect(agent.error, isEmpty);

      // Older failed tasks need no live preview or additional model request.
      agent.htmlPreview = '';
      agent.run!['htmlGeneration'] = {'status': 'failed'};
      agent.traces = [
        {
          'kind': 'html',
          'status': 'completed',
          'output': jsonEncode({'html': html}),
        },
      ];
      agent.update();
      await tester.pump();
      expect(find.text('下载草稿 HTML'), findsOneWidget);

      picker.path = '${root.path}/网页副本';
      final saved = File('${picker.path}.html');
      await tester.runAsync(() async {
        await tester.tap(button);
        for (var i = 0; i < 100 && !agent.notice.contains('已保存到'); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 10));
        }
        expect(await saved.readAsString(), html);
      });
      await tester.pump();
      expect(agent.notice, contains('草稿（未作为正式成果）'));
      expect(agent.run!['deliverables'], isNull);
      expect(agent.run!['htmlGeneration']['status'], 'failed');
      agent.traces.add({'kind': 'html', 'status': 'failed'});
      agent.update();
      await tester.pump();
      expect(find.text('下载草稿 HTML'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
