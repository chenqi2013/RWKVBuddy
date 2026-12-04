import 'dart:async';
import 'package:file_selector_platform_interface/file_selector_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/connection_settings.dart';

class DeploymentPicker extends FileSelectorPlatform {
  @override
  Future<XFile?> openFile({
    List<XTypeGroup>? acceptedTypeGroups,
    String? initialDirectory,
    String? confirmButtonText,
  }) async => XFile('C:/模型/Inkling.gguf');
}

class DeploymentAgent extends AgentController {
  DeploymentAgent() : super(autoConnect: false) {
    connected = true;
    backendState = {
      'status': 'idle',
      'supported': true,
      'message': '尚未部署本机推理',
      'memoryGB': 64,
      'freeMemoryGB': 40,
    };
  }
  String? command;
  Json? options;
  bool cancelled = false;
  Completer<void>? pending;
  @override
  Future<void> backendCommand(String type, {Json? options}) async {
    command = type;
    this.options = options;
    backendOperation = true;
    backendState = {
      ...backendState,
      'busy': true,
      'status': 'downloading',
      'message': '正在下载 Inkling',
      'progress': {'bytes': 1024, 'total': 2048},
    };
    pending = Completer<void>();
    update();
    await pending!.future;
    backendOperation = false;
    backendState = {
      ...backendState,
      'busy': false,
      'status': 'stopped',
      'message': '操作已取消，可再次部署以继续下载',
    };
    update();
  }

  @override
  void cancelBackendOperation() {
    cancelled = true;
    pending?.complete();
  }
}

void main() {
  testWidgets(
    'deployment entry selects local files, reports progress across closing and supports cancellation',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final original = FileSelectorPlatform.instance;
      FileSelectorPlatform.instance = DeploymentPicker();
      addTearDown(() => FileSelectorPlatform.instance = original);
      final agent = DeploymentAgent();
      addTearDown(agent.dispose);
      await tester.pumpWidget(
        MaterialApp(home: ConnectionSettings(agent: agent)),
      );
      await tester.tap(find.text('部署本机推理'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('选择主模型（GGUF）'));
      await tester.pumpAndSettle();
      expect(find.text('C:/模型/Inkling.gguf'), findsOneWidget);
      await tester.tap(find.byKey(const Key('deploy-backend')));
      await tester.pump();
      expect(agent.command, 'backend.deploy');
      expect(agent.options!['source'], 'local');
      expect(agent.options!['context'], 65536);
      expect(agent.options!['sessions'], 2);
      expect(agent.options!['configureAccess'], true);
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        .5,
      );
      await tester.tap(find.byTooltip('关闭（后台操作继续）'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('部署本机推理'));
      await tester.pump();
      expect(find.text('正在下载 Inkling'), findsOneWidget);
      expect(
        tester
            .widget<FilledButton>(find.byKey(const Key('deploy-backend')))
            .onPressed,
        isNull,
      );
      await tester.tap(find.text('取消操作'));
      await tester.pumpAndSettle();
      expect(agent.cancelled, true);
      expect(find.text('操作已取消，可再次部署以继续下载'), findsOneWidget);
    },
  );
  testWidgets(
    'network deployment offers sources and submits the preset with vision and draft',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 1100);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final agent = DeploymentAgent();
      addTearDown(agent.dispose);
      await tester.pumpWidget(
        MaterialApp(home: ConnectionSettings(agent: agent)),
      );
      await tester.tap(find.text('部署本机推理'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('网络下载模型'));
      await tester.pumpAndSettle();
      expect(find.text('Inkling-2-Mini · Q4_K_XL · 支持图片 OCR'), findsOneWidget);
      expect(find.text('ModelScope'), findsOneWidget);
      await tester.tap(find.byKey(const Key('deploy-backend')));
      await tester.pump();
      expect(agent.options!['source'], 'download');
      expect(agent.options!['mirror'], 'modelscope');
      expect(agent.options!['draft'], true);
      agent.cancelBackendOperation();
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
