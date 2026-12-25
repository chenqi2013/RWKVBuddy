import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' show AppExitResponse;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/services.dart';
import 'agent_controller.dart';
import 'workspace_controls.dart';
import 'workspace_options.dart';
import 'workspace_language.dart';
import 'agent_center.dart';
import 'external_tools.dart';
import 'connection_settings.dart';
import 'trace_view.dart';
import 'live_html_preview.dart';
import 'html_preview_pane.dart';
import 'inference_routing_panel.dart';
import 'team_chat.dart';
import 'team_builder.dart';
import 'usage_summary.dart';
import 'cost_center.dart';
import 'delivery_panel.dart';
import 'photo_region.dart';
import 'dart:io';
import 'package:flutter_markdown/flutter_markdown.dart';

const ink = Color(0xFF252525);
const accent = Color(0xFF252525);
const muted = Color(0xFF8A8A8A);
const surface = Color(0xFFF7F7F7);
const line = Color(0xFFE8E8E8);

String taskDateLabel(String? timestamp, {DateTime? now}) {
  final created = DateTime.tryParse(timestamp ?? '')?.toLocal();
  if (created == null) return '';
  final current = (now ?? DateTime.now()).toLocal();
  final days = DateTime.utc(
    current.year,
    current.month,
    current.day,
  ).difference(DateTime.utc(created.year, created.month, created.day)).inDays;
  if (days <= 0) return '今天';
  if (days == 1) return '昨天';
  return '$days天前';
}

void main() => runApp(const MyApp());

class MyApp extends StatelessWidget {
  const MyApp({super.key, this.controller});
  final AgentController? controller;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'TECNO Buddy · 文件助手',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      useMaterial3: true,
      fontFamily: 'PingFang SC',
      fontFamilyFallback: const ['Microsoft YaHei', 'Noto Sans CJK SC'],
      colorScheme: ColorScheme.fromSeed(
        seedColor: accent,
        primary: accent,
        onPrimary: Colors.white,
        secondary: const Color(0xFF5D7067),
        surface: Colors.white,
        surfaceTint: Colors.transparent,
        outline: line,
      ),
      scaffoldBackgroundColor: Colors.white,
      canvasColor: Colors.white,
      popupMenuTheme: PopupMenuThemeData(
        color: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 5,
        shadowColor: const Color(0x18000000),
        menuPadding: const EdgeInsets.all(6),
        position: PopupMenuPosition.under,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: const BorderSide(color: line),
        ),
        textStyle: const TextStyle(
          fontFamily: 'PingFang SC',
          fontSize: 12,
          color: ink,
        ),
        labelTextStyle: WidgetStateProperty.resolveWith(
          (states) => TextStyle(
            fontFamily: 'PingFang SC',
            fontSize: 12,
            color: states.contains(WidgetState.disabled)
                ? const Color(0xFFB8B8B8)
                : ink,
          ),
        ),
        iconColor: const Color(0xFF666666),
        iconSize: 18,
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        elevation: 8,
        shadowColor: const Color(0x18000000),
        barrierColor: const Color(0x40000000),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(18),
          side: const BorderSide(color: line),
        ),
        titleTextStyle: const TextStyle(
          fontFamily: 'PingFang SC',
          fontSize: 16,
          fontWeight: FontWeight.w600,
          color: ink,
        ),
        contentTextStyle: const TextStyle(
          fontFamily: 'PingFang SC',
          fontSize: 13,
          height: 1.8,
          color: Color(0xFF727272),
        ),
        actionsPadding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
      ),
      bottomSheetTheme: const BottomSheetThemeData(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        showDragHandle: true,
        dragHandleColor: Color(0xFFD5D5D5),
        dragHandleSize: Size(32, 3),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18)),
        ),
      ),
      textTheme: const TextTheme(
        bodyLarge: TextStyle(color: ink, fontSize: 14, height: 1.7),
        bodyMedium: TextStyle(color: ink, fontSize: 13, height: 1.65),
        bodySmall: TextStyle(color: muted, fontSize: 12, height: 1.6),
      ),
      dividerColor: line,
      appBarTheme: const AppBarTheme(
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        foregroundColor: ink,
        elevation: 0,
        titleTextStyle: TextStyle(
          color: ink,
          fontSize: 16,
          fontWeight: FontWeight.w600,
        ),
      ),
      tooltipTheme: const TooltipThemeData(
        waitDuration: Duration(milliseconds: 500),
      ),
      iconButtonTheme: IconButtonThemeData(
        style: IconButton.styleFrom(
          foregroundColor: const Color(0xFF666666),
          hoverColor: const Color(0xFFF0F0F0),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: TextButton.styleFrom(
          foregroundColor: const Color(0xFF646464),
          textStyle: const TextStyle(fontSize: 12),
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        ),
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: FilledButton.styleFrom(
          backgroundColor: ink,
          foregroundColor: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: OutlinedButton.styleFrom(
          foregroundColor: ink,
          side: const BorderSide(color: line),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      ),
      chipTheme: ChipThemeData(
        backgroundColor: surface,
        selectedColor: const Color(0xFFECEEEE),
        side: const BorderSide(color: line),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        labelStyle: const TextStyle(color: ink, fontSize: 12),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: line),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: line),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(12),
          borderSide: const BorderSide(color: Color(0xFFB0B0B0)),
        ),
        hintStyle: const TextStyle(color: Color(0xFFA0A0A0), fontSize: 14),
        contentPadding: const EdgeInsets.all(16),
      ),
    ),
    home: WorkspacePage(controller: controller),
  );
}

class WorkspacePage extends StatefulWidget {
  const WorkspacePage({super.key, this.controller});
  final AgentController? controller;
  @override
  State<WorkspacePage> createState() => _WorkspacePageState();
}

class _WorkspacePageState extends State<WorkspacePage>
    with WidgetsBindingObserver, SingleTickerProviderStateMixin {
  late final AgentController agent;
  final prompt = TextEditingController();
  final contentScroll = ScrollController(keepScrollOffset: false);
  String _lastRunId = '';
  bool _scrollQueued = false;
  bool _resetScrollPending = false;
  bool _followingLatest = false;
  late final Ticker _followTicker;
  Duration _lastFollowTick = Duration.zero;
  bool _exiting = false;
  bool _sidebarOpen = true;
  bool _previewExpanded = false, _deliveries = false;
  Json? _mediaPreview;
  double _previewFraction = .5;
  String? _hoveredHistoryId;
  String? _historyMenuId;
  String? _hoveredPrompt;
  final _pendingTarget = GlobalKey();
  final anchors = <String, GlobalKey>{};
  int _category = 0;
  final promptFocus = FocusNode();
  String tr(String value) => ui(agent.uiLanguage, value);
  bool planning = false;
  @override
  void initState() {
    super.initState();
    agent = widget.controller ?? AgentController();
    desktopChannel.setMethodCallHandler((call) async {
      if (call.method == 'drop' &&
          mounted &&
          ModalRoute.of(context)?.isCurrent == true) {
        await acceptDrop(agent, List<String>.from(call.arguments as List));
        if (mounted) promptFocus.requestFocus();
      }
    });
    _lastRunId = agent.runId;
    _followingLatest = agent.busy;
    _followTicker = createTicker(_advanceFollowScroll);
    agent.addListener(_followConversation);
    WidgetsBinding.instance.addObserver(this);
    _queueFollowScroll();
  }

  @override
  Future<AppExitResponse> didRequestAppExit() async {
    if (!_exiting) {
      _exiting = true;
      await agent.shutdown();
    }
    return AppExitResponse.exit;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    desktopChannel.setMethodCallHandler(null);
    agent.removeListener(_followConversation);
    if (widget.controller == null) agent.dispose();
    promptFocus.dispose();
    prompt.dispose();
    _followTicker.dispose();
    contentScroll.dispose();
    super.dispose();
  }

  void _followConversation() {
    final changed = agent.runId != _lastRunId;
    _lastRunId = agent.runId;
    if (changed) {
      _followTicker.stop();
      _followingLatest = agent.busy;
      _resetScrollPending = true;
    }
    _queueFollowScroll();
  }

  void _queueFollowScroll() {
    if (_scrollQueued) return;
    _scrollQueued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollQueued = false;
      if (!mounted || !contentScroll.hasClients) return;
      if (_resetScrollPending) {
        _resetScrollPending = false;
        contentScroll.jumpTo(0);
        if (!agent.busy && agent.run?['status'] == 'pending') {
          final target = _pendingTarget.currentContext;
          if (target != null) Scrollable.ensureVisible(target, alignment: 0.6);
          promptFocus.requestFocus();
        }
      }
      if (_followingLatest &&
          !_followTicker.isActive &&
          contentScroll.position.extentAfter > 0.5) {
        _lastFollowTick = Duration.zero;
        _followTicker.start();
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _advanceFollowScroll(Duration elapsed) {
    if (!_followingLatest || !contentScroll.hasClients) {
      _followTicker.stop();
      return;
    }
    final position = contentScroll.position;
    final remaining = position.maxScrollExtent - position.pixels;
    if (remaining <= 0.5) {
      if (remaining > 0) contentScroll.jumpTo(position.maxScrollExtent);
      _followTicker.stop();
      return;
    }
    final milliseconds = _lastFollowTick == Duration.zero
        ? 16.0
        : (elapsed - _lastFollowTick).inMicroseconds / 1000;
    _lastFollowTick = elapsed;
    final fraction = (milliseconds / 80).clamp(0.01, 0.4);
    contentScroll.jumpTo(position.pixels + remaining * fraction);
  }

  bool _onConversationScroll(ScrollNotification notification) {
    if (notification.depth != 0) return false;
    final direction = notification is UserScrollNotification
        ? notification.direction
        : notification is ScrollUpdateNotification
        ? contentScroll.position.userScrollDirection
        : null;
    if (direction == null) return false;
    if (direction == ScrollDirection.forward) {
      _followingLatest = false;
      _followTicker.stop();
    } else if (notification is UserScrollNotification ||
        direction == ScrollDirection.reverse) {
      _followingLatest = notification.metrics.extentAfter <= 24;
      if (_followingLatest) _queueFollowScroll();
    }
    return false;
  }

  Future<void> chooseDirectory() async {
    final selected = await getDirectoryPath(confirmButtonText: '分析此目录');
    if (selected != null) agent.setWorkspace(selected);
  }

  Future<void> chooseFiles() async {
    try {
      if (agent.mediaMode) {
        final files = await openFiles(
          acceptedTypeGroups: const [
            XTypeGroup(
              label: '图片或视频',
              extensions: [
                ...AgentController.photoTypes,
                ...AgentController.videoTypes,
              ],
            ),
          ],
        );
        if (mounted && files.isNotEmpty)
          agent.addFiles(files.map((f) => f.path), studio: true);
        return;
      }
      final files = await openFiles(
        confirmButtonText: '添加到分析任务',
        acceptedTypeGroups: const [
          XTypeGroup(
            label: '文档、表格、图片、视频与文本',
            extensions: [
              ...AgentController.videoTypes,
              'pdf',
              'doc',
              'docx',
              'xls',
              'xlsx',
              'pptx',
              'go',
              'rs',
              'cpp',
              'cs',
              'c',
              'h',
              'java',
              'swift',
              'kt',
              'jsx',
              'tsx',
              'html',
              'css',
              'vue',
              'sql',
              'png',
              'jpg',
              'jpeg',
              'bmp',
              'tif',
              'tiff',
              'txt',
              'md',
              'csv',
              'tsv',
              'json',
              'jsonl',
              'yaml',
              'yml',
              'dart',
              'ts',
              'js',
              'mjs',
              'py',
              'toml',
            ],
          ),
        ],
      );
      if (mounted) agent.addFiles(files.map((file) => file.path));
    } catch (error) {
      agent.error = '无法选择文件：$error';
      agent.update();
    }
  }

  Future<void> exportReport() async {
    final location = await getSaveLocation(
      suggestedName: 'TECNO Buddy-分析报告.md',
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Markdown 报告', extensions: ['md']),
      ],
    );
    if (location != null) {
      agent.send({
        'type': 'export',
        'runId': agent.runId,
        'path': location.path,
      });
    }
  }

  Future<void> exportFile(Json file, String runId) async {
    final name = file['name'] as String;
    final location = await getSaveLocation(
      suggestedName: name,
      acceptedTypeGroups: [
        XTypeGroup(label: '成果文件', extensions: [name.split('.').last]),
      ],
    );
    if (location == null || !mounted) return;
    try {
      final target = File(location.path);
      final result = await resolveArtifact(context, agent, {
        'action': 'save',
        'runId': runId,
        'fileId': file['id'],
        'directory': target.parent.path,
        'name': target.uri.pathSegments.last,
      });
      if (!mounted || result == null) return;
      agent.notice = '${tr("已保存")} ${result["path"]}';
    } catch (e) {
      if (!mounted) return;
      agent.error = e.toString();
    }
    agent.update();
  }

  Future<void> exportHtmlPreview(
    String html,
    String runId, {
    required bool verified,
    int? pageIndex,
  }) async {
    final name =
        '分析网页${verified ? '' : '-草稿'}${pageIndex == null ? '' : '-${pageIndex + 1}'}-${runId.split('-').first}.html';
    try {
      final location = await getSaveLocation(
        suggestedName: name,
        acceptedTypeGroups: const [
          XTypeGroup(label: 'HTML 网页', extensions: ['html']),
        ],
      );
      if (location == null) return;
      final path = location.path.toLowerCase().endsWith('.html')
          ? location.path
          : '${location.path}.html';
      await XFile.fromData(
        Uint8List.fromList(utf8.encode(html)),
        mimeType: 'text/html',
        name: name,
      ).saveTo(path);
      if (!mounted) return;
      agent.notice = '${verified ? '网页' : '网页草稿（未作为正式成果）'}已保存到 $path';
      agent.update();
    } catch (error) {
      if (!mounted) return;
      agent.error = '下载网页失败：$error';
      agent.update();
    }
  }

  Future<void> _session(String action) async {
    if (action != 'enter' &&
        await showDialog<bool>(
              context: context,
              builder: (ctx) => AlertDialog(
                title: Text(tr(action == 'exit' ? '退出演示' : '重置演示')),
                content: Text(tr('清除本次演示中的对话、导入副本及生成文件，保留原文件和正常历史。')),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: Text(tr('取消')),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: Text(tr('确认')),
                  ),
                ],
              ),
            ) !=
            true)
      return;
    if (!mounted || !await agent.exhibitionSession(action) || !mounted) return;
    prompt.clear();
    setState(() {
      _category = 0;
      _previewExpanded = false;
    });
    try {
      await desktopChannel.invokeMethod<bool>('fullscreen', agent.exhibition);
    } on MissingPluginException {
      // The isolated workspace is also available without a native window.
    } on PlatformException catch (e) {
      agent.notice = e.message ?? e.code;
      agent.update();
    }
    if (mounted) promptFocus.requestFocus();
  }

  Future<void> submit() async {
    if ((prompt.text.trim().isEmpty &&
            (!agent.mediaMode ||
                agent.textImageMode ||
                agent.cloudMediaMode ||
                agent.hasPhotoReferences ||
                agent.studioMode)) ||
        !agent.connected ||
        agent.busy ||
        planning ||
        agent.switchingExhibition)
      return;
    if (!agent.cloudMediaMode &&
        agent.photoMode &&
        agent.mediaEditMode == 'region' &&
        agent.mediaOptions['region'] == null) {
      if (!await _pickRegion() || !mounted) return;
    }
    final question = agent.mediaMode && prompt.text.trim().isEmpty
        ? '分析视频画面与亮点，写一段社媒发布文案。'
        : prompt.text;
    if (agent.wantsCloudImage(question)) {
      final model = agent.cloudImage;
      final previous = agent.usePreviousImage(question);
      final upload = previous || agent.hasPhotoReferences;
      if (model == null || agent.inferenceRoute == 'edge' || agent.offline) {
        agent.start(question);
        return;
      }
      final files = List.of(agent.selectedFiles);
      final runId = agent.runId;
      final host = Uri.tryParse(model['baseUrl'])?.host ?? '';
      if (!agent.mediaMode || upload) {
        planning = true;
        final choice = await showDialog<String>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(upload ? '确认上传图片并修改？' : '使用云端生图？'),
            content: SingleChildScrollView(
              child: Text(
                [
                  '将向 $host 的 ${model['model']} 发送本次描述，可能产生费用。',
                  if (previous)
                    '仅上传上轮生成的图片。'
                  else if (upload) ...[
                    '按以下顺序上传 ${files.length} 张参考图，生成 1 张图片。',
                    for (final (index, path) in files.indexed)
                      '图 ${index + 1} · $path',
                  ],
                ].join('\n'),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('取消'),
              ),
              if (!agent.mediaMode)
                TextButton(
                  onPressed: () => Navigator.pop(ctx, 'chat'),
                  child: const Text('仅文字回答'),
                ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, 'image'),
                child: Text(upload ? '确认上传并改图' : '生成图片'),
              ),
            ],
          ),
        );
        planning = false;
        if (!mounted ||
            choice == null ||
            agent.busy ||
            prompt.text != question ||
            agent.cloudImage != model ||
            !agent.wantsCloudImage(question) ||
            previous != agent.usePreviousImage(question) ||
            runId != agent.runId ||
            !listEquals(files, agent.selectedFiles))
          return;
        agent.startManaged(
          question,
          null,
          confirmImageUpload: upload,
          chatOnly: choice == 'chat',
        );
      } else {
        agent.start(question);
      }
      if (agent.error.isEmpty) prompt.clear();
      return;
    }
    final plan = agent.mediaMode
        ? null
        : delegationPlan(
            agent.concierge,
            question,
            agent.selectedFiles.length,
            folder:
                agent.sourceMode == 'directory' && agent.workspace.isNotEmpty,
          );
    if (plan != null) {
      planning = true;
      final approve = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(tr('执行方案')),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${tr(plan['name'])} · ${tr(cooperation[agent.concierge]!)}',
                ),
                const SizedBox(height: 12),
                for (final role in plan['members']) Text('• ${role['name']}'),
                const SizedBox(height: 12),
                Text(tr(routes[agent.inferenceRoute]!)),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(tr('取消')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(tr('单兵处理')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(tr('确认')),
            ),
          ],
        ),
      );
      planning = false;
      if (!mounted || approve == null || agent.busy || prompt.text != question)
        return;
      agent.startManaged(question, approve ? plan : null);
    } else {
      agent.start(question);
    }
    if (agent.error.isEmpty) prompt.clear();
  }

  KeyEventResult _onPromptKey(FocusNode node, KeyEvent event) {
    if (event.logicalKey != LogicalKeyboardKey.enter &&
        event.logicalKey != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    final composing = prompt.value.composing;
    if (composing.isValid && !composing.isCollapsed) {
      // Let the platform IME confirm candidates without submitting the prompt.
      return KeyEventResult.skipRemainingHandlers;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isAltPressed) return KeyEventResult.ignored;
    if (keyboard.isShiftPressed) {
      if (event is KeyDownEvent || event is KeyRepeatEvent) {
        Actions.invoke(
          promptFocus.context!,
          ReplaceTextIntent(
            prompt.value,
            '\n',
            prompt.selection,
            SelectionChangedCause.keyboard,
          ),
        );
      }
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent) submit();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: agent,
    builder: (context, _) => LayoutBuilder(
      builder: (context, constraints) {
        final sidebar =
            !agent.exhibition &&
            constraints.maxWidth >= 880 &&
            _sidebarOpen &&
            !(agent.webPreview != null && _previewExpanded);
        final media = MediaQuery.of(context);
        return MediaQuery(
          data: agent.exhibition
              ? media.copyWith(textScaler: const TextScaler.linear(1.2))
              : media,
          child: Scaffold(
            body: Stack(
              fit: StackFit.expand,
              children: [
                ExcludeFocus(
                  excluding: agent.pendingApproval != null,
                  child: Row(
                    children: [
                      if (sidebar) SizedBox(width: 248, child: _sidebar()),
                      Expanded(child: _workspaceWithPreview(sidebar)),
                    ],
                  ),
                ),
                if (agent.pendingApproval case final request?) ...[
                  const ModalBarrier(dismissible: false, color: Colors.black38),
                  ToolApproval(agent: agent, request: request),
                ],
              ],
            ),
          ),
        );
      },
    ),
  );

  Future<void> renameTask(Json item) async {
    var title = (item['title'] ?? item['question']) as String;
    final choice = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(tr('重命名')),
        content: TextFormField(
          initialValue: title,
          autofocus: true,
          maxLength: 100,
          onChanged: (v) => title = v,
          onFieldSubmitted: (v) => Navigator.pop(ctx, v),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(tr('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, title),
            child: Text(tr('保存')),
          ),
        ],
      ),
    );
    if (choice != null && choice.trim().isNotEmpty)
      agent.send({'type': 'run.rename', 'runId': item['id'], 'title': choice});
  }

  Widget _workspaceColumn(bool sidebar) => Column(
    children: [
      _header(sidebar),
      if (agent.showBanner && agent.banner.isNotEmpty)
        Wrap(
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(tr(agent.banner)),
            if (agent.recovered || agent.offline)
              TextButton(
                onPressed: () {
                  agent.setInferenceRoute('hybrid');
                  unawaited(agent.probeNetwork());
                },
                child: Text(tr('切回智能路由')),
              ),
          ],
        ),
      if (agent.projectRoot.isNotEmpty)
        TextButton.icon(
          onPressed: agent.busy
              ? null
              : () => workspaceOptions(context, agent, project: true),
          icon: Icon(
            agent.projectSettings['authorized'] == true
                ? Icons.folder_open
                : Icons.folder_off_outlined,
            size: 15,
          ),
          label: Text(
            '${agent.projectRoot} · ${tr(agent.projectSettings['authorized'] == true ? '允许外发' : '本机处理')}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      if (agent.error.isNotEmpty) _message(agent.error, true),
      if (agent.notice.isNotEmpty) _message(agent.notice, false),
      Expanded(child: agent.run == null ? _welcome() : _taskWorkspace()),
    ],
  );

  Widget _workspaceWithPreview(bool sidebar) => LayoutBuilder(
    builder: (context, constraints) {
      final document = agent.webPreview;
      if (document == null && _deliveries && agent.run != null) {
        final panel = DeliveryPanel(
          agent,
          () => setState(() => _deliveries = false),
          key: ValueKey((
            agent.run?['media'] == null
                ? agent.runId
                : agent.run?['conversationId'] ?? agent.runId,
            _mediaPreview,
          )),
          initialMedia: _mediaPreview?['owner'] == agent.runId
              ? _mediaPreview
              : null,
        );
        if (constraints.maxWidth < 850) return panel;
        return Row(
          children: [
            Expanded(child: _workspaceColumn(sidebar)),
            const VerticalDivider(width: 1),
            SizedBox(
              width: (constraints.maxWidth * .4).clamp(365, 700),
              child: panel,
            ),
          ],
        );
      }
      if (document == null) return _workspaceColumn(sidebar);
      final pane = HtmlPreviewPane(
        document: {...document, 'isolated': agent.isolatedPreview},
        pages: agent.webPreviewPages,
        expanded: _previewExpanded,
        onExpand: () => setState(() => _previewExpanded = !_previewExpanded),
        onClose: () {
          _previewExpanded = false;
          agent.closeWebPreview();
        },
        onRetry: () => agent.openHtml(
          document['runId'] as String,
          document['fileId'] as String,
        ),
        onSelect: (page) => page['fileId'] != null
            ? agent.openHtml(
                document['runId'] as String,
                page['fileId'] as String,
              )
            : agent.openHtmlPreview(
                document['runId'] as String,
                (page['pageIndex'] as num?)?.toInt() ?? 0,
              ),
        onDownload:
            document['loading'] == true ||
                document['verified'] != true &&
                    document['documentComplete'] != true ||
                (document['html'] as String? ?? '').isEmpty
            ? null
            : () => document['file'] is Map
                  ? exportFile(
                      Map<String, dynamic>.from(document['file'] as Map),
                      document['runId'] as String,
                    )
                  : exportHtmlPreview(
                      document['html'] as String,
                      document['runId'] as String,
                      verified: document['verified'] == true,
                      pageIndex: document['pageIndex'] as int?,
                    ),
      );
      if (_previewExpanded || constraints.maxWidth < 850) return pane;
      final width = (constraints.maxWidth * _previewFraction).clamp(
        400.0,
        constraints.maxWidth - 408,
      );
      return Row(
        children: [
          Expanded(child: _workspaceColumn(sidebar)),
          MouseRegion(
            cursor: SystemMouseCursors.resizeColumn,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onHorizontalDragUpdate: (details) => setState(() {
                _previewFraction =
                    ((width - details.delta.dx) / constraints.maxWidth).clamp(
                      .25,
                      .75,
                    );
              }),
              child: Container(
                width: 8,
                color: const Color(0xFFF1F1F1),
                child: const Center(
                  child: SizedBox(
                    width: 2,
                    height: 32,
                    child: ColoredBox(color: Color(0xFFCCCCCC)),
                  ),
                ),
              ),
            ),
          ),
          SizedBox(width: width, child: pane),
        ],
      );
    },
  );

  void _newTask() {
    _deliveries = false;
    _mediaPreview = null;
    agent.newTask();
    prompt.clear();
    promptFocus.requestFocus();
  }

  Future<void> _newGroup() async {
    final team = await showTeamBuilder(context, agent, create: true);
    if (!mounted || team == null) return;
    final initial = List<String>.from(team.remove('initialFiles') ?? []);
    final inspected = {
      for (final path in initial) path: agent.inspections[path],
    };
    _newTask();
    agent.configureTeam(true, team);
    if (initial.isNotEmpty) agent.addFiles(initial, inspected: inspected);
  }

  Future<void> _showCenter() async {
    if (agent.busy) return;
    final template = await showDialog<Json>(
      context: context,
      builder: (_) => AgentCenter(agent: agent),
    );
    if (!mounted || template == null || agent.busy) return;
    agent.useTemplate(template);
    _fillPrompt(agent.mediaMode ? '' : template['starter']);
  }

  Future<void> _showTools() => showDialog<void>(
    context: context,
    builder: (_) => ExternalToolsDialog(agent: agent),
  );

  Widget _createButton(
    String label,
    IconData icon,
    bool selected,
    VoidCallback onPressed,
  ) => TextButton.icon(
    onPressed: agent.busy ? null : onPressed,
    icon: Icon(icon, size: 15),
    label: Text(
      tr(label),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w500),
    ),
    style: TextButton.styleFrom(
      foregroundColor: ink,
      backgroundColor: selected ? const Color(0xFFEAEAEA) : Colors.transparent,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      minimumSize: const Size(0, 40),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(9),
        side: BorderSide(color: selected ? Colors.transparent : line),
      ),
    ),
  );

  Widget _sidebar() => Container(
    decoration: const BoxDecoration(
      color: surface,
      border: Border(right: BorderSide(color: line)),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(21, 21, 13, 12),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'TECNO Buddy',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    letterSpacing: -.3,
                  ),
                ),
              ),
              IconButton(
                tooltip: '收起侧栏',
                onPressed: () => setState(() => _sidebarOpen = false),
                icon: const Icon(Icons.space_dashboard_outlined, size: 18),
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _createButton(
                '新建对话',
                Icons.add_circle_outline_rounded,
                !agent.groupChat,
                _newTask,
              ),
              const SizedBox(height: 6),
              _createButton(
                '新建专家团',
                Icons.group_add_outlined,
                agent.groupChat,
                _newGroup,
              ),
              const SizedBox(height: 6),
              Row(
                children: [
                  Expanded(
                    child: _createButton(
                      '智能体中心',
                      Icons.hub_outlined,
                      agent.persona != null,
                      _showCenter,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: _createButton(
                      '外部工具',
                      Icons.extension_outlined,
                      agent.useStatistics || agent.useMcp || agent.useFolder,
                      _showTools,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(25, 15, 20, 12),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  tr('最近任务'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: muted, fontSize: 11),
                ),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: tr('算力与成本中心'),
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => CostCenter(agent),
                ),
                icon: const Icon(Icons.insights, size: 18),
              ),
              IconButton(
                visualDensity: VisualDensity.compact,
                tooltip: tr('项目工作区'),
                onPressed: agent.busy
                    ? null
                    : () => workspaceOptions(context, agent, project: true),
                icon: Icon(
                  agent.projectRoot.isEmpty
                      ? Icons.folder_outlined
                      : Icons.folder,
                  size: 17,
                ),
              ),
              if (agent.historyLoading) ...[
                const SizedBox(width: 8),
                const SizedBox(
                  width: 10,
                  height: 10,
                  child: CircularProgressIndicator(strokeWidth: 1.3),
                ),
              ],
            ],
          ),
        ),
        Expanded(
          child: agent.history.isEmpty
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(22, 45, 22, 0),
                  child: Column(
                    children: [
                      const Icon(
                        Icons.chat_bubble_outline_rounded,
                        size: 24,
                        color: Color(0xFFC4C4C4),
                      ),
                      const SizedBox(height: 13),
                      Text(
                        tr(agent.historyLoading ? '正在加载历史记录…' : '从一个想法开始'),
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF666666),
                        ),
                      ),
                      const SizedBox(height: 5),
                      Text(
                        tr(agent.historyLoading ? '正在读取本机记录' : '你的任务会保存在这里'),
                        style: const TextStyle(fontSize: 11, color: muted),
                      ),
                    ],
                  ),
                )
              : ListView.builder(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  itemCount: agent.history.length,
                  itemBuilder: (_, index) {
                    final item = agent.history[index];
                    final id = item['id'] as String;
                    return Padding(
                      key: ValueKey('history-item-$id'),
                      padding: const EdgeInsets.only(bottom: 4),
                      child: MouseRegion(
                        onEnter: (_) => setState(() => _hoveredHistoryId = id),
                        onExit: (_) => setState(() => _hoveredHistoryId = null),
                        child: Material(
                          color: item['id'] == agent.runId
                              ? const Color(0xFFEAEAEA)
                              : Colors.transparent,
                          borderRadius: BorderRadius.circular(9),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(9),
                            onTap:
                                agent.busy ||
                                    (agent.historyLoading && !agent.connected)
                                ? null
                                : () => agent.load(item['id'] as String),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 13,
                                vertical: 11,
                              ),
                              child: Row(
                                children: [
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          tr(
                                            statusLabel(
                                              id == agent.runId &&
                                                      agent.pendingApproval !=
                                                          null
                                                  ? 'pending'
                                                  : item['status'],
                                            ),
                                          ),
                                          style: TextStyle(
                                            fontSize: 10,
                                            color: _statusColor(item['status']),
                                          ),
                                        ),
                                        if ((item['teamName'] as String? ?? '')
                                            .isNotEmpty)
                                          Text(
                                            '群聊 · ${item['teamName']}',
                                            style: const TextStyle(
                                              fontSize: 10,
                                              color: muted,
                                            ),
                                          ),
                                        Row(
                                          children: [
                                            Expanded(
                                              child: Text(
                                                item['question'] as String,
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                                style: const TextStyle(
                                                  fontSize: 12,
                                                  height: 1.6,
                                                ),
                                              ),
                                            ),
                                            if (item['pinned'] == true)
                                              const Padding(
                                                padding: EdgeInsets.only(
                                                  left: 4,
                                                ),
                                                child: Icon(
                                                  Icons.push_pin_outlined,
                                                  size: 12,
                                                  color: muted,
                                                ),
                                              ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  SizedBox(
                                    width: 44,
                                    height: 28,
                                    child: Align(
                                      alignment: Alignment.centerRight,
                                      child:
                                          _hoveredHistoryId == id ||
                                              _historyMenuId == id ||
                                              agent.runId == id
                                          ? SizedBox(
                                              width: 28,
                                              height: 28,
                                              child: _historyMenu(item),
                                            )
                                          : Text(
                                              taskDateLabel(
                                                item['createdAt'] as String?,
                                              ),
                                              key: ValueKey('history-date-$id'),
                                              textAlign: TextAlign.right,
                                              style: const TextStyle(
                                                color: muted,
                                                fontSize: 10,
                                              ),
                                            ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(17, 12, 14, 14),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: const Color(0xFFE5E9E6),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: const Icon(
                  Icons.hub_outlined,
                  size: 17,
                  color: Color(0xFF52675A),
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      tr('我的工作空间'),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    const SizedBox(height: 3),
                    Tooltip(
                      message: agent.modelConnectionDetail,
                      child: InkWell(
                        onTap: agent.connected && !agent.busy
                            ? agent.refreshModelConnection
                            : null,
                        child: Row(
                          children: [
                            Icon(
                              Icons.circle,
                              size: 5,
                              color: agent.modelConnectionVerified
                                  ? const Color(0xFF779783)
                                  : agent.modelApiState == 'failed'
                                  ? const Color(0xFFBA4138)
                                  : const Color(0xFFC89863),
                            ),
                            const SizedBox(width: 5),
                            Flexible(
                              child: Text(
                                tr(agent.modelConnectionLabel),
                                key: const Key('model-connection-status'),
                                style: const TextStyle(
                                  fontSize: 10,
                                  color: muted,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                tooltip: '模型服务',
                onPressed: agent.busy ? null : _settings,
                icon: const Icon(Icons.settings_outlined, size: 18),
              ),
            ],
          ),
        ),
      ],
    ),
  );

  Widget _header(bool sidebar) => SizedBox(
    height: 64,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20),
      child: Row(
        children: [
          if (!sidebar && !agent.exhibition) ...[
            IconButton(
              tooltip: MediaQuery.sizeOf(context).width < 880 ? '任务记录' : '展开侧栏',
              onPressed: MediaQuery.sizeOf(context).width < 880
                  ? (agent.busy ? null : _showHistory)
                  : () => setState(() => _sidebarOpen = true),
              icon: const Icon(Icons.space_dashboard_outlined, size: 19),
            ),
            const SizedBox(width: 4),
          ],
          if (agent.run != null &&
              MediaQuery.sizeOf(context).width > 1220 &&
              !agent.exhibition)
            Flexible(
              child: Text(
                agent.run!['team'] is Map
                    ? '${agent.run!['team']['name']} · ${(agent.run!['team']['members'] as List).length + 1} 位成员'
                    : agent.run!['question'] as String? ?? '文件助手',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 13, color: Color(0xFF626262)),
              ),
            ),
          Expanded(
            flex: 4,
            child: WorkspaceControls(
              agent,
              onSession: _session,
              settings: _settings,
              center: _showCenter,
            ),
          ),
        ],
      ),
    ),
  );

  Widget _taskWorkspace() => Align(
    alignment: Alignment.topCenter,
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth:
            agent.run?['team'] is Map ||
                [...agent.turns, if (agent.run != null) agent.run!].any((turn) {
                  final stage = turn['htmlGeneration'];
                  return stage is Map &&
                      stage['pages'] is List &&
                      (stage['pages'] as List).length > 1;
                })
            ? double.infinity
            : 920,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          children: [
            Expanded(child: _runContent()),
            const SizedBox(height: 8),
            _composer(),
            _footnote(),
          ],
        ),
      ),
    ),
  );

  Widget _footnote() => agent.exhibition
      ? const SizedBox(height: 10)
      : Padding(
          padding: const EdgeInsets.only(top: 11, bottom: 14),
          child: Text(
            tr('内容由 AI 生成，请核实重要信息'),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 10, color: Color(0xFFB4B4B4)),
          ),
        );

  Widget _message(String text, bool isError) => Container(
    width: double.infinity,
    color: isError ? const Color(0xFFFFF0ED) : const Color(0xFFEDF8F3),
    padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 10),
    child: Row(
      children: [
        Icon(
          isError ? Icons.info_outline : Icons.check_circle_outline,
          size: 18,
          color: isError ? Colors.deepOrange : Colors.teal,
        ),
        const SizedBox(width: 9),
        Expanded(child: Text(text, style: const TextStyle(fontSize: 12))),
        if (!agent.connected)
          TextButton(onPressed: agent.connect, child: Text(tr('重新连接'))),
        IconButton(
          tooltip: '收起提示',
          onPressed: () {
            agent.error = '';
            agent.notice = '';
            agent.update();
          },
          icon: const Icon(Icons.close, size: 16),
        ),
      ],
    ),
  );
  static const _categories = [
    (Icons.edit_note_rounded, '文档处理', '对比这些文档，整理主要差异和风险，并生成一份 Word 报告。'),
    (Icons.bar_chart_rounded, '数据分析', '分析这些表格中的关键数据、变化趋势和异常，整理结论。'),
    (Icons.code_rounded, '代码研究', '这是一个什么工程？请分析它的功能、技术栈和目录结构。'),
    (Icons.summarize_outlined, '内容总结', '总结这些资料的关键内容，提炼结论和待办事项。'),
    (Icons.note_add_outlined, '生成报告', '根据这些资料生成一份结构清晰、包含结论和建议的 Word 报告。'),
  ];
  static const _suggestions = [
    [
      ('对比两份合同，找出差异与风险', '请对比这两份合同，逐项列出差异、风险和修改建议。', false),
      ('提取文档中的关键信息', '请提取这些文档中的关键条款、金额、日期和责任方，并注明来源。', false),
      ('润色文档并生成新副本', '请润色这份文档，保留原意，改善表达，并生成一份 Word 新副本。', false),
    ],
    [
      ('分析表格中的趋势与异常', '请分析这些表格中的关键指标、变化趋势和异常数据，并注明分析依据。', false),
      ('汇总多份表格的关键指标', '请汇总这些表格的关键指标，说明统计口径和缺失数据，并生成汇总表。', false),
      ('经营与资金分析', '分析三家公司的经营与资金情况，指出异常并给我一份报告。', true),
    ],
    [
      ('这个工程用了哪些技术栈？', '这是一个什么工程？请分析它的功能、技术栈和目录结构。', false),
      ('梳理项目入口与核心模块', '请读取项目说明、依赖清单和入口代码，梳理启动流程与核心模块。', false),
      ('查找某项功能的实现位置', '请根据项目代码定位主要功能的实现文件，说明调用关系并引用实际读取的代码。', false),
    ],
    [
      ('总结资料中的关键结论', '请总结这些资料的关键内容，提炼主要结论，并注明来源。', false),
      ('从会议记录中提取待办', '请从会议记录中提取决议、待办事项、负责人和截止时间，未提供的信息请标明。', false),
      ('归纳多份资料的共识与分歧', '请归纳这些资料的共同观点、主要分歧和待确认的问题，并注明来源。', false),
    ],
    [
      ('把这些资料整理成一份报告', '根据这些资料生成一份结构清晰、包含结论和建议的 Word 报告。', false),
      ('整理本周进展与下周计划', '请根据这些资料整理本周完成事项、当前问题和下周计划，并生成周报 Word 文档。', false),
      ('生成项目分析报告', '请结合项目说明和实际代码，整理功能、技术栈、目录结构与待确认问题，生成项目分析 Word 报告。', false),
    ],
  ];

  void _fillPrompt(String text) {
    prompt.text = text;
    promptFocus.requestFocus();
  }

  Widget _welcome() => LayoutBuilder(
    builder: (context, constraints) {
      final compact = constraints.maxWidth < 650 || constraints.maxHeight < 650;
      return Column(
        children: [
          Expanded(
            child: ListView(
              padding: EdgeInsets.fromLTRB(24, compact ? 28 : 72, 24, 66),
              children: [
                Center(
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 800),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text(
                          agent.groupChat
                              ? agent.team['name'] as String
                              : agent.persona?['name'] ?? tr('TECNO Buddy，我帮你'),
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: compact ? 27 : 32,
                            height: 1.4,
                            fontWeight: FontWeight.w600,
                            letterSpacing: -1.1,
                          ),
                        ),
                        SizedBox(height: compact ? 30 : 42),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            for (var i = 0; i < _categories.length; i++)
                              _categoryChip(i),
                          ],
                        ),
                        const SizedBox(height: 14),
                        _composer(home: true),
                        SizedBox(height: compact ? 25 : 38),
                        Padding(
                          padding: const EdgeInsets.only(left: 2, bottom: 12),
                          child: Text(
                            tr('试试这样开始'),
                            style: const TextStyle(fontSize: 11, color: muted),
                          ),
                        ),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (agent.uiLanguage != 'zh')
                              _suggestion(
                                tr(starterKeys[_category]),
                                tr(starterKeys[_category]),
                              )
                            else
                              for (final suggestion in _suggestions[_category])
                                _suggestion(
                                  suggestion.$1,
                                  suggestion.$2,
                                  sample: suggestion.$3,
                                ),
                          ],
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
          _footnote(),
        ],
      );
    },
  );

  Widget _categoryChip(int index) {
    final item = _categories[index];
    final selected = _category == index;
    return Material(
      color: selected ? ink : const Color(0xFFFAFAFA),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: BorderSide(color: selected ? ink : line),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(20),
        onTap: () {
          setState(() => _category = index);
          _fillPrompt(
            agent.uiLanguage == 'zh' ? item.$3 : tr(starterKeys[index]),
          );
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                item.$1,
                size: 15,
                color: selected ? Colors.white : const Color(0xFF656565),
              ),
              const SizedBox(width: 6),
              Text(
                tr(item.$2),
                style: TextStyle(
                  fontSize: 12,
                  color: selected ? Colors.white : ink,
                  fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _suggestion(String label, String text, {bool sample = false}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 9),
        child: Material(
          color: Colors.white,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(22),
            side: const BorderSide(color: line),
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(22),
            onTap: () {
              if (sample) agent.useSample();
              _fillPrompt(text);
            },
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 15, vertical: 10),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(label, style: const TextStyle(fontSize: 12)),
                  ),
                  const SizedBox(width: 12),
                  const Icon(Icons.north_east_rounded, size: 13),
                ],
              ),
            ),
          ),
        ),
      );

  String _attachmentLabel(String path) {
    final meta = agent.inspections[path] as Json;
    final size = meta['size'] as num?;
    final seconds = meta['duration'] as num?;
    return [
      if (seconds != null)
        '${meta["width"]} × ${meta["height"]} · ${seconds.toStringAsFixed(1)} 秒',
      if (size != null)
        size >= 1048576
            ? '${(size / 1048576).toStringAsFixed(1)} MB'
            : '${(size / 1024).toStringAsFixed(1)} KB',
      tr(meta['state']),
      if (meta['state'] == '失败') tr('重试'),
    ].join(' · ');
  }

  Widget _posterSettings() {
    final textImage = agent.textImageMode;
    final models = agent.posterModels;
    if (models.isEmpty) {
      return Text(
        tr(textImage ? '未检测到本机生图模型，请安装后重启应用' : '未检测到海报模型，可取消勾选产品海报'),
        style: TextStyle(fontSize: 12, color: muted),
      );
    }
    final selected = agent.mediaOptions['posterModel'] ?? 'auto';
    final available = models.any((model) => model['id'] == selected);
    final actual = selected == 'auto' ? models.first['id'] : selected;
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          tr(textImage ? '文生图' : '普通海报背景'),
          style: const TextStyle(fontSize: 12, color: muted),
        ),
        DropdownButton<String>(
          key: const Key('poster-model'),
          isDense: true,
          value: selected,
          style: const TextStyle(fontSize: 12, color: ink),
          items: [
            DropdownMenuItem(
              value: 'auto',
              child: Text(
                textImage
                    ? tr('按画面自动选模型')
                    : '${tr("自动")} · ${models.first['name']}',
              ),
            ),
            if (selected != 'auto' && !available)
              DropdownMenuItem(
                value: selected,
                enabled: false,
                child: Text(tr('模型不可用，请重选')),
              ),
            for (final model in models)
              DropdownMenuItem(value: model['id'], child: Text(model['name'])),
          ],
          onChanged: agent.busy
              ? null
              : (id) {
                  if (id == null) return;
                  agent.mediaOptions['posterModel'] = id;
                  agent.update();
                },
        ),
        if (textImage)
          Tooltip(
            message: tr(
              agent.imagePlanner != null
                  ? '本机 Qwen4 优化画面描述，复杂海报独立排版。关闭后直接使用原文。'
                  : '未配置本机 Qwen4，使用本地规则识别海报。关闭后直接使用原文。',
            ),
            child: FilterChip(
              key: const Key('optimize-image-prompt'),
              label: Text(tr('智能优化'), style: const TextStyle(fontSize: 12)),
              visualDensity: VisualDensity.compact,
              selected: agent.mediaOptions['optimizePrompt'] != false,
              onSelected: agent.busy
                  ? null
                  : (value) {
                      agent.mediaOptions['optimizePrompt'] = value;
                      agent.update();
                    },
            ),
          ),
        if (textImage)
          DropdownButton<String>(
            key: const Key('image-aspect-ratio'),
            isDense: true,
            value: agent.mediaOptions['aspectRatio'] ?? '3:4',
            items: [
              for (final entry in const {
                '3:4': '竖图',
                '1:1': '方图',
                '4:3': '横图',
              }.entries)
                DropdownMenuItem(
                  value: entry.key,
                  child: Text('${tr(entry.value)} ${entry.key}'),
                ),
            ],
            onChanged: agent.busy
                ? null
                : (ratio) {
                    agent.mediaOptions['aspectRatio'] = ratio;
                    agent.update();
                  },
          ),
        if (actual != 'qwen')
          Tooltip(
            message: tr(
              textImage
                  ? '提高图片分辨率，生成时间会更长'
                  : '提高普通海报背景或重绘主图的分辨率，海报按 1080 × 1440 排版。',
            ),
            child: FilterChip(
              label: Text(
                tr(textImage ? '高清' : '高清背景'),
                style: const TextStyle(fontSize: 12),
              ),
              visualDensity: VisualDensity.compact,
              selected: agent.mediaOptions['posterDetail'] == true,
              onSelected: agent.busy
                  ? null
                  : (value) {
                      agent.mediaOptions['posterDetail'] = value;
                      agent.update();
                    },
            ),
          ),
      ],
    );
  }

  Future<bool> _pickRegion() async {
    final id = agent.runId;
    final input = agent.selectedFiles.single;
    final original = agent.mediaOptions['fromOriginal'] == true;
    try {
      String path = input;
      if (agent.hasPreviousPhoto) {
        final file = (agent.run!['deliverables'] as List).firstWhere(
          (f) =>
              f['name'] == (original ? '原图.png' : '创意主图.png') &&
              f['imported'] != true,
        );
        final result = await agent.artifact({
          'action': 'preview',
          'runId': id,
          'fileId': file['id'],
        });
        path = result['image'] as String;
      }
      if (!mounted) return false;
      final box = await showDialog<List<double>>(
        context: context,
        builder: (_) => PhotoRegionDialog(path: path, tr: tr),
      );
      if (!mounted ||
          box == null ||
          agent.busy ||
          agent.runId != id ||
          agent.selectedFiles.firstOrNull != input ||
          original != (agent.mediaOptions['fromOriginal'] == true))
        return false;
      agent.mediaOptions['region'] = box;
      agent.update();
      return true;
    } catch (e) {
      if (mounted) {
        agent.error = e.toString();
        agent.update();
      }
      return false;
    }
  }

  Widget _mediaControls() => Padding(
    padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
    child: Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextButton.icon(
          onPressed: agent.busy ? null : chooseFiles,
          icon: const Icon(Icons.perm_media_outlined, size: 18),
          label: Text(
            tr(
              agent.cloudMediaMode
                  ? (agent.selectedFiles.isEmpty ? '添加参考图或视频' : '更换素材')
                  : agent.selectedFiles.isEmpty
                  ? '添加图片或视频'
                  : '更换素材',
            ),
          ),
        ),
        if (agent.textImageMode || agent.hasMediaReferences) ...[
          ChoiceChip(
            label: Text(tr('本机生图')),
            selected: !agent.cloudMediaMode,
            onSelected: agent.busy
                ? null
                : (_) {
                    agent.mediaOptions.remove('cloud');
                    agent.update();
                  },
          ),
          ChoiceChip(
            key: const Key('use-cloud-image'),
            label: Text(tr('云端生图')),
            selected: agent.cloudMediaMode,
            onSelected: agent.busy
                ? null
                : (_) async {
                    if (agent.cloudImage == null) await _settings();
                    if (!mounted || agent.busy || agent.cloudImage == null)
                      return;
                    if (agent.inferenceRoute == 'edge') {
                      agent.error = '当前为全端侧，请先在顶部切换到全云端或智能混合';
                    } else {
                      agent.error = '';
                      agent.mediaOptions['cloud'] = true;
                      agent.mediaOptions.remove('editMode');
                      agent.mediaOptions.remove('region');
                    }
                    agent.update();
                  },
          ),
        ],
        if (!agent.cloudMediaMode &&
            agent.mediaModel != null &&
            (!agent.textImageMode ||
                agent.mediaOptions['optimizePrompt'] != false) &&
            (!agent.hasVideo ||
                agent.studioMode ||
                agent.mediaOptions['poster'] == true))
          FilterChip(
            key: const Key('compare-images'),
            label: Text(tr('两版择优')),
            tooltip: tr('最多生成两版，核对后保留一版，耗时更长'),
            selected: agent.mediaOptions['compare'] == true,
            onSelected: agent.busy
                ? null
                : (value) {
                    agent.mediaOptions['compare'] = value;
                    agent.update();
                  },
          ),
        if (agent.selectedFiles.isNotEmpty)
          TextButton.icon(
            key: const Key('switch-text-image'),
            onPressed: agent.busy ? null : agent.useTextImage,
            icon: const Icon(Icons.text_fields, size: 17),
            label: Text(tr('切换到文生图')),
          ),
        if (agent.cloudMediaMode) ...[
          DropdownButton<String>(
            isDense: true,
            value: agent.mediaOptions['size'] ?? 'auto',
            items: [
              for (final entry in const {
                'auto': '自动尺寸',
                '1024x1024': '方形 1:1',
                '1536x1024': '横向 3:2',
                '1024x1536': '竖向 2:3',
              }.entries)
                DropdownMenuItem(
                  value: entry.key,
                  child: Text(tr(entry.value)),
                ),
            ],
            onChanged: agent.busy
                ? null
                : (size) {
                    agent.mediaOptions['size'] = size;
                    agent.update();
                  },
          ),
          if (agent.hasMediaReferences && agent.hasCloudArtwork)
            FilterChip(
              label: Text(agent.hasVideoReference ? '从原视频重新选帧' : '从原图修改'),
              selected: agent.mediaOptions['fromOriginal'] == true,
              onSelected: agent.busy
                  ? null
                  : (v) {
                      agent.mediaOptions['fromOriginal'] = v;
                      agent.update();
                    },
            ),
          if (agent.hasVideoReference && !agent.usePreviousImage(''))
            const Text('本机选帧，确认后仅上传关键帧和描述', style: TextStyle(fontSize: 12)),
          const Text('由云端服务商计费', style: TextStyle(fontSize: 11, color: muted)),
        ] else ...[
          if (agent.selectedFiles.isNotEmpty)
            DropdownButton<String>(
              key: const Key('media-edit-mode'),
              isDense: true,
              value: agent.mediaEditMode,
              items: [
                if (agent.selectedFiles.length == 1)
                  DropdownMenuItem(value: 'auto', child: Text(tr('智能创作'))),
                if (agent.selectedFiles.length == 1)
                  DropdownMenuItem(value: 'product', child: Text(tr('产品保真'))),
                DropdownMenuItem(value: 'studio', child: Text(tr('商业精修'))),
                if (agent.photoMode)
                  DropdownMenuItem(value: 'region', child: Text(tr('局部修改'))),
                if (agent.selectedFiles.length == 1)
                  DropdownMenuItem(value: 'free', child: Text(tr('自由创作'))),
              ],
              onChanged: agent.busy
                  ? null
                  : (value) {
                      agent.mediaOptions['editMode'] = value;
                      agent.mediaOptions.remove('region');
                      agent.update();
                    },
            ),
          if (agent.studioMode && agent.selectedFiles.isNotEmpty) ...[
            DropdownButton<String>(
              key: const Key('studio-model'),
              value: agent.studioModel,
              isDense: true,
              hint: Text(tr('未检测到精修模型')),
              items: [
                for (final model in agent.studioModels)
                  DropdownMenuItem<String>(
                    value: model['id'],
                    child: Text(model['name']),
                  ),
              ],
              onChanged: agent.busy
                  ? null
                  : (value) {
                      agent.mediaOptions['studioModel'] = value;
                      agent.update();
                    },
            ),
            for (final entry in {
              'posterDetail': '高清重绘',
              if (agent.hasVideo) 'clip': '自动剪辑',
            }.entries)
              FilterChip(
                label: Text(
                  tr(entry.value),
                  style: const TextStyle(fontSize: 12),
                ),
                visualDensity: VisualDensity.compact,
                selected: agent.mediaOptions[entry.key] == true,
                onSelected: agent.busy
                    ? null
                    : (enabled) {
                        agent.mediaOptions[entry.key] = enabled;
                        agent.update();
                      },
              ),
            Text(
              tr('主图重绘后核对细节，其他视角使用实拍'),
              style: const TextStyle(fontSize: 11, color: muted),
            ),
          ] else if (agent.photoMode) ...[
            Text(
              tr('图生图'),
              style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            if (agent.hasPreviousPhoto)
              DropdownButton<bool>(
                key: const Key('photo-reference'),
                isDense: true,
                value: agent.mediaOptions['fromOriginal'] == true,
                items: [
                  DropdownMenuItem(value: false, child: Text(tr('基于上一轮成图'))),
                  DropdownMenuItem(value: true, child: Text(tr('基于上传原图'))),
                ],
                onChanged: agent.busy
                    ? null
                    : (value) {
                        agent.mediaOptions['fromOriginal'] = value == true;
                        agent.mediaOptions.remove('region');
                        agent.update();
                      },
              ),
            if (agent.mediaEditMode == 'region')
              TextButton.icon(
                key: const Key('photo-select-region'),
                onPressed: agent.busy ? null : _pickRegion,
                icon: const Icon(Icons.crop_free, size: 17),
                label: Text(
                  tr(
                    agent.mediaOptions['region'] == null
                        ? '框选修改范围'
                        : '已框选 · 重选',
                  ),
                ),
              ),
            FilterChip(
              label: Text(tr('高清重绘'), style: const TextStyle(fontSize: 12)),
              visualDensity: VisualDensity.compact,
              selected: agent.mediaOptions['posterDetail'] == true,
              onSelected: agent.busy
                  ? null
                  : (value) {
                      agent.mediaOptions['posterDetail'] = value;
                      agent.update();
                    },
            ),
            Text(
              tr(switch (agent.mediaEditMode) {
                'auto' => '自动选择保真、精修或重绘，框选请用局部修改',
                'product' => '默认保留主体，要求人物手持时重绘场景',
                'region' => '仅修改选区，框外保持不变',
                _ => '整图重绘，产品细节可能改变',
              }),
              style: const TextStyle(fontSize: 11, color: muted),
            ),
          ] else if (agent.textImageMode)
            _posterSettings()
          else ...[
            Text(
              tr('画面分析与文案'),
              style: const TextStyle(fontSize: 12, color: muted),
            ),
            for (final option in const {
              'cover': '智能封面',
              'poster': '产品海报',
              'clip': '自动剪辑',
            }.entries)
              FilterChip(
                label: Text(
                  tr(option.value),
                  style: const TextStyle(fontSize: 12),
                ),
                visualDensity: VisualDensity.compact,
                selected: agent.mediaOptions[option.key] == true,
                onSelected: agent.busy
                    ? null
                    : (enabled) {
                        agent.mediaOptions[option.key] = enabled;
                        agent.update();
                      },
              ),
            if (agent.mediaOptions['poster'] == true) _posterSettings(),
            if (agent.mediaOptions['poster'] == true ||
                agent.mediaOptions['cover'] == true)
              Text(
                tr(switch (agent.mediaEditMode) {
                  'auto' => '自动选择实拍合成、精修或重绘，并核对成图',
                  'product' => '多角度使用实拍帧，要求人物手持时重绘并核对',
                  _ => '改画风或背景时使用 FLUX.2 Klein 重绘主图',
                }),
                style: const TextStyle(fontSize: 11, color: muted),
              ),
          ],
          if (agent.hasVideo && agent.mediaOptions['clip'] == true) ...[
            FilterChip(
              key: const Key('video-subtitles'),
              label: Text(tr('自动字幕'), style: const TextStyle(fontSize: 12)),
              tooltip: tr('在本机识别口播，添加字幕并导出 SRT'),
              visualDensity: VisualDensity.compact,
              selected: agent.mediaOptions['subtitles'] != false,
              onSelected: agent.busy
                  ? null
                  : (enabled) {
                      agent.mediaOptions['subtitles'] = enabled;
                      agent.update();
                    },
            ),
            DropdownButton<int>(
              value: agent.mediaOptions['seconds'] ?? 15,
              isDense: true,
              items: [
                for (final s in [6, 10, 15, 30, 60])
                  DropdownMenuItem(
                    value: s,
                    child: Text(
                      '$s ${tr("秒")}',
                      style: const TextStyle(fontSize: 12),
                    ),
                  ),
              ],
              onChanged: agent.busy
                  ? null
                  : (value) {
                      if (value != null) agent.mediaOptions['seconds'] = value;
                      agent.update();
                    },
            ),
          ],
        ],
      ],
    ),
  );

  String _attachmentName(String path) {
    final name = path.split(RegExp(r'[/\\]')).last;
    if (!agent.cloudMediaMode || agent.selectedFiles.length < 2) return name;
    return '图 ${agent.selectedFiles.indexOf(path) + 1} · $name';
  }

  Widget _composer({bool home = false}) => Container(
    decoration: BoxDecoration(
      color: const Color(0xFFF6F6F6),
      borderRadius: BorderRadius.circular(22),
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (agent.persona != null ||
            agent.useStatistics ||
            agent.useMcp ||
            agent.useFolder)
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 12, 0),
            child: Wrap(
              spacing: 10,
              children: [
                if (agent.persona != null)
                  TextButton.icon(
                    onPressed: agent.busy ? null : _showCenter,
                    icon: const Icon(Icons.person_outline, size: 16),
                    label: Text(agent.persona!['name']),
                  ),
                if (agent.useStatistics || agent.useMcp || agent.useFolder)
                  TextButton.icon(
                    onPressed: agent.busy ? null : _showTools,
                    icon: const Icon(Icons.extension_outlined, size: 16),
                    label: Text(
                      [
                        if (agent.useFolder) '本地知识库',
                        if (agent.useMcp) 'MCP',
                        if (agent.useStatistics) tr('本机数据统计'),
                      ].join(' · '),
                    ),
                  ),
              ],
            ),
          ),
        if (agent.mediaMode) _mediaControls(),
        if (agent.groupChat)
          TeamControls(
            agent: agent,
            onMention: (name) {
              final text = prompt.text;
              final offset = prompt.selection.isValid
                  ? prompt.selection.extentOffset
                  : text.length;
              final before = text.substring(0, offset);
              final after = text.substring(offset);
              final separator =
                  before.isNotEmpty && !RegExp(r'\s$').hasMatch(before)
                  ? ' '
                  : '';
              final insertion = '$separator@$name ';
              prompt.value = TextEditingValue(
                text: '$before$insertion$after',
                selection: TextSelection.collapsed(
                  offset: offset + insertion.length,
                ),
              );
              promptFocus.requestFocus();
            },
          ),
        Container(
          decoration: BoxDecoration(
            color: Colors.white,
            borderRadius: BorderRadius.circular(22),
            border: Border.all(color: const Color(0xFFE2E2E2)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: .025),
                blurRadius: 20,
                offset: const Offset(0, 8),
              ),
            ],
          ),
          padding: const EdgeInsets.fromLTRB(17, 9, 13, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (agent.sourceMode == 'files' && agent.pendingFiles.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 5),
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 72),
                    child: SingleChildScrollView(
                      child: Wrap(
                        spacing: 6,
                        runSpacing: 4,
                        children: agent.pendingFiles
                            .map(
                              (path) => Tooltip(
                                message:
                                    agent.inspections[path]?['error'] ?? path,
                                child: InputChip(
                                  onPressed:
                                      agent.inspections[path]?['state'] == '失败'
                                      ? () => agent.inspectFile(path)
                                      : null,
                                  label: ConstrainedBox(
                                    constraints: const BoxConstraints(
                                      maxWidth: 240,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Text(
                                          _attachmentName(path),
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 11),
                                        ),
                                        if (agent.inspections[path] != null)
                                          Text(
                                            _attachmentLabel(path),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: const TextStyle(
                                              fontSize: 10,
                                            ),
                                          ),
                                      ],
                                    ),
                                  ),
                                  avatar: Icon(
                                    agent.inspections[path]?['state'] == '失败'
                                        ? Icons.refresh
                                        : Icons.insert_drive_file_outlined,
                                    size: 15,
                                  ),
                                  deleteIcon: const Icon(Icons.close, size: 14),
                                  onDeleted: agent.busy
                                      ? null
                                      : () => agent.removeFile(path),
                                ),
                              ),
                            )
                            .toList(),
                      ),
                    ),
                  ),
                ),
              Focus(
                onKeyEvent: _onPromptKey,
                canRequestFocus: false,
                child: TextField(
                  key: const Key('message-input'),
                  controller: prompt,
                  focusNode: promptFocus,
                  keyboardType: TextInputType.multiline,
                  enabled: true,
                  minLines: home ? 3 : 1,
                  maxLines: home ? 5 : 3,
                  style: const TextStyle(fontSize: 14, height: 1.8),
                  decoration: InputDecoration(
                    hintText: agent.cloudMediaMode && agent.hasVideoReference
                        ? (agent.usePreviousImage('')
                              ? '描述如何修改上轮成图…'
                              : '例如，用视频中的手机制作一张简洁的产品海报…')
                        : agent.cloudMediaMode && agent.selectedFiles.length > 1
                        ? (agent.usePreviousImage('')
                              ? '描述如何修改上轮成图…'
                              : '例如，保留图 1 的产品外观，使用图 2 的背景和光影…')
                        : agent.studioMode
                        ? tr('描述产品和光影风格，需要多角度展示请注明…')
                        : agent.photoMode
                        ? tr(switch (agent.mediaEditMode) {
                            'product' => '描述背景和光影，例如浅蓝色摄影棚、柔和侧光…',
                            'region' => '描述选区内的修改，例如把滚轮改成蓝色…',
                            _ => '描述要修改的地方，例如把背景换成浅蓝色，保留主体…',
                          })
                        : agent.textImageMode
                        ? tr('直接描述想生成的图片，或添加图片、视频进行创作…')
                        : agent.mediaMode
                        ? tr('描述创作风格或重点，留空则自动分析视频…')
                        : agent.groupChat
                        ? tr('向专家团提问，或 @成员名 单独交流…')
                        : home
                        ? tr('今天帮你做些什么？添加文件，或直接说说你的想法…')
                        : tr('继续提问，或告诉我需要怎样修改…'),
                    filled: false,
                    border: InputBorder.none,
                    enabledBorder: InputBorder.none,
                    focusedBorder: InputBorder.none,
                    contentPadding: const EdgeInsets.symmetric(vertical: 8),
                  ),
                ),
              ),
              const SizedBox(height: 7),
              Row(
                children: [
                  Expanded(
                    child: Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: agent.busy ? null : _settings,
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              agent.mode == 'local' || agent.usesLocalModel
                                  ? Icons.computer_outlined
                                  : Icons.language_rounded,
                              size: 14,
                            ),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                agent.cloudMediaMode
                                    ? '云端生图 · ${agent.cloudImage?['model'] ?? '请配置生图模型'}'
                                    : agent.photoMode && !agent.studioMode
                                    ? tr('仅本机 · FLUX.2 Klein 4B')
                                    : agent.mediaMode &&
                                          agent.selectedFiles.isEmpty
                                    ? tr('仅本机处理')
                                    : agent.mediaMode
                                    ? '仅本机 · ${agent.mediaModel?['model'] ?? '请配置 Qwen4'}'
                                    : agent.uiLanguage == 'zh'
                                    ? agent.connectionLabel
                                    : '${tr(routes[agent.inferenceRoute]!)} · ${agent.taskConfig['model'] ?? ''}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11),
                              ),
                            ),
                            const SizedBox(width: 3),
                            const Icon(
                              Icons.keyboard_arrow_down_rounded,
                              size: 14,
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 7),
                  if (agent.busy)
                    IconButton.filled(
                      tooltip: tr('停止任务'),
                      onPressed: agent.cancel,
                      style: IconButton.styleFrom(
                        backgroundColor: ink,
                        foregroundColor: Colors.white,
                        minimumSize: const Size(34, 34),
                      ),
                      icon: const Icon(Icons.stop_rounded, size: 18),
                    )
                  else
                    ValueListenableBuilder<TextEditingValue>(
                      valueListenable: prompt,
                      builder: (context, value, _) => IconButton.filled(
                        key: const Key('send-message'),
                        tooltip: agent.run == null
                            ? '发送（Enter）· Shift+Enter 换行'
                            : '发送追问（Enter）· Shift+Enter 换行',
                        onPressed:
                            agent.connected &&
                                (value.text.trim().isNotEmpty ||
                                    agent.mediaMode &&
                                        !agent.cloudMediaMode &&
                                        !agent.hasPhotoReferences &&
                                        !agent.studioMode &&
                                        agent.selectedFiles.isNotEmpty)
                            ? submit
                            : null,
                        style: IconButton.styleFrom(
                          backgroundColor: ink,
                          foregroundColor: Colors.white,
                          disabledBackgroundColor: const Color(0xFFD8D8D8),
                          disabledForegroundColor: Colors.white,
                          minimumSize: const Size(34, 34),
                        ),
                        icon: const Icon(Icons.arrow_upward_rounded, size: 20),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(13, 2, 13, 4),
          child: Row(
            children: [
              PopupMenuButton<String>(
                key: const Key('add-materials'),
                tooltip: '资料选项',
                enabled: !agent.busy,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 145),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    height: 36,
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    value: 'files',
                    child: Text(tr('添加文件')),
                  ),
                  if (!agent.mediaMode)
                    PopupMenuItem(
                      height: 36,
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      value: 'directory',
                      child: Text(tr('添加文件夹')),
                    ),
                ],
                onSelected: (value) {
                  if (value == 'files') {
                    chooseFiles();
                  } else if (value == 'directory') {
                    chooseDirectory();
                  }
                },
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 8,
                    vertical: 10,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        Icons.add_rounded,
                        size: 17,
                        color: agent.busy ? muted : ink,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        tr('添加'),
                        style: TextStyle(
                          fontSize: 11,
                          color: agent.busy ? muted : ink,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              Expanded(
                child: Text(
                  agent.sourceMode == 'files' && agent.pendingFiles.isNotEmpty
                      ? '${agent.pendingFiles.length} 个附件'
                      : agent.sourceMode == 'directory' &&
                            agent.workspace.isNotEmpty
                      ? agent.workspace.split(RegExp(r'[/\\]')).last
                      : agent.run != null
                      ? tr('复用本轮资料')
                      : '',
                  maxLines: 1,
                  textAlign: TextAlign.right,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 10, color: muted),
                ),
              ),
              const SizedBox(width: 8),
            ],
          ),
        ),
      ],
    ),
  );

  String _generationLabel() {
    if (agent.recognizingImages) return '图片 OCR 进行中';
    final metrics = agent.generationSpeed;
    if (agent.run?['team'] is Map) {
      final tokens = (metrics?['completionTokens'] as num? ?? 0).toInt();
      final count = tokens > 0
          ? '${metrics?['source'] == 'estimated' ? '≈ ' : ''}$tokens tokens'
          : '等待首个 token';
      final rate = metrics?['tokensPerSecond'];
      final phase = rate is num
          ? '${metrics?['speedEstimated'] == true ? '≈ ' : ''}${rate.toStringAsFixed(1)} tokens/s'
          : tokens > 0
          ? (metrics?['queuedRequests'] ?? 0) ==
                        (metrics?['activeRequests'] ?? 0) &&
                    (metrics?['activeRequests'] as num? ?? 0) > 0
                ? '排队中'
                : '等待生成'
          : '';
      return phase.isEmpty ? count : '$count · $phase';
    }
    return metrics?['tokensPerSecond'] is num
        ? '${metrics?['source'] == 'estimated' ? '≈ ' : ''}${(metrics!['tokensPerSecond'] as num).toStringAsFixed(1)} tokens/s'
        : '-- tokens/s';
  }

  Widget _documentProgress(Map progress) {
    final completed = progress['completed'] as int;
    final total = progress['total'] as int;
    final seconds = progress['remainingSeconds'] as int?;
    final estimate = seconds == null
        ? ''
        : seconds >= 60
        ? ' · 本阶段预计还需 ${seconds ~/ 60} 分 ${seconds % 60} 秒'
        : ' · 本阶段预计还需 $seconds 秒';
    return Padding(
      key: const Key('document-progress'),
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            completed == total
                ? '资料分析 $completed/$total 批 · 正在汇总结论'
                : '资料分析 · 已完成 $completed/$total 批$estimate',
            style: const TextStyle(fontSize: 12),
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(value: completed / total),
        ],
      ),
    );
  }

  Widget _ocrProgress() {
    final progress = agent.ocrProgress!;
    final total = (progress['total'] as num).toInt();
    final completed = (progress['completed'] as num? ?? 0).toInt();
    final failed = (progress['failed'] as num? ?? 0).toInt();
    final current = progress['current'] as String? ?? '';
    final active = (progress['active'] as List? ?? []).length;
    final generation = progress['generation'] as Map?;
    final phase = switch (progress['phase']) {
      'queued' => '模型排队中',
      'requesting' => '正在发送图片',
      'waiting' => '等待识别输出',
      'streaming' => '正在识别',
      'completed' => '识别结束',
      _ => '准备识别',
    };
    final tokens = (generation?['completionTokens'] as num? ?? 0).toInt();
    final rate = generation?['tokensPerSecond'];
    final detail = [
      phase,
      if (tokens > 0)
        '${generation?['source'] == 'estimated' ? '≈ ' : ''}$tokens tokens',
      if (rate is num) '${rate.toStringAsFixed(1)} tokens/s',
    ].join(' · ');
    return Padding(
      key: const Key('ocr-progress'),
      padding: const EdgeInsets.only(bottom: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '图片 OCR · 已识别 $completed/$total 张${failed > 0 ? ' · 失败 $failed 张' : ''}'
            '${agent.recognizingImages && active > 1 ? ' · 并发 $active 张' : ''}'
            '${!agent.busy && progress['phase'] != 'completed' ? ' · 已中断' : ''}',
            style: const TextStyle(fontSize: 12, color: muted),
          ),
          const SizedBox(height: 6),
          LinearProgressIndicator(
            value: ((completed + failed) / total).clamp(0.0, 1.0),
            minHeight: 3,
            color: const Color(0xFF96A69A),
            backgroundColor: line,
          ),
          if (agent.recognizingImages && current.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              '$current · $detail',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 11, color: muted),
            ),
          ],
        ],
      ),
    );
  }

  Widget _runContent() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      UsageSummary(agent: agent, turn: agent.run!, records: agent.traces),
      if (agent.run?['routing'] is Map)
        InferenceRoutingSummary(
          routing: Map<String, dynamic>.from(agent.run!['routing'] as Map),
        ),
      const SizedBox(height: 4),
      Row(
        children: [
          Expanded(
            child: Text(
              agent.run?['media']?['cloud'] == true
                  ? switch (agent.run?['media']?['kind']) {
                      'video' => '视频生图',
                      'image' => '云端改图',
                      _ => '云端文生图',
                    }
                  : agent.run!['template'] as String? ?? '正在准备任务',
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
          ),
          if (agent.run!['status'] == 'running' &&
              agent.run?['media']?['cloud'] != true &&
              (agent.run!['mode'] == 'rwkv' ||
                  agent.traces.any((trace) => trace['kind'] == 'model'))) ...[
            Tooltip(
              message: agent.run?['team'] is Map
                  ? '本轮各角色累计生成 token（含分工和重试），速度合计仅包含正在生成的请求。≈ 表示估算，收到实际用量后更新；排队和等待首个 token 时不虚构计数。'
                  : agent.generationSpeed?['source'] == 'estimated'
                  ? '接口暂未返回 token 数，此值为估算；收到实际用量后更新。'
                  : '最近一次模型请求的平均生成速度，不含排队和等待首个 token 的时间。',
              child: Text(
                _generationLabel(),
                key: const Key('generation-speed'),
                style: const TextStyle(fontSize: 11, color: muted),
              ),
            ),
            const SizedBox(width: 8),
          ],
          if (agent.busy) ...[
            const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 1.8,
                color: Color(0xFF96A69A),
              ),
            ),
            const SizedBox(width: 8),
          ],
          IconButton(
            tooltip: tr('交付物与工作区'),
            icon: const Icon(Icons.folder_copy_outlined, size: 18),
            onPressed: () {
              agent.closeWebPreview();
              setState(() {
                _mediaPreview = null;
                _deliveries = !_deliveries;
              });
            },
          ),
          if (agent.turns.isNotEmpty || agent.otherVersions.isNotEmpty)
            PopupMenuButton<String>(
              tooltip: tr('历史轮次'),
              icon: const Icon(Icons.history),
              onSelected: (id) {
                final ctx = anchors[id]?.currentContext;
                if (ctx == null &&
                    agent.otherVersions.any((v) => v['id'] == id)) {
                  agent.load(id);
                }
                if (ctx != null) {
                  _followingLatest = false;
                  Scrollable.ensureVisible(ctx);
                }
              },
              itemBuilder: (_) => [
                for (final v in agent.otherVersions)
                  PopupMenuItem(
                    value: v['id'] as String,
                    enabled: !agent.busy,
                    child: Text(
                      '${tr(v["id"] == agent.latestId ? "最新版本" : "历史版本")} · ${v["question"]}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                for (final (i, t) in [...agent.turns, agent.run!].indexed)
                  PopupMenuItem(
                    value: t['id'] as String,
                    child: Text(
                      'V${i + 1} · ${t['question']}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
            ),
          _tag(
            agent.run!['status'] == 'completed' &&
                    (agent.run!['coverage'] != null ||
                        (agent.run!['attachments'] as List? ?? []).isNotEmpty)
                ? tr('分析已完成')
                : statusLabel(agent.run!['status'] as String?),
            _statusColor(agent.run!['status'] as String?),
          ),
          IconButton(
            tooltip: '跳到最新内容',
            onPressed: () {
              _followingLatest = true;
              _queueFollowScroll();
            },
            icon: const Icon(Icons.vertical_align_bottom_rounded, size: 18),
          ),
        ],
      ),
      if ((agent.ocrProgress?['total'] as num? ?? 0) > 0) _ocrProgress(),
      if (agent.run?['status'] == 'running' &&
          agent.run?['batchProgress'] is Map &&
          agent.run?['htmlGeneration']?['status'] != 'running')
        _documentProgress(agent.run!['batchProgress'] as Map),
      const SizedBox(height: 10),
      Expanded(
        child: NotificationListener<ScrollMetricsNotification>(
          onNotification: (notification) {
            if (notification.depth == 0) _queueFollowScroll();
            return false;
          },
          child: NotificationListener<ScrollNotification>(
            onNotification: _onConversationScroll,
            child: SingleChildScrollView(
              controller: contentScroll,
              key: ValueKey(agent.runId),
              child: Column(
                children: [_conversation(), const SizedBox(height: 18)],
              ),
            ),
          ),
        ),
      ),
    ],
  );

  Future<void> _saveAnswer(String answer) async {
    final file = await getSaveLocation(
      suggestedName: 'Buddy-${DateTime.now().millisecondsSinceEpoch}.md',
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Markdown', extensions: ['md']),
      ],
    );
    if (file == null) return;
    try {
      await File(file.path).writeAsString(answer);
      agent.notice = '已保存 ${file.path}';
    } on FileSystemException catch (e) {
      agent.error = e.message;
    }
    agent.update();
  }

  Widget _turnEnd(Json turn) {
    final active = turn['id'] == agent.runId;
    final answer = turn['answer'] as String? ?? '';
    final ledger = Ledger(agent.uiLanguage)
      ..add({...turn, if (active) 'traces': agent.traces});
    final files = (turn['deliverables'] as List? ?? []);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (ledger.calls.isNotEmpty)
          Tooltip(
            message: ledger.calls.take(6).join('\n'),
            child: Text(
              [
                ledger.models.join(' / '),
                if (ledger.local.unknownTokens == 0 &&
                    ledger.cloud.unknownTokens == 0)
                  ledger.breakdown,
                ledger.label,
                if (ledger.cloud.count > 0)
                  '${tr("云端参考费用")} ${ledger.amountOf(ledger.cloud)}',
              ].join(' · '),
              style: const TextStyle(fontSize: 12),
            ),
          ),
        if (turn['id'] == agent.runId && turn['status'] == 'pending')
          SizedBox(key: _pendingTarget, height: 1),
        if (turn['status'] != 'running') ...[
          if (turn['draft'] != null && answer.isEmpty)
            SelectableText(turn['draft']),
          if (turn['clarification'] != null)
            SelectableText('${tr("待确认")} · ${turn["clarification"]}')
          else if (turn['status'] == 'pending' && turn['error'] != null)
            SelectableText('${tr("待确认")} · ${turn["error"]}'),
          Text(
            [
              tr(statusLabel(turn['status'])),
              if (answer.isNotEmpty) tr('已生成回答'),
              ...files.map((f) => f['name']),
              if (turn['status'] == 'partial')
                turn['error'] ??
                    turn['htmlGeneration']?['error'] ??
                    '部分资料或步骤未完成',
            ].join(' · '),
            style: const TextStyle(fontSize: 12, color: muted),
          ),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (answer.isNotEmpty) ...[
                TextButton.icon(
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: answer)),
                  icon: const Icon(Icons.copy, size: 15),
                  label: Text(tr('复制全文')),
                ),
                TextButton.icon(
                  onPressed: () => _saveAnswer(answer),
                  icon: const Icon(Icons.download, size: 15),
                  label: Text(tr('导出 .md')),
                ),
              ],
              if (active &&
                  turn['takeoverPending'] == true &&
                  turn['status'] == 'pending')
                FilledButton.icon(
                  onPressed: agent.busy ? null : agent.resumeOnDevice,
                  icon: const Icon(Icons.computer, size: 16),
                  label: Text(tr('本机继续（不重复外部操作）')),
                ),
              TextButton.icon(
                onPressed: agent.busy ? null : () => agent.replay(turn),
                icon: const Icon(Icons.refresh, size: 15),
                label: Text(tr('重新生成本轮')),
              ),
              TextButton(
                onPressed: agent.busy ? null : promptFocus.requestFocus,
                child: Text(tr(turn['status'] == 'pending' ? '回答问题' : '继续修改')),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _plan(Json turn) {
    final group = turn['team'] as Map?;
    final members = group?['members'] as List? ?? [];
    final seq = group?['speakingMode'] == 'sequential';
    final traces = turn['id'] == agent.runId
        ? agent.traces
        : turn['traces'] as List? ?? [];
    final tasks = turn['tasks'] as Map? ?? {};
    final messages = turn['messages'] as List? ?? [];
    String state(String id) => statusLabel(
      messages.where((m) => m['roleId'] == id).lastOrNull?['status'] ??
          (turn['status'] == 'running' ? 'queued' : 'blocked'),
    );
    String names(List ids) => members
        .where((m) => ids.contains(m['id']))
        .map((m) => m['name'])
        .join('、');
    return ExpansionTile(
      dense: true,
      tilePadding: EdgeInsets.zero,
      childrenPadding: const EdgeInsets.only(bottom: 8),
      title: Text(
        [
          tr('执行计划'),
          if (group != null) tr(seq ? '串行协作' : '并行协作'),
          if (traces.isNotEmpty) traces.last['name'] ?? '',
          tr(statusLabel(turn['status'])),
        ].join(' · '),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 12),
      ),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: SelectableText(
            [
              if (turn['workspace']?.isNotEmpty == true) turn['workspace'],
              ...?turn['selectedFiles'] as List?,
              if (turn['assignmentSummary'] != null) turn['assignmentSummary'],
              if (group == null) '资料准备 → 分析与工具调用 → 交付',
              for (final (i, m) in members.indexed)
                if (tasks.isEmpty || tasks.containsKey(m['id']))
                  '${i + 1}. ${m['name']} · ${state(m["id"])} · ${tasks[m["id"]]?["task"] ?? m["prompt"] ?? ""} ${seq && i > 0
                      ? "← ${members[i - 1]["name"]}"
                      : (tasks[m["id"]]?["dependsOn"] ?? m["dependsOn"] ?? []).isNotEmpty
                      ? "← ${names(tasks[m["id"]]?["dependsOn"] ?? m["dependsOn"])}"
                      : ""}',
              if (group != null) '↳ 主持人汇总 · ${state("host")} · 依赖本轮参与专家',
              if (messages.any(
                (m) => m['roleId'] == 'host' && m['status'] == 'completed',
              )) ...[
                tr('汇总来源'),
                for (final m in messages)
                  if (m['roleId'] != 'host' && m['status'] == 'completed')
                    '• ${m["name"]} · ${(m["reusedFrom"] ?? turn["id"]).toString().split("-").first} / ${m["id"].toString().split("-").first} ${(tasks[m["roleId"]]?["sourcePaths"] ?? []).join("、")}',
              ],
              for (final t in traces)
                '${t["name"]} · ${statusLabel(t["status"])} ${t["error"] ?? ""}',
            ].join('\n'),
            style: const TextStyle(fontSize: 12),
          ),
        ),
      ],
    );
  }

  Widget _conversation() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      for (final turn in [...agent.turns, agent.run!]) ...[
        MouseRegion(
          key: anchors.putIfAbsent(turn['id'], () => GlobalKey()),
          onEnter: (_) => setState(() => _hoveredPrompt = turn['id']),
          onExit: (_) {
            if (mounted && _hoveredPrompt == turn['id'])
              setState(() => _hoveredPrompt = null);
          },
          child: Column(
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '${turn["id"] == (agent.latestId.isEmpty ? agent.runId : agent.latestId) ? tr("最新版本") : tr("历史版本")} · ${turn["createdAt"] ?? ""}${turn["revision"] == null ? "" : " · 重新生成自 ${turn["revision"].toString().split("-").first}"}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 11, color: muted),
                    ),
                  ),
                  Visibility(
                    visible: _hoveredPrompt == turn['id'],
                    maintainSize: true,
                    maintainAnimation: true,
                    maintainState: true,
                    child: Row(
                      children: [
                        IconButton(
                          tooltip: tr('复制提示词'),
                          onPressed: () => Clipboard.setData(
                            ClipboardData(text: turn['question'] ?? ''),
                          ),
                          icon: const Icon(Icons.content_copy, size: 15),
                        ),
                        IconButton(
                          tooltip: tr('编辑提示词'),
                          onPressed: agent.busy
                              ? null
                              : () => _fillPrompt(turn['question'] ?? ''),
                          icon: const Icon(Icons.edit_outlined, size: 15),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Align(
                alignment: Alignment.centerRight,
                child: Container(
                  constraints: const BoxConstraints(maxWidth: 620),
                  margin: const EdgeInsets.only(bottom: 14, top: 8),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFFF2F2F2),
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: SelectableText(
                    turn['question'] as String? ?? '',
                    style: const TextStyle(fontSize: 13),
                  ),
                ),
              ),
            ],
          ),
        ),
        _plan(turn),
        if (InputCoverage.forTurn(turn) case final coverage?)
          InputCoverage(coverage: coverage),
        if (turn['team'] is Map)
          TeamConversation(
            agent: agent,
            turn: turn,
            files: (turn['deliverables'] as List? ?? []).isNotEmpty
                ? _deliveryCards(turn)
                : null,
            trace: TraceView(
              agent: agent,
              turn: turn,
              onExport: exportTrace,
              showAnswerDraft: false,
              sharedOnly: true,
            ),
            onExportTrace: exportTrace,
            onExport: turn['id'] == agent.runId && agent.report.isNotEmpty
                ? exportReport
                : null,
          )
        else
          Container(
            padding: const EdgeInsets.symmetric(vertical: 16),
            margin: const EdgeInsets.only(bottom: 18),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(14),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(
                      Icons.auto_awesome_outlined,
                      color: Color(0xFF56685C),
                      size: 18,
                    ),
                    SizedBox(width: 8),
                    Text(
                      'TECNO Buddy',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                if (turn['id'] == agent.runId ||
                    (turn['traces'] as List? ?? []).isNotEmpty) ...[
                  TraceView(
                    agent: agent,
                    turn: turn,
                    onExport: exportTrace,
                    showAnswerDraft: false,
                  ),
                  const SizedBox(height: 14),
                ],
                if (_answerText(turn).isNotEmpty) ...[
                  Text(
                    (turn['answer'] as String? ?? '').isNotEmpty
                        ? tr('生成结果')
                        : turn['status'] == 'running'
                        ? tr('回答草稿 · 正在生成，尚未完成')
                        : '回答草稿 · 已中断，未作为结果提交',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 10),
                  MarkdownBody(
                    sizedImageBuilder: (config) => Text(
                      config.alt ?? config.title ?? config.uri.toString(),
                    ),
                    data: _answerText(turn),
                    selectable: true,
                    styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context))
                        .copyWith(
                          p: const TextStyle(
                            fontSize: 14,
                            height: 1.9,
                            color: ink,
                          ),
                          h1: const TextStyle(
                            fontSize: 24,
                            height: 1.7,
                            fontWeight: FontWeight.w600,
                          ),
                          h2: const TextStyle(
                            fontSize: 19,
                            height: 1.7,
                            fontWeight: FontWeight.w600,
                          ),
                          h3: const TextStyle(
                            fontSize: 16,
                            height: 1.7,
                            fontWeight: FontWeight.w600,
                          ),
                          code: const TextStyle(
                            fontFamily: 'Menlo',
                            fontSize: 12,
                            backgroundColor: surface,
                          ),
                          codeblockDecoration: BoxDecoration(
                            color: surface,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          blockSpacing: 14,
                          tableHead: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                          tableBody: const TextStyle(fontSize: 13, height: 1.7),
                          tableColumnWidth: const IntrinsicColumnWidth(),
                          tableCellsPadding: const EdgeInsets.all(12),
                          tableBorder: TableBorder.all(color: line),
                          tableHeadAlign: TextAlign.left,
                        ),
                  ),
                ],
                if (turn['status'] != 'running' &&
                    (turn['answer'] as String? ?? '').isEmpty)
                  Text(
                    turn['error'] as String? ??
                        statusLabel(turn['status'] as String?),
                    style: const TextStyle(color: muted),
                  ),
                if ((turn['deliverables'] as List? ?? []).isNotEmpty)
                  _deliveryCards(turn),
                if (turn['id'] == agent.runId) ...[
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 8,
                    children: [
                      if (agent.report.isNotEmpty)
                        TextButton.icon(
                          onPressed: exportReport,
                          icon: const Icon(Icons.download_outlined, size: 16),
                          label: Text(tr('导出结果')),
                        ),
                      if (agent.answer.isNotEmpty)
                        IconButton(
                          tooltip: tr('复制回答'),
                          onPressed: () => Clipboard.setData(
                            ClipboardData(text: agent.answer),
                          ),
                          icon: const Icon(Icons.copy_outlined, size: 16),
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        if (turn['htmlGeneration'] is Map &&
            !const [
              'deciding',
              'not_needed',
            ].contains(turn['htmlGeneration']['status']))
          _htmlStatus(turn),
        _turnEnd(turn),
      ],
    ],
  );

  String _answerText(Json turn) {
    final answer = turn['answer'] as String? ?? '';
    if (answer.isNotEmpty) return answer;
    final traces = turn['id'] == agent.runId
        ? agent.traces
        : (turn['traces'] as List? ?? []).cast<Json>();
    for (final trace in traces.reversed) {
      final draft = trace['answerPreview'] as String? ?? '';
      if (draft.isNotEmpty) return draft;
    }
    return (turn['error'] as String? ?? '').isEmpty
        ? turn['report'] as String? ?? ''
        : '';
  }

  Widget _htmlStatus(Json turn) {
    final group = Map<String, dynamic>.from(turn['htmlGeneration'] as Map);
    final pages = (group['pages'] as List? ?? []).cast<Map>();
    if (pages.isEmpty) return _htmlPageStatus(turn);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(
            '${pages.length == 1 ? '网页生成' : '${pages.length} 个网页并发生成'} · 已完成 ${group['completedCount'] ?? 0}/${pages.length}',
            style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final capacity = (constraints.maxWidth / 280).floor();
            final columns = capacity < 1
                ? 1
                : capacity > 3
                ? 3
                : capacity;
            return Column(
              key: ValueKey('html-grid-${turn['id']}'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var start = 0; start < pages.length; start += columns)
                  Padding(
                    padding: EdgeInsets.only(top: start == 0 ? 0 : 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (
                          var i = start;
                          i < start + columns && i < pages.length;
                          i++
                        ) ...[
                          if (i > start) const SizedBox(width: 12),
                          Expanded(
                            child: _htmlPageStatus(
                              turn,
                              page: Map<String, dynamic>.from(pages[i]),
                              pageIndex: i,
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }

  Widget _htmlPageStatus(Json turn, {Json? page, int? pageIndex}) {
    final stage =
        page ?? Map<String, dynamic>.from(turn['htmlGeneration'] as Map);
    final status = stage['status'] as String? ?? 'waiting';
    final htmlFiles = (turn['deliverables'] as List? ?? [])
        .whereType<Map>()
        .where(
          (file) =>
              file['format'] == 'html' &&
              (file['id'] == stage['fileId'] ||
                  pageIndex == null && stage['fileId'] == null),
        );
    final htmlFile = htmlFiles.isEmpty
        ? null
        : Map<String, dynamic>.from(htmlFiles.last);
    final current = turn['id'] == agent.runId;
    final pagePreview = current && pageIndex != null
        ? agent.htmlPagePreviews[pageIndex]
        : null;
    var preview = current
        ? (pageIndex == null
              ? agent.htmlPreview
              : ((pagePreview?['html'] as String?) ?? ''))
        : '';
    var completeDraft = stage['documentComplete'] == true && preview.isNotEmpty;
    // Older tasks retain the complete raw document in their HTML trace, even
    // when review rejected it. Only the latest HTML attempt may be exported.
    if (!completeDraft &&
        const [
          'verifying',
          'failed',
          'cancelled',
          'completed',
        ].contains(status)) {
      final traces = current
          ? agent.traces
          : (turn['traces'] as List? ?? []).cast<Json>();
      for (final trace in traces.reversed) {
        if (trace['kind'] != 'html') continue;
        if (pageIndex != null && trace['input']?['pageIndex'] != pageIndex)
          continue;
        if (trace['status'] == 'completed') {
          try {
            final output = jsonDecode(trace['output'] as String);
            final raw = output is Map ? output['html'] : null;
            if (raw is String && raw.isNotEmpty) {
              preview = raw;
              completeDraft = true;
            }
          } catch (_) {
            // A malformed or unfinished trace is not a downloadable document.
          }
        }
        break;
      }
    }
    final verified =
        htmlFile != null ||
        current &&
            (pageIndex == null
                ? agent.htmlPreviewVerified
                : pagePreview?['verified'] == true);
    final failed = status == 'failed' || status == 'cancelled';
    final badgeStatus = switch (status) {
      'running' || 'verifying' => '正在处理',
      'completed' => '已完成',
      'failed' => '失败',
      'cancelled' => '已取消',
      'skipped' => '未参与',
      _ => '等待模型资源',
    };
    final badgeLabel = switch (status) {
      'running' => '生成中',
      'verifying' => stage['contentMode'] == 'free-html' ? '保存中' : '核对中',
      'cancelled' => '已停止',
      'skipped' => '未生成',
      'waiting' => '等待生成',
      _ => badgeStatus,
    };
    final statusColor = roleStatusColor(badgeStatus);
    final label = switch (status) {
      'running' =>
        stage['contentMode'] == 'source-bound'
            ? '分析已完成 · RWKV 正在设计网页样式'
            : '分析已完成 · RWKV 正在生成网页',
      'verifying' =>
        stage['contentMode'] == 'free-html'
            ? '分析已完成 · 正在保存网页'
            : stage['contentMode'] == 'source-bound'
            ? '分析已完成 · 正在校验原文一致性'
            : '分析已完成 · 主模型正在核对网页内容',
      'completed' => '分析与网页均已完成',
      'failed' => '分析已完成 · 网页生成失败',
      'cancelled' => '分析已保留 · 网页生成已停止',
      'skipped' => '分析尚未完成 · 未生成网页',
      _ => '主模型正在分析 · 完成后生成网页',
    };
    return Card(
      key: ValueKey('html-card-${turn['id']}-${pageIndex ?? 0}'),
      margin: EdgeInsets.only(bottom: pageIndex == null ? 12 : 0),
      color: Colors.white,
      elevation: 0,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: statusColor, width: 2),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 15,
                  backgroundColor: statusColor.withValues(alpha: .10),
                  child: Icon(Icons.web_outlined, color: statusColor, size: 17),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    pageIndex == null ? '分析网页' : '网页 ${pageIndex + 1}',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                RoleStatusBadge(
                  key: ValueKey('html-status-${turn['id']}-${pageIndex ?? 0}'),
                  label: badgeLabel,
                  status: badgeStatus,
                ),
              ],
            ),
            const SizedBox(height: 8),
            Text(label, style: const TextStyle(fontSize: 12, color: muted)),
            if (status == 'running')
              Text(
                stage['contentMode'] == 'source-bound'
                    ? '原文已就绪 · 正在生成网页解读和排版 · ${stage['characters'] ?? 0} 字符 · ${stage['model'] ?? 'RWKV'}'
                    : '已生成 ${stage['characters'] ?? 0} 字符 · ${stage['model'] ?? 'RWKV'}',
                style: const TextStyle(fontSize: 11, color: muted),
              ),
            if (status == 'completed' && stage['designFallback'] == true)
              const Padding(
                padding: EdgeInsets.only(top: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      Icons.warning_amber_rounded,
                      size: 16,
                      color: Color(0xFFD39800),
                    ),
                    SizedBox(width: 4),
                    Expanded(
                      child: Text(
                        '已使用默认布局，分析原文已保留。',
                        style: TextStyle(
                          fontSize: 11,
                          color: Color(0xFF936300),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            if (status == 'running' && (stage['attempt'] as num? ?? 1) > 1)
              Text(
                stage['recovery'] == 'local-retry'
                    ? '本机推理正在恢复并重试（1/1）'
                    : '网页输出异常，正在自动重试（1/1）',
                style: const TextStyle(fontSize: 11, color: Color(0xFF936300)),
              ),
            Wrap(
              spacing: 4,
              runSpacing: 4,
              children: [
                if (htmlFile != null ||
                    preview.isNotEmpty ||
                    status == 'running')
                  TextButton.icon(
                    key: ValueKey('open-html-${turn['id']}-${pageIndex ?? 0}'),
                    onPressed: () => htmlFile != null
                        ? agent.openHtml(
                            turn['id'] as String,
                            htmlFile['id'] as String,
                          )
                        : agent.openHtmlPreview(
                            turn['id'] as String,
                            pageIndex ?? 0,
                            html: preview,
                            verified: verified,
                            status: status,
                            documentComplete: completeDraft,
                            contentMode:
                                stage['contentMode'] as String? ?? 'free-html',
                          ),
                    icon: const Icon(Icons.open_in_browser, size: 16),
                    label: const Text('右侧预览'),
                  ),
                if (htmlFile != null || completeDraft)
                  TextButton.icon(
                    key: ValueKey(
                      'download-html-${turn['id']}${pageIndex == null ? '' : '-$pageIndex'}',
                    ),
                    onPressed: () => htmlFile != null
                        ? exportFile(htmlFile, turn['id'] as String)
                        : exportHtmlPreview(
                            preview,
                            turn['id'] as String,
                            verified: verified,
                            pageIndex: pageIndex,
                          ),
                    icon: const Icon(Icons.download_outlined, size: 16),
                    label: Text(verified ? '下载 HTML' : '下载草稿 HTML'),
                  ),
                if (failed &&
                    turn['id'] == agent.runId &&
                    agent.htmlConnection != null)
                  TextButton(
                    onPressed: agent.busy ? null : agent.retryHtml,
                    child: Text(
                      pageIndex == null
                          ? '重试网页'
                          : '重新生成${agent.htmlPageCount}个网页',
                    ),
                  ),
              ],
            ),
            if (failed)
              SelectableText(
                stage['error'] as String? ?? '',
                style: const TextStyle(fontSize: 11, color: Colors.deepOrange),
              ),
            if (current && (preview.isNotEmpty || status == 'running')) ...[
              const SizedBox(height: 12),
              LiveHtmlPreview(
                key: ValueKey(
                  'html-preview-${turn['id']}-${stage['startedAt']}-$pageIndex-${agent.isolatedPreview}',
                ),
                isolated: agent.isolatedPreview,
                html: preview,
                verified: verified,
                sourceBound: stage['contentMode'] == 'source-bound',
                freeGeneration: stage['contentMode'] == 'free-html',
                status: status,
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _deliveryCards(Json turn) => Padding(
    padding: const EdgeInsets.only(top: 14),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          '成果文件',
          style: TextStyle(fontWeight: FontWeight.w600, fontSize: 12),
        ),
        const Text(
          '已保存新副本，可下载或继续要求修改。',
          style: TextStyle(fontSize: 11, color: muted),
        ),
        for (final item in deliveryFiles(turn))
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(switch (item['format']) {
              'mp4' => Icons.movie_outlined,
              'srt' => Icons.subtitles_outlined,
              'png' => Icons.image_outlined,
              _ => Icons.insert_drive_file_outlined,
            }, color: accent),
            title: Text(
              item['name'] as String,
              style: const TextStyle(fontSize: 12),
            ),
            subtitle: Text(
              "${isMediaReference(turn, item) ? '${tr('仅供对照')} · ' : ''}${((item['bytes'] as num) / 1024).toStringAsFixed(1)} KB",
              style: const TextStyle(fontSize: 10),
            ),
            trailing: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (agent.mediaMode &&
                    item['name'] == '视频原帧.png' &&
                    item['imported'] != true)
                  IconButton(
                    icon: const Icon(Icons.crop_free, size: 18),
                    tooltip: tr('局部修改'),
                    onPressed: agent.busy
                        ? null
                        : () async {
                            try {
                              final preview = await agent.artifact({
                                'runId': turn['id'],
                                'fileId': item['id'],
                                'action': 'preview',
                              });
                              if (!mounted || agent.busy || !agent.mediaMode)
                                return;
                              agent.addFiles([preview['image'] as String]);
                              agent.mediaOptions['editMode'] = 'region';
                              agent.update();
                              await _pickRegion();
                            } catch (e) {
                              if (mounted) {
                                agent.error = e.toString();
                                agent.update();
                              }
                            }
                          },
                  ),
                if (turn['media'] != null &&
                    ['png', 'mp4'].contains(item['format']))
                  TextButton.icon(
                    onPressed: () async {
                      if (item['format'] == 'mp4') {
                        try {
                          final result = await agent.artifact({
                            'runId': turn['id'],
                            'fileId': item['id'],
                            'action': 'preview',
                          });
                          await openMediaVideo(result['video']);
                        } catch (e) {
                          if (mounted) {
                            agent.error = '播放失败 $e';
                            agent.update();
                          }
                        }
                      } else {
                        agent.closeWebPreview();
                        setState(() {
                          _mediaPreview = {
                            'owner': agent.runId,
                            'turn': turn,
                            'file': item,
                          };
                          _deliveries = true;
                        });
                      }
                    },
                    icon: Icon(
                      item['format'] == 'mp4'
                          ? Icons.play_circle_outline
                          : Icons.image_outlined,
                      size: 16,
                    ),
                    label: Text(item['format'] == 'mp4' ? '播放' : '预览'),
                  ),
                if (item['format'] == 'html')
                  TextButton.icon(
                    onPressed: () => agent.openHtml(
                      turn['id'] as String,
                      item['id'] as String,
                    ),
                    icon: const Icon(Icons.open_in_browser, size: 16),
                    label: const Text('打开网页'),
                  ),
                TextButton.icon(
                  onPressed: () => exportFile(
                    Map<String, dynamic>.from(item as Map),
                    turn['id'] as String,
                  ),
                  icon: const Icon(Icons.download_outlined, size: 16),
                  label: const Text('下载'),
                ),
              ],
            ),
          ),
      ],
    ),
  );

  Future<void> exportTrace() async {
    final location = await getSaveLocation(
      suggestedName: 'TECNO Buddy-执行轨迹.json',
      acceptedTypeGroups: const [
        XTypeGroup(label: '执行轨迹 JSON', extensions: ['json']),
      ],
    );
    if (location != null) {
      agent.send({
        'type': 'export.trace',
        'runId': agent.runId,
        'path': location.path,
      });
    }
  }

  Widget _tag(String text, Color color) => DecoratedBox(
    decoration: BoxDecoration(
      color: color.withValues(alpha: 0.08),
      borderRadius: BorderRadius.circular(6),
    ),
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Text(text, style: TextStyle(color: color, fontSize: 10)),
    ),
  );
  Color _statusColor(String? status) => switch (status) {
    'verified' || 'completed' => const Color(0xFF23856D),
    'failed' || 'blocked' => const Color(0xFFCA624D),
    'running' || 'waiting_model' || 'waiting_tool' => accent,
    'partial' || 'interrupted' => const Color(0xFFA77824),
    _ => muted,
  };
  Future<void> _showHistory() => showModalBottomSheet<void>(
    context: context,
    builder: (context) => AnimatedBuilder(
      animation: agent,
      builder: (context, _) => ListView(
        children: [
          ListTile(
            leading: const Icon(Icons.add),
            title: Text(tr('新建对话')),
            onTap: () {
              Navigator.pop(context);
              _newTask();
            },
          ),
          ListTile(
            leading: const Icon(Icons.group_add_outlined),
            title: Text(tr('新建专家团')),
            onTap: () {
              Navigator.pop(context);
              _newGroup();
            },
          ),
          ListTile(
            leading: const Icon(Icons.hub_outlined),
            title: Text(tr('智能体中心')),
            onTap: agent.busy
                ? null
                : () {
                    Navigator.pop(context);
                    _showCenter();
                  },
          ),
          ListTile(
            leading: const Icon(Icons.extension_outlined),
            title: Text(tr('外部工具')),
            onTap: agent.busy
                ? null
                : () {
                    Navigator.pop(context);
                    _showTools();
                  },
          ),
          for (final item in agent.history)
            ListTile(
              title: Text(item['question'] as String),
              trailing: SizedBox(
                width: 44,
                child: Align(
                  alignment: Alignment.centerRight,
                  child:
                      agent.runId == item['id'] || _historyMenuId == item['id']
                      ? _historyMenu(item)
                      : Text(
                          taskDateLabel(item['createdAt'] as String?),
                          style: const TextStyle(fontSize: 10, color: muted),
                        ),
                ),
              ),
              onTap: () {
                Navigator.pop(context);
                agent.load(item['id'] as String);
              },
            ),
        ],
      ),
    ),
  );
  Widget _historyMenu(Json item) {
    final id = item['id'] as String;
    final pinned = item['pinned'] == true;
    final running = agent.busy && id == agent.runId;
    return PopupMenuButton<String>(
      key: ValueKey('history-more-$id'),
      enabled: !(agent.historyLoading && !agent.connected),
      tooltip: tr('更多'),
      constraints: const BoxConstraints.tightFor(width: 148),
      offset: const Offset(-120, 6),
      padding: EdgeInsets.zero,
      icon: const Icon(Icons.more_horiz, size: 18),
      onOpened: () => setState(() => _historyMenuId = id),
      onCanceled: () => setState(() => _historyMenuId = null),
      onSelected: (action) {
        setState(() => _historyMenuId = null);
        if (action == 'rename') unawaited(renameTask(item));
        if (action == 'pin') agent.pinRun(id, !pinned);
        if (action == 'delete') unawaited(_deleteHistory(item));
      },
      itemBuilder: (_) => [
        PopupMenuItem(
          value: 'rename',
          enabled: !running,
          height: 36,
          child: Text(tr('重命名')),
        ),
        PopupMenuItem(
          value: 'pin',
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Icon(pinned ? Icons.push_pin : Icons.push_pin_outlined, size: 16),
              const SizedBox(width: 10),
              Text(tr(pinned ? '取消置顶' : '置顶')),
            ],
          ),
        ),
        const PopupMenuDivider(height: 9),
        PopupMenuItem(
          value: 'delete',
          height: 36,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          enabled: !running,
          child: Row(
            children: [
              Icon(
                Icons.delete_outline,
                size: 16,
                color: running ? muted : const Color(0xFFC84E40),
              ),
              const SizedBox(width: 10),
              Text(
                tr('删除'),
                style: TextStyle(
                  color: running
                      ? const Color(0xFFB8B8B8)
                      : const Color(0xFFC84E40),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Future<void> _deleteHistory(Json item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(tr('删除任务？')),
        content: Text(
          agent.uiLanguage == 'en'
              ? 'Delete all ${item["turnCount"] ?? 1} turns of “${item["question"]}” and generated files? This cannot be undone. Original files are unaffected.'
              : '将删除“${item["question"]}”的全部 ${item["turnCount"] ?? 1} 轮记录和生成文件，无法恢复。原始文件不受影响。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(tr('取消')),
          ),
          TextButton(
            style: TextButton.styleFrom(
              foregroundColor: const Color(0xFFC84E40),
            ),
            onPressed: () => Navigator.pop(context, true),
            child: Text(tr('删除')),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted)
      agent.deleteRun(
        item['id'] as String,
        turnCount: item['turnCount'] as int?,
      );
  }

  Future<void> _settings() async {
    if (agent.exhibition) {
      agent.notice = tr('仅限已配置的连接，请退出演示后修改设置。');
      agent.update();
      return;
    }
    await showDialog<void>(
      context: context,
      barrierColor: Colors.black.withValues(alpha: .25),
      builder: (dialogContext) => Dialog(
        key: const Key('settings-dialog'),
        backgroundColor: Colors.white,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.all(24),
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(18)),
        child: SizedBox(
          key: const Key('settings-panel'),
          width: 800,
          height: 720,
          child: ConnectionSettings(
            agent: agent,
            onClose: () => Navigator.pop(dialogContext),
          ),
        ),
      ),
    );
  }
}
