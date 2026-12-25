import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/agent_templates.dart';
import 'package:rwkvbuddy/cloud_providers.dart';
import 'package:rwkvbuddy/connection_settings.dart';
import 'package:rwkvbuddy/main.dart';
import 'package:rwkvbuddy/trace_view.dart';

const image = <String, dynamic>{
  'id': 'img',
  'name': 'test images',
  'baseUrl': 'https://example.test/v1',
  'model': 'gpt-image-2.6-flare',
  'cloudProvider': 'custom',
  'executionLocation': 'cloud',
  'apiKey': 'test-only',
  'protocol': 'chat',
  'inferenceMode': 'online',
};
final chat = <String, dynamic>{
  ...image,
  'id': 'chat',
  'name': 'chat',
  'model': 'chat-example',
};

class Recorder extends AgentController {
  Recorder() : super(autoConnect: false);
  final commands = <Json>[];
  @override
  Future<void> savePreferences() async {}
  @override
  void send(Json command) {
    commands.add(command);
  }
}

void main() {
  late Recorder agent;
  setUp(() async {
    agent = Recorder()..connected = true;
    await agent.saveConnection(chat);
    await agent.saveConnection(image);
  });
  tearDown(() => agent.dispose());

  testWidgets(
    'cloud edit reports elapsed wait instead of chat tokens and updates on response',
    (tester) async {
      agent.run = {
        'id': 'image-job',
        'status': 'running',
        'media': {'cloud': true},
      };
      agent.traces = [
        {
          'id': 'api',
          'kind': 'model',
          'name': 'gpt-image-2.6-flare',
          'status': 'running',
          'startedAt': DateTime.now()
              .subtract(const Duration(seconds: 80))
              .toIso8601String(),
          'input': {
            'purpose': '云端改图',
            'reference': true,
            'referenceBytes': 1048576,
            'imageTimeoutSeconds': 900,
          },
          'phase': 'image_waiting',
        },
      ];
      Widget view() => MaterialApp(
        home: Scaffold(
          body: TraceView(agent: agent, onExport: () {}),
        ),
      );
      await tester.pumpWidget(view());
      expect(find.text('云端改图'), findsOneWidget);
      expect(find.textContaining('等待云端返回'), findsOneWidget);
      expect(find.textContaining('15 分钟'), findsOneWidget);
      expect(find.textContaining('重复计费'), findsOneWidget);
      expect(find.textContaining('分析任务'), findsNothing);
      expect(find.textContaining('等待可展示正文'), findsNothing);
      agent.traces.first.addAll({
        'phase': 'image_downloading',
        'httpStatus': 200,
        'imageBytes': 2097152,
      });
      await tester.pump(const Duration(seconds: 1));
      expect(find.textContaining('正在下载成图'), findsOneWidget);
      expect(find.textContaining('HTTP 200'), findsOneWidget);
      expect(find.textContaining('2.0 MB'), findsOneWidget);
      expect(find.textContaining('重复计费'), findsNothing);
      agent.run!['status'] = 'cancelled';
      agent.traces.first['status'] = 'cancelled';
      await tester.pumpWidget(view());
      await tester.pumpAndSettle();
      expect(find.textContaining('停止时的阶段'), findsOneWidget);
      expect(find.byType(LinearProgressIndicator), findsNothing);
    },
  );

  test(
    'separate image and chat selections, no image call for ordinary questions',
    () {
      expect(agent.cloudConnectionId, 'chat');
      expect(agent.cloudImageId, 'img');
      expect(agent.htmlConnection!['model'], chat['model']);
      for (final q in [
        '生成一张图片，手机海报',
        '生成一张图片，不要文字和水印',
        '帮我画一只小猫',
        '制作一张宣传海报',
        'generate an image of a product',
      ]) {
        expect(agent.wantsCloudImage(q), true, reason: q);
      }
      for (final q in [
        '你支持生图吗？',
        '怎么生成一张图片',
        '给我写生成图片的提示词',
        '生成一张表格',
        '不要生成一张图，只要解释',
        '分析这张图片',
        '你好',
      ]) {
        expect(agent.wantsCloudImage(q), false, reason: q);
      }
      agent.start('你好');
      expect(agent.commands.last['config']['model'], chat['model']);
      expect(agent.commands.last.containsKey('media'), false);
      agent.busy = false;
      agent.start('生成一张图片，手机海报');
      final cmd = agent.commands.last;
      expect(cmd['routing']['cloud']['model'], image['model']);
      expect(cmd['media']['cloud'], true);
      expect(cmd['media']['kind'], 'text');
      expect(cmd.containsKey('htmlConfig'), false);
      expect(cmd['reuseInputs'], false);
      agent.busy = false;
      agent.setInferenceRoute('edge');
      expect(agent.wantsCloudImage('生成一张手机海报'), false);
    },
  );
  test(
    'hybrid uses local chat when only a cloud image model is selected',
    () async {
      await agent.saveConnection({
        'id': 'edge',
        'protocol': 'chat',
        'model': 'local-qwen',
        'baseUrl': 'http://127.0.0.1:8041/v1',
        'executionLocation': 'edge',
      });
      agent.cloudConnectionId = '';
      agent.setInferenceRoute('hybrid');
      agent.start('你好');
      expect(agent.commands.last['routing']['mode'], 'edge');
      expect(agent.commands.last['config']['model'], 'local-qwen');
      agent.busy = false;
      agent.start('生成一张手机海报');
      expect(agent.commands.last['routing']['mode'], 'cloud');
      expect(agent.commands.last['config']['model'], image['model']);
    },
  );
  test(
    'cloud media assistant can edit a single photo only after upload confirmation',
    () {
      agent.useTemplate(agentTemplates.firstWhere((t) => t['id'] == 'media'));
      agent.mediaOptions['cloud'] = true;
      agent.addFiles(['example.png']);
      agent.start('把背景换成白色');
      expect(agent.commands.where((c) => c['type'] == 'run'), isEmpty);
      expect(agent.error, contains('确认上传'));
      agent.startManaged('把背景换成白色', null, confirmImageUpload: true);
      expect(agent.commands.last['confirmImageUpload'], true);
      expect(agent.commands.last['selectedFiles'], ['example.png']);
      expect(agent.commands.last['media']['kind'], 'image');
      agent.busy = false;
      agent.privateData = true;
      final count = agent.commands.length;
      agent.startManaged('把背景换成白色', null, confirmImageUpload: true);
      expect(agent.commands.length, count);
      expect(agent.error, contains('敏感'));
    },
  );
  testWidgets(
    'cloud video is prepared locally, then the live preview confirms only frames',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 850));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      agent.useTemplate(agentTemplates.firstWhere((t) => t['id'] == 'media'));
      agent.addFiles(['phone.mp4'], studio: true);
      await tester.pumpWidget(MyApp(controller: agent));
      await tester.tap(find.byKey(const Key('use-cloud-image')));
      await tester.pumpAndSettle();
      expect(find.textContaining('本机选帧'), findsOneWidget);
      expect(agent.cloudMediaMode, true);
      agent.start('用视频制作海报');
      expect(agent.error, contains('本机 Qwen4'));
      agent.connections.add({
        'id': 'local',
        'model': 'qwen4-35b-a3b',
        'baseUrl': 'http://127.0.0.1:8041/v1',
        'protocol': 'chat',
        'executionLocation': 'edge',
        'supportsVision': true,
      });
      await tester.enterText(find.byKey(const Key('message-input')), '用视频制作海报');
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('send-message')));
      await tester.pump();
      final cmd = agent.commands.last;
      expect(cmd['routing']['edge']['model'], 'qwen4-35b-a3b');
      expect(cmd['routing']['cloud']['model'], image['model']);
      expect(cmd['media']['kind'], 'video');
      expect(cmd['selectedFiles'], ['phone.mp4']);
      expect(cmd.containsKey('confirmImageUpload'), false);
      final request = <String, dynamic>{
        'name': 'image.videoFrames',
        'target': 'example.test',
        'model': image['model'],
        'requestId': 'once',
        'runId': '',
        'frames': [
          {
            'seconds': 1.5,
            'preview':
                'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+a6+0AAAAASUVORK5CYII=',
          },
        ],
        'prompt': '用视频制作海报，保留手机的蓝色外观',
      };
      agent.pendingApproval = request;
      agent.update();
      await tester.pump();
      expect(find.text('确认上传 1 张视频关键帧？'), findsOneWidget);
      expect(find.text('图 1 · 1.5 秒'), findsOneWidget);
      expect(find.textContaining('保留手机的蓝色外观'), findsOneWidget);
      await tester.tap(find.text('确认上传并生图'));
      await tester.pump();
      expect(agent.commands.last['type'], 'tool.decision');
      expect(agent.commands.last['approved'], true);
      expect(agent.pendingApproval, isNull);
    },
  );
  test(
    'video follow-ups default to the last image and can reselect from the original video',
    () {
      agent.connections.add({
        'id': 'local',
        'model': 'qwen4',
        'baseUrl': 'http://localhost:8041/v1',
        'protocol': 'chat',
        'executionLocation': 'edge',
        'supportsVision': true,
      });
      agent.useTemplate(agentTemplates.firstWhere((t) => t['id'] == 'media'));
      agent.mediaOptions['cloud'] = true;
      agent.addFiles(['camera.mov']);
      agent.start('提取产品制作海报');
      expect(agent.commands.last['media']['kind'], 'video');
      agent.busy = false;
      agent.run = {
        'id': 'prev',
        'media': {'kind': 'video', 'cloud': true},
        'deliverables': [
          {'name': '创意主图.png'},
        ],
      };
      agent.startManaged('背景改白', null, confirmImageUpload: true);
      expect(agent.commands.last['media']['previous'], true);
      expect(agent.commands.last['media']['kind'], 'image');
      expect(agent.commands.last['routing'].containsKey('edge'), false);
      agent.busy = false;
      agent.mediaOptions['fromOriginal'] = true;
      agent.start('重新从视频制作海报');
      expect(agent.commands.last['media']['kind'], 'video');
      expect(agent.commands.last.containsKey('confirmImageUpload'), false);
    },
  );
  testWidgets(
    'selecting cloud after multi-select confirms every reference in order',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 850));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      agent.useTemplate(agentTemplates.firstWhere((t) => t['id'] == 'media'));
      agent.addFiles(['phone.png', 'style.jpg'], studio: true);
      expect(agent.studioMode, true);
      await tester.pumpWidget(MyApp(controller: agent));
      await tester.tap(find.byKey(const Key('use-cloud-image')));
      await tester.pumpAndSettle();
      expect(agent.cloudMediaMode, true);
      expect(agent.studioMode, false);
      expect(find.text('图 2 · style.jpg'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('message-input')),
        '图 1 的产品，图 2 的背景',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('send-message')));
      await tester.pumpAndSettle();
      expect(find.textContaining('上传 2 张参考图'), findsOneWidget);
      expect(
        find.textContaining('图 1 · phone.png\n图 2 · style.jpg'),
        findsOneWidget,
      );
      expect(agent.commands.where((c) => c['type'] == 'run'), isEmpty);
      await tester.tap(find.text('确认上传并改图'));
      await tester.pumpAndSettle();
      final cmd = agent.commands.last;
      expect(cmd['selectedFiles'], ['phone.png', 'style.jpg']);
      expect(cmd['confirmImageUpload'], true);
      expect(cmd['media']['kind'], 'image');
      expect(cmd['media']['cloud'], true);
      expect(cmd['routing']['mode'], 'cloud');
    },
  );
  test(
    'cloud keeps all selected photos and distinguishes previous artwork from originals',
    () {
      agent.useTemplate(agentTemplates.firstWhere((t) => t['id'] == 'media'));
      agent.mediaOptions['cloud'] = true;
      final files = List.generate(6, (i) => 'ref-$i.webp');
      agent.addFiles([...files, 'other.png'], studio: true);
      expect(agent.error, contains('1–6'));
      expect(agent.selectedFiles, isEmpty);
      agent.addFiles(['clip.mp4', 'other.png'], studio: true);
      expect(agent.selectedFiles, isEmpty);
      agent.addFiles(files, studio: true);
      expect(agent.cloudMediaMode, true);
      agent.start('按顺序拼接');
      expect(agent.error, contains('确认上传'));
      agent.startManaged('按顺序拼接', null, confirmImageUpload: true);
      expect(agent.commands.last['selectedFiles'], files);
      agent.busy = false;
      agent.run = {
        'id': 'prev',
        'media': {'kind': 'image', 'cloud': true},
        'deliverables': [
          {'name': '创意主图.png'},
        ],
      };
      agent.startManaged('修改', null, confirmImageUpload: true);
      expect(agent.commands.last['media']['previous'], true);
      agent.busy = false;
      agent.mediaOptions['fromOriginal'] = true;
      agent.startManaged('从头再来', null, confirmImageUpload: true);
      expect(agent.commands.last['media']['previous'], isNull);
      expect(agent.commands.last['selectedFiles'], files);
    },
  );
  test(
    'previous artwork edits need consent, financial requests are blocked',
    () {
      agent.run = {
        'id': 'previous',
        'media': {'cloud': true, 'kind': 'text'},
        'deliverables': [
          {'name': '创意主图.png'},
        ],
      };
      agent.inputsChanged = false;
      expect(agent.usePreviousImage('把背景换成红色'), true);
      agent.start('把背景换成红色');
      expect(agent.commands, isEmpty);
      agent.startManaged('把背景换成红色', null, confirmImageUpload: true);
      expect(agent.commands.single['media']['previous'], true);
      agent.busy = false;
      agent.start('生成一张银行流水图片');
      expect(agent.error, contains('财务'));
      expect(agent.commands.length, 1);
    },
  );
  testWidgets(
    'ordinary chat offers a choice before charging for image generation',
    (tester) async {
      await tester.pumpWidget(MyApp(controller: agent));
      await tester.enterText(
        find.byKey(const Key('message-input')),
        '生成一张手机海报',
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('send-message')));
      await tester.pumpAndSettle();
      expect(find.text('使用云端生图？'), findsOneWidget);
      expect(agent.commands.where((c) => c['type'] == 'run'), isEmpty);
      await tester.tap(find.text('生成图片'));
      await tester.pumpAndSettle();
      expect(agent.commands.last['media']['kind'], 'text');
    },
  );
  testWidgets(
    'custom image profile presents Images API and does not expose chat controls',
    (tester) async {
      tester.view.physicalSize = const Size(1050, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(home: ConnectionSettings(agent: agent)),
      );
      await tester.tap(find.byKey(const Key('cloud-preset-custom')));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, '模型 ID'),
        image['model'],
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('Images API'), findsOneWidget);
      expect(find.text('测试生图'), findsOneWidget);
      expect(find.text('JSON 输出模式'), findsNothing);
      expect(
        isImageConnection({'modelType': 'image', 'model': 'custom-alias'}),
        true,
      );
      await tester.enterText(
        find.widgetWithText(TextField, '服务地址'),
        image['baseUrl'],
      );
      await tester.enterText(
        find.widgetWithText(TextField, 'API Key'),
        'test-only',
      );
      await tester.tap(find.text('测试生图'));
      await tester.pumpAndSettle();
      expect(find.text('确认测试生图？'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(agent.commands, isEmpty);
    },
  );
}
