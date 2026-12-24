import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/agent_templates.dart';
import 'package:rwkvbuddy/main.dart';
import 'package:rwkvbuddy/delivery_panel.dart';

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

  @override
  Future<Json> artifact(Json options) async => {'text': options['fileId']};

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
  test(
    'text image planner only uses the local Qwen4 profile and respects manual settings',
    () {
      final a = AttachmentController()
        ..connected = true
        ..posterModels = [
          {'id': 'mage', 'name': 'Mage'},
          {'id': 'flux', 'name': 'Flux'},
        ]
        ..connections = [
          {
            'model': 'qwen4-cloud',
            'baseUrl': 'https://example.com/v1',
            'protocol': 'chat',
          },
          {
            'model': 'qwen4-35b-a3b',
            'baseUrl': 'http://127.0.0.1:8041/v1',
            'protocol': 'chat',
            'supportsVision': false,
          },
        ];
      addTearDown(a.dispose);
      a.useTemplate(agentTemplates.firstWhere((t) => t['id'] == 'media'));
      a.mediaOptions['posterModel'] = 'flux';
      a.start('生成手机海报');
      expect(a.commands.last['routing']['edge']['model'], 'qwen4-35b-a3b');
      expect(a.commands.last['media']['posterModel'], 'flux');
      expect(a.commands.last['media']['optimizePrompt'], true);
      a.finish('first');
      a.mediaOptions['optimizePrompt'] = false;
      a.start('照原文画');
      expect(a.commands.last['routing']['edge']['protocol'], 'native');
      expect(a.commands.last['media']['optimizePrompt'], false);
    },
  );

  testWidgets(
    'media assistant sends a local text prompt with no attachment or vision profile',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final a = AttachmentController()
        ..connected = true
        ..inferenceRoute = 'cloud'
        ..posterModels = [
          {'id': 'mage', 'name': 'Mage-Flow Turbo Q8'},
          {'id': 'flux', 'name': 'FLUX.2 Klein 4B'},
        ];
      addTearDown(a.dispose);
      a.useTemplate(agentTemplates.firstWhere((t) => t['id'] == 'media'));
      await tester.pumpWidget(MyApp(controller: a));
      expect(find.text('文生图'), findsOneWidget);
      final input = find.byKey(const Key('message-input'));
      await tester.tap(input);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(a.commands, isEmpty);
      await tester.tap(find.byKey(const Key('image-aspect-ratio')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('横图 4:3').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('高清'));
      await tester.enterText(input, '薄荷绿色手机，玫瑰金光环');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      final cmd = a.commands.last;
      expect(cmd['question'], '薄荷绿色手机，玫瑰金光环');
      expect(cmd['mode'], 'local');
      expect(cmd['sourceMode'], 'text');
      expect(cmd['selectedFiles'], isEmpty);
      expect(cmd['routing']['deviceOnly'], true);
      expect(cmd['routing']['mode'], 'edge');
      expect(cmd['config']['model'], 'Mage-Flow Turbo Q8');
      expect(cmd['media'], {
        'kind': 'text',
        'optimizePrompt': true,
        'posterModel': 'auto',
        'posterDetail': true,
        'aspectRatio': '4:3',
      });
      a.finish('first');
      a.addFiles(['phone.jpg']);
      await tester.pump();
      expect(a.photoMode, true);
      await tester.tap(find.byKey(const Key('switch-text-image')));
      await tester.pump();
      expect(a.pendingFiles, isEmpty);
      expect(a.selectedFiles, isEmpty);
      expect(a.textImageMode, true);
      await tester.enterText(input, '夜晚的城市');
      await tester.pump();
      await tester.tap(find.byKey(const Key('send-message')));
      await tester.pump();
      expect(a.commands.last['media']['kind'], 'text');
      expect(a.commands.last['question'], '夜晚的城市');
    },
  );

  test(
    'text to image reports missing image weights instead of requesting an upload',
    () {
      final a = AttachmentController()..connected = true;
      addTearDown(a.dispose);
      a.useTemplate(agentTemplates.firstWhere((t) => t['id'] == 'media'));
      a.start('画一张海报');
      expect(a.error, contains('生图模型'));
      expect(a.commands, isEmpty);
    },
  );

  testWidgets(
    'studio accepts supplemental photos and keeps visual review on device',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final a = AttachmentController()
        ..connected = true
        ..inferenceRoute = 'cloud'
        ..studioModels = [
          {'id': 'flux', 'name': 'FLUX.2 Klein 4B'},
          {'id': 'mage-edit', 'name': 'Mage-Flow Edit Turbo'},
        ]
        ..connections = [
          {
            'model': 'qwen4-35b-a3b',
            'protocol': 'chat',
            'baseUrl': 'http://127.0.0.1:8041/v1',
            'supportsVision': true,
          },
        ];
      addTearDown(a.dispose);
      a.useTemplate(agentTemplates.firstWhere((t) => t['id'] == 'media'));
      a.addFiles(['one.mp4', 'two.mov'], studio: true);
      expect(a.selectedFiles, isEmpty);
      a.addFiles(['device.mp4', 'back.jpg', 'front.png'], studio: true);
      expect(a.studioMode, true);
      expect(a.studioModel, 'flux');
      await tester.pumpWidget(MyApp(controller: a));
      expect(find.text('商业精修'), findsOneWidget);
      await tester.tap(find.byKey(const Key('studio-model')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Mage-Flow Edit Turbo').last);
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('message-input')), '手机六面海报');
      await tester.pump();
      await tester.tap(find.byKey(const Key('send-message')));
      await tester.pump();
      expect(a.error, isEmpty);
      final cmd = a.commands.last;
      expect(cmd['media']['studioModel'], 'mage-edit');
      expect(cmd['media']['editMode'], 'studio');
      expect(cmd['selectedFiles'], ['device.mp4', 'back.jpg', 'front.png']);
      expect(cmd['routing']['mode'], 'edge');
      expect(cmd['routing']['deviceOnly'], true);
      expect(cmd['config']['model'], 'qwen4-35b-a3b');
    },
  );

  testWidgets(
    'photo edits run locally without chat credentials and follow the last edit',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final a = AttachmentController()
        ..connected = true
        ..inferenceRoute = 'cloud';
      addTearDown(a.dispose);
      a.addFiles(['test.jpg']);
      expect(a.mediaMode, isFalse);
      a.useTemplate(agentTemplates.firstWhere((t) => t['id'] == 'media'));
      await tester.pumpWidget(MyApp(controller: a));
      expect(find.text('添加图片或视频'), findsOneWidget);
      a.addFiles(['product.jpg', 'second.png']);
      expect(a.selectedFiles, isEmpty);
      a.addFiles(['product.JPEG']);
      await tester.pump();
      expect(find.text('图生图'), findsOneWidget);
      expect(find.text('自动剪辑'), findsNothing);
      expect(find.text('产品海报'), findsNothing);
      expect(
        tester
            .widget<IconButton>(find.byKey(const Key('send-message')))
            .onPressed,
        isNull,
      );
      await tester.tap(find.text('高清重绘'));
      await tester.enterText(find.byKey(const Key('message-input')), '背景调成蓝色');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      final cmd = a.commands.last;
      expect(cmd['routing']['mode'], 'edge');
      expect(cmd['routing']['deviceOnly'], true);
      expect(cmd['config']['protocol'], 'native');
      expect(cmd['config'].containsKey('apiKey'), false);
      expect(cmd['newMediaInput'], true);
      expect(cmd['privateData'], true);
      expect(cmd['media'], {
        'kind': 'image',
        'editMode': 'auto',
        'posterDetail': true,
        'fromOriginal': false,
      });
      a.finish('photo1');
      a.run!['media'] = cmd['media'];
      a.run!['deliverables'] = <Json>[
        {'name': '原图.png', 'format': 'png', 'id': 'before', 'bytes': 100},
        {'name': '创意主图.png', 'format': 'png', 'id': 'after', 'bytes': 100},
      ];
      expect(deliveryFiles(a.run!).first['id'], 'after');
      await tester.pump();
      expect(find.text('基于上一轮成图'), findsOneWidget);
      await tester.tap(find.byKey(const Key('media-edit-mode')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('局部修改').last);
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('photo-select-region')), findsOneWidget);
      a.mediaOptions['region'] = [.1, .2, .5, .7];
      await tester.tap(find.byKey(const Key('photo-reference')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('基于上传原图').last);
      await tester.pumpAndSettle();
      expect(a.mediaOptions.containsKey('region'), false);
      a.mediaOptions['region'] = [.3, .2, .6, .5];
      a.start('改为绿色');
      expect(a.commands.last['media']['editMode'], 'region');
      expect(a.commands.last['media']['region'], [.3, .2, .6, .5]);
      expect(a.mediaOptions.containsKey('region'), false);
      expect(a.commands.last['media']['fromOriginal'], true);
      expect(a.commands.last['parentRunId'], 'photo1');
      expect(a.commands.last.containsKey('newMediaInput'), false);
      a.finish('photo2');
      a.addFiles(['new.webp']);
      expect(a.photoMode, true);
      a.mediaOptions['editMode'] = 'free';
      a.start('改成插画');
      expect(a.commands.last['media']['editMode'], 'free');
      expect(a.commands.last['newMediaInput'], true);
      expect(a.commands.last['media']['fromOriginal'], false);
      a.finish('photo3');
      a.addFiles(['clip.mp4']);
      expect(a.photoMode, false);
    },
  );

  testWidgets(
    'open poster follows the next edit without showing stale artwork',
    (tester) async {
      final a = AttachmentController();
      addTearDown(a.dispose);
      Json poster(String id) => {
        'id': id,
        'name': '产品海报.png',
        'format': 'png',
        'bytes': 10,
      };
      final first = poster('old-poster');
      a.run = {
        'id': 'a',
        'media': {'poster': true},
        'status': 'completed',
        'deliverables': [first],
      };
      Widget panel([Json? initial]) => MaterialApp(
        home: Scaffold(body: DeliveryPanel(a, () {}, initialMedia: initial)),
      );
      await tester.pumpWidget(panel({'turn': a.run, 'file': first}));
      await tester.pumpAndSettle();
      expect(find.text('old-poster'), findsOneWidget);
      a.run = {
        'id': 'b',
        'parentRunId': 'a',
        'media': {'poster': true},
        'status': 'running',
        'deliverables': [],
      };
      await tester.pumpWidget(panel());
      expect(find.text('old-poster'), findsNothing);
      expect(find.text('等待本轮图片'), findsOneWidget);
      a.run!['deliverables'] = [poster('new-poster')];
      await tester.pumpWidget(panel());
      await tester.pumpAndSettle();
      expect(find.text('new-poster'), findsOneWidget);
    },
  );

  testWidgets(
    'video creator uses local vision and preserves the output choices for follow-ups',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 820));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final a = AttachmentController()
        ..connected = true
        ..inferenceRoute = 'cloud';
      addTearDown(a.dispose);
      a.connections = [
        {
          'model': 'qwen4-35b-a3b',
          'protocol': 'chat',
          'baseUrl': 'http://127.0.0.1:8041/v1',
          'supportsVision': true,
        },
      ];
      a.addFiles(['C:/视频/演示.MP4']);
      expect(a.mediaMode, isTrue);
      await tester.pumpWidget(MyApp(controller: a));
      expect(find.text('自媒体创作助手'), findsWidgets);
      await tester.tap(find.text('产品海报'));
      await tester.pump();
      await tester.tap(find.byKey(const Key('send-message')));
      await tester.pump();
      expect(a.pendingFiles, isEmpty);
      final cmd = a.commands.last;
      expect(cmd['newMediaInput'], true);
      expect(cmd['routing']['mode'], 'edge');
      expect(cmd['routing']['deviceOnly'], true);
      expect(cmd['privateData'], true);
      expect(cmd['media'], {
        'editMode': 'auto',
        'clip': true,
        'cover': true,
        'poster': false,
        'seconds': 15,
      });
      expect(cmd.containsKey('htmlConfig'), false);
      a.finish('video1');
      a.start('换简约风格');
      expect(a.commands.last['parentRunId'], 'video1');
      expect(a.commands.last.containsKey('newMediaInput'), false);
      expect(a.commands.last['reuseInputs'], false);
      expect(a.commands.last['media']['poster'], false);
      a.finish('video2');
      a.addFiles(['C:/视频/新素材.mov']);
      expect(a.selectedFiles, ['C:/视频/新素材.mov']);
      a.newTask();
      expect(a.mediaMode, false);
      expect(a.mediaOptions['poster'], true);
    },
  );

  testWidgets(
    'poster selection uses installed models and retains background size',
    (tester) async {
      await tester.binding.setSurfaceSize(const Size(1200, 800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final a = AttachmentController()..connected = true;
      addTearDown(a.dispose);
      a.posterModels = [
        {'id': 'mage', 'name': 'Mage-Flow Turbo Q8'},
        {'id': 'flux', 'name': 'FLUX.2 Klein 4B'},
        {'id': 'qwen', 'name': 'Qwen-Image 2512'},
      ];
      a.connections = [
        {
          'baseUrl': 'http://localhost:8041/v1',
          'model': 'qwen4',
          'protocol': 'chat',
        },
      ];
      a.addFiles(['clip.mp4']);
      await tester.pumpWidget(MyApp(controller: a));
      expect(find.text('自动 · Mage-Flow Turbo Q8'), findsOneWidget);
      expect(find.text('智能创作'), findsOneWidget);
      final subtitles = find.byKey(const Key('video-subtitles'));
      expect(tester.widget<FilterChip>(subtitles).selected, isTrue);
      await tester.tap(subtitles);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('compare-images')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('poster-model')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('FLUX.2 Klein 4B').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('高清背景'));
      await tester.pump();
      await tester.tap(find.byKey(const Key('send-message')));
      await tester.pump();
      expect(a.commands.last['media']['posterModel'], 'flux');
      expect(a.commands.last['media']['subtitles'], false);
      expect(a.commands.last['media']['compare'], true);
      expect(a.commands.last['media']['posterDetail'], true);
    },
  );

  test('video cannot go to remote endpoints or be mixed with documents', () {
    final a = AttachmentController()..connected = true;
    addTearDown(a.dispose);
    a.connections = [
      {
        'model': 'qwen4',
        'protocol': 'chat',
        'baseUrl': 'http://192.168.0.20:8041/v1',
        'supportsVision': true,
      },
    ];
    a.addFiles(['a.mp4', 'b.docx']);
    expect(a.selectedFiles, isEmpty);
    a.addFiles(['a.mp4']);
    a.start('生成封面');
    expect(a.commands, isEmpty);
    expect(a.error, contains('本机'));
  });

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
