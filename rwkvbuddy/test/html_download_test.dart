import 'dart:io';
import 'dart:convert';

import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/main.dart';
import 'package:rwkvbuddy/live_html_preview.dart';
import 'package:rwkvbuddy/team_chat.dart';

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
  testWidgets(
    'three previews initialize before body output and retain their state when HTML arrives',
    (tester) async {
      tester.view.physicalSize = const Size(1500, 1200);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = AgentController(autoConnect: false);
      addTearDown(agent.dispose);
      agent.run = {
        'id': 'prepare',
        'question': '生成网页',
        'answer': '已完成的分析',
        'status': 'running',
        'htmlGeneration': {
          'status': 'running',
          'pages': [
            for (var i = 0; i < 3; i++)
              {
                'pageIndex': i,
                'status': 'running',
                'startedAt': 'same-attempt',
                'contentMode': 'free-html',
              },
          ],
        },
      };
      await tester.pumpWidget(MyApp(controller: agent));
      await tester.pump();
      final previews = find.byType(LiveHtmlPreview);
      expect(previews, findsNWidgets(3));
      expect(
        tester
            .widgetList<LiveHtmlPreview>(previews)
            .every((p) => p.html.isEmpty),
        true,
      );
      expect(find.text('网页预览准备中'), findsNWidgets(3));
      final prepared = tester.state(previews.first);
      const partial =
          '<!DOCTYPE html><html><head><style>h1{color:navy}</style></head><body><h1>报告';
      agent.htmlPagePreviews[0] = {'html': partial, 'verified': false};
      agent.update();
      await tester.pump();
      expect(identical(tester.state(previews.first), prepared), true);
      expect(tester.widget<LiveHtmlPreview>(previews.first).html, partial);
      expect(find.text('网页预览准备中'), findsNWidgets(2));
      expect(find.text('实时预览 · 正在生成网页'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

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
    final grid = find.byKey(const ValueKey('html-grid-three'));
    Finder card(int i) => find.byKey(ValueKey('html-card-three-$i'));
    final bounds = tester.getRect(grid);
    expect(bounds.width, greaterThan(920));
    for (var i = 0; i < 3; i++) {
      final rect = tester.getRect(card(i));
      expect(rect.top, tester.getRect(card(0)).top);
      expect(rect.width, closeTo((bounds.width - 24) / 3, .1));
      final badge = tester.getRect(
        find.byKey(ValueKey('html-status-three-$i')),
      );
      expect(badge.right, closeTo(rect.right - 12, .1));
    }
    expect(tester.getRect(card(0)).left, bounds.left);
    expect(tester.getRect(card(2)).right, closeTo(bounds.right, .1));

    // Each card updates independently, using the same status colors as roles.
    final pages = agent.run!['htmlGeneration']['pages'] as List;
    pages[0]['status'] = 'running';
    pages[0]['characters'] = 321;
    pages[2]['status'] = 'failed';
    pages[2]['error'] = '第三路失败，其余网页保留';
    agent.run!['deliverables'] = [agent.run!['deliverables'][1]];
    agent.htmlPagePreviews.remove(2);
    agent.htmlPagePreviews[0]!['verified'] = false;
    agent.update();
    await tester.pump();
    for (final entry in {0: '正在处理', 1: '已完成', 2: '失败'}.entries) {
      final shape =
          tester.widget<Card>(card(entry.key)).shape as RoundedRectangleBorder;
      expect(shape.side.color, roleStatusColor(entry.value));
      final badge = tester.widget<RoleStatusBadge>(
        find.byKey(ValueKey('html-status-three-${entry.key}')),
      );
      expect(badge.status, entry.value);
    }
    expect(find.textContaining('已生成 321 字符'), findsOneWidget);
    expect(find.text('第三路失败，其余网页保留'), findsOneWidget);
    expect(find.byKey(const ValueKey('download-html-three-1')), findsOneWidget);
    expect(find.byKey(const ValueKey('download-html-three-0')), findsNothing);
    expect(find.byKey(const ValueKey('download-html-three-2')), findsNothing);

    // On a narrow window, each card takes the full row without overflowing.
    tester.view.physicalSize = const Size(400, 1200);
    await tester.pump();
    final narrow = tester.getRect(grid);
    for (var i = 0; i < 3; i++) {
      final rect = tester.getRect(card(i));
      expect(rect.left, narrow.left);
      expect(rect.right, closeTo(narrow.right, .1));
      if (i > 0)
        expect(rect.top, greaterThan(tester.getRect(card(i - 1)).bottom));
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
