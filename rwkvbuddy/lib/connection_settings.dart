import 'package:flutter/material.dart';
import 'agent_controller.dart';
import 'workspace_controls.dart';
import 'workspace_language.dart';
import 'windows_text_editing.dart';
import 'local_model_panel.dart';
import 'usage_summary.dart';
import 'workspace_options.dart';
import 'backend_deployment.dart';
import 'worker_routing_panel.dart';
import 'inference_routing.dart';
import 'inference_routing_panel.dart';
import 'cloud_providers.dart';

class ConnectionSettings extends StatefulWidget {
  const ConnectionSettings({super.key, required this.agent, this.onClose});
  final AgentController agent;
  final VoidCallback? onClose;
  @override
  State<ConnectionSettings> createState() => _ConnectionSettingsState();
}

class _ConnectionSettingsState extends State<ConnectionSettings> {
  final name = TextEditingController();
  final address = TextEditingController();
  final model = TextEditingController();
  final token = TextEditingController();
  final headers = TextEditingController();
  final stateId = TextEditingController();
  final adapterId = TextEditingController();
  final concurrency = TextEditingController(text: '2');
  final contextWindow = TextEditingController();
  String? editing;
  String protocol = 'chat';
  String inferenceMode = 'online';
  String executionLocation = 'edge';
  bool supportsVision = true;
  bool cloudRouteEditor = false;
  CloudProvider provider = cloudProviders.last;
  bool get cloud => executionLocation == 'cloud';
  bool manualImage = false;
  bool get image => cloud && (manualImage || isImageModelId(model.text));
  bool get newModelType =>
      cloud &&
      widget.agent.connections.any(
        (p) => p['id'] == editing && isImageConnection(p) != image,
      );
  bool get cloudLocked =>
      widget.agent.offline ||
      widget.agent.privateData ||
      widget.agent.run?['privateData'] == true;
  String sourceFilter = 'online';
  int maxTokens = 4096;
  int requestTimeoutSeconds = 900;
  double temperature = 0.2;
  bool? enableThinking;
  bool? jsonOutput;
  bool testing = false;
  bool saving = false;
  Json? result;
  List<String> models = [];
  @override
  void initState() {
    super.initState();
    sourceFilter = widget.agent.inferenceRoute == 'cloud'
        ? 'cloud'
        : widget.agent.usesLocalModel
        ? 'local'
        : 'online';
  }

  @override
  void dispose() {
    for (final controller in [
      name,
      address,
      model,
      token,
      headers,
      stateId,
      adapterId,
      concurrency,
      contextWindow,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  void newCloud(CloudProvider preset) {
    edit({
      if (preset.id == 'rwkv') ...cloudRoutingPreset,
      'id': '',
      'name': preset.name,
      'baseUrl': preset.url,
      'model': preset.models.firstOrNull ?? '',
      'cloudProvider': preset.id,
      'executionLocation': 'cloud',
      'inferenceMode': 'online',
      'protocol': 'chat',
      'supportsVision': !['deepseek', 'custom'].contains(preset.id),
      'maxTokens': 8192,
    });
  }

  void edit(Json? profile) {
    final value = profile ?? <String, dynamic>{};
    setState(() {
      cloudRouteEditor = false;
      editing = value['id'] as String? ?? '';
      inferenceMode = value['inferenceMode'] as String? ?? sourceFilter;
      executionLocation = connectionExecutionLocation(value);
      provider = providerFor(value);
      manualImage =
          value['modelType'] == 'image' &&
          !isImageModelId(value['model'] ?? '');
      if (cloud) sourceFilter = 'cloud';
      supportsVision = value['supportsVision'] != false;
      contextWindow.text = value['contextWindowTokens']?.toString() ?? '';
      if (profile != null && value['inferenceMode'] == null) {
        inferenceMode = 'online';
      }
      final local = inferenceMode == 'local';
      name.text = value['name'] as String? ?? (local ? '本地 RWKV' : '');
      address.text =
          value['baseUrl'] as String? ??
          (local ? 'http://127.0.0.1:8099/v1' : '');
      model.text =
          value['model'] as String? ?? (local ? 'rwkv7-g1l-1.5b-Q4_K_M' : '');
      token.text = value['apiKey'] as String? ?? '';
      final custom = Map<String, dynamic>.from(value['headers'] as Map? ?? {});
      if ((value['accessId'] as String? ?? '').isNotEmpty) {
        custom['CF-Access-Client-Id'] = value['accessId'];
      }
      if ((value['accessSecret'] as String? ?? '').isNotEmpty) {
        custom['CF-Access-Client-Secret'] = value['accessSecret'];
      }
      headers.text = custom.entries
          .map((item) => '${item.key}: ${item.value}')
          .join('\n');
      stateId.text = value['stateId'] as String? ?? '';
      adapterId.text = value['adapterId'] as String? ?? '';
      protocol = value['protocol'] as String? ?? 'chat';
      enableThinking =
          value['enableThinking'] as bool? ?? (local ? false : null);
      jsonOutput = value['jsonOutput'] as bool?;
      concurrency.text = local ? '1' : '${value['concurrency'] ?? 2}';
      maxTokens = (value['maxTokens'] as num? ?? (local ? 1024 : 4096)).toInt();
      requestTimeoutSeconds =
          (value['requestTimeoutSeconds'] as num? ?? (local ? 600 : 900))
              .toInt();
      temperature = (value['temperature'] as num? ?? 0.2).toDouble().clamp(
        0,
        2,
      );
      result = null;
      models = [];
    });
  }

  Json draft({bool listOnly = false}) {
    final requestLimit = inferenceMode == 'local'
        ? 1
        : int.tryParse(concurrency.text.trim());
    if (requestLimit == null ||
        requestLimit < 1 ||
        requestLimit > 9007199254740991) {
      throw const FormatException('并发模型请求请输入有效的正整数');
    }
    final url = Uri.tryParse(address.text.trim());
    if (url == null ||
        !['http', 'https'].contains(url.scheme) ||
        url.host.isEmpty ||
        url.userInfo.isNotEmpty ||
        url.hasQuery ||
        url.hasFragment) {
      throw const FormatException('请输入完整的 HTTP(S) 服务地址，凭据请填写到专用字段');
    }
    if (inferenceMode == 'local' &&
        !['127.0.0.1', 'localhost', '::1', '[::1]'].contains(url.host)) {
      throw const FormatException('本地模型地址必须是 localhost、127.0.0.1 或 ::1');
    }
    if (!cloud &&
        connectionExecutionLocation({'baseUrl': address.text.trim()}) ==
            'cloud') {
      throw const FormatException('公网服务请在“云端 API”中添加');
    }
    if (cloud && token.text.trim().isEmpty) {
      throw const FormatException('请填写 API Key');
    }
    if (cloud && !listOnly && model.text.trim().isEmpty) {
      throw const FormatException('请填写或选择模型 ID');
    }
    final custom = <String, String>{};
    final window = contextWindow.text.trim().isEmpty
        ? null
        : int.tryParse(contextWindow.text.trim());
    if (contextWindow.text.trim().isNotEmpty &&
        (window == null || window < 512 || window > 9007199254740991)) {
      throw const FormatException('上下文窗口请输入不小于 512 的整数，未知可留空');
    }
    for (final line
        in headers.text.split('\n').where((line) => line.trim().isNotEmpty)) {
      final colon = line.indexOf(':');
      if (colon < 1) {
        throw const FormatException('请求头格式应为 Header-Name: value，每行一个');
      }
      custom[line.substring(0, colon).trim()] = line
          .substring(colon + 1)
          .trim();
    }
    return {
      if ((editing?.isNotEmpty ?? false) && !newModelType) 'id': editing,
      'name': name.text.trim().isEmpty ? url.host : name.text.trim(),
      'inferenceMode': inferenceMode,
      'executionLocation': inferenceMode == 'local'
          ? 'edge'
          : executionLocation,
      'supportsVision': supportsVision,
      if (window != null) 'contextWindowTokens': window,
      if (executionLocation == 'cloud') ...{
        'cloudProvider': provider.id,
        'modelType': image ? 'image' : 'chat',
        if (!image) 'htmlTransport': 'openai-chat',
        'logprobs': false,
      },
      'baseUrl': address.text.trim(),
      'model': model.text.trim(),
      'protocol': image ? 'chat' : protocol,
      'apiKey': inferenceMode == 'local' ? '' : token.text.trim(),
      'headers': inferenceMode == 'local' ? <String, String>{} : custom,
      'stateId': stateId.text.trim(),
      'adapterId': adapterId.text.trim(),
      'concurrency': requestLimit,
      'maxTokens': maxTokens,
      'requestTimeoutSeconds': requestTimeoutSeconds,
      'temperature': temperature,
      if (protocol == 'chat' && enableThinking != null)
        'enableThinking': enableThinking,
      if (protocol == 'chat' && jsonOutput != null) 'jsonOutput': jsonOutput,
      'autoModel': model.text.trim().isEmpty,
      if (widget.agent.connections.any(
        (profile) => profile['id'] == editing && profile['workerBatch'] == true,
      ))
        'workerBatch': true,
      if (widget.agent.connections.any(
        (profile) => profile['id'] == editing && profile['workerBatch'] == true,
      )) ...{
        'workerTransport': 'chat',
        'workerConcurrency': requestLimit.clamp(1, 6),
      },
      if (editing == 'managed-gufo') 'managedGufo': true,
    };
  }

  Future<void> test(bool generate) async {
    try {
      final value = draft(listOnly: !generate);
      if (generate && image) {
        final yes = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('确认测试生图？'),
            content: Text(
              '将使用 ${value['model']} 生成一张测试图片，可能产生费用。仅验证接口，不保存测试图片。',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('确认测试'),
              ),
            ],
          ),
        );
        if (!mounted || yes != true || cannotTest) return;
      }
      setState(() {
        testing = true;
        result = null;
      });
      final response = await widget.agent.testConnection(
        value,
        generate: generate,
      );
      if (!mounted) return;
      setState(() {
        result = response;
        testing = false;
        if (response['models'] is List) {
          models = List<String>.from(response['models'] as List);
          if (model.text.isEmpty && models.isNotEmpty) {
            model.text = models.first;
          }
        }
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          testing = false;
          result = {'ok': false, 'summary': error.toString()};
        });
      }
    }
  }

  Future<void> save({bool activate = true}) async {
    try {
      final value = draft();
      setState(() => saving = true);
      await widget.agent.saveConnection(value, activate: activate);
      if (cloudRouteEditor && !activate && !image) {
        widget.agent.setCloudConnection(
          value['id'] as String? ??
              widget.agent.connections.last['id'] as String,
        );
      }
      if (mounted) {
        setState(() {
          editing = null;
          saving = false;
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          saving = false;
          result = {'ok': false, 'summary': error.toString()};
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        colorScheme: theme.colorScheme.copyWith(
          primary: const Color(0xFF252525),
          onPrimary: Colors.white,
          secondary: const Color(0xFF252525),
          onSecondary: Colors.white,
          primaryContainer: const Color(0xFFEEEEEE),
          onPrimaryContainer: const Color(0xFF252525),
          secondaryContainer: const Color(0xFFEEEEEE),
          onSecondaryContainer: const Color(0xFF252525),
          surface: Colors.white,
          surfaceTint: Colors.transparent,
          outline: const Color(0xFFE5E5E5),
        ),
        cardTheme: CardThemeData(
          color: Colors.white,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: const BorderSide(color: Color(0xFFE8E8E8)),
          ),
        ),
        inputDecorationTheme: theme.inputDecorationTheme.copyWith(
          fillColor: const Color(0xFFFAFAFA),
          filled: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 14,
            vertical: 14,
          ),
        ),
        chipTheme: theme.chipTheme.copyWith(
          backgroundColor: const Color(0xFFF2F2F2),
          surfaceTintColor: Colors.transparent,
        ),
        switchTheme: SwitchThemeData(
          thumbColor: const WidgetStatePropertyAll(Colors.white),
          trackColor: WidgetStateProperty.resolveWith(
            (states) => states.contains(WidgetState.selected)
                ? const Color(0xFF353535)
                : const Color(0xFFDADADA),
          ),
          trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
        ),
        dividerTheme: const DividerThemeData(
          color: Color(0xFFE8E8E8),
          thickness: 1,
        ),
      ),
      child: Scaffold(
        backgroundColor: const Color(0xFFF7F7F7),
        appBar: AppBar(
          backgroundColor: Colors.white,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
          titleTextStyle: const TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: Color(0xFF252525),
          ),
          bottom: const PreferredSize(
            preferredSize: Size.fromHeight(1),
            child: Divider(height: 1),
          ),
          automaticallyImplyLeading: widget.onClose == null,
          actions: [
            IconButton(
              key: const Key('settings-languages'),
              tooltip: ui(widget.agent.uiLanguage, '界面语言'),
              icon: const Icon(Icons.translate, size: 19),
              onPressed: () async {
                await showDialog<void>(
                  context: context,
                  builder: (ctx) => AnimatedBuilder(
                    animation: widget.agent,
                    builder: (_, child) => AlertDialog(
                      title: Text(ui(widget.agent.uiLanguage, '界面语言')),
                      content: SizedBox(
                        width: 460,
                        child: SingleChildScrollView(
                          child: LanguagePanel(widget.agent),
                        ),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: Text(ui(widget.agent.uiLanguage, '关闭')),
                        ),
                      ],
                    ),
                  ),
                );
                if (mounted) setState(() {});
              },
            ),
            TextButton.icon(
              onPressed: () => workspaceOptions(context, widget.agent),
              icon: const Icon(Icons.policy_outlined),
              label: Text(ui(widget.agent.uiLanguage, '隐私与路由规则')),
            ),
            TextButton.icon(
              key: const Key('settings-usage-prices'),
              onPressed: () => showUsagePriceDialog(context, widget.agent),
              icon: const Icon(Icons.payments_outlined, size: 18),
              label: Text(ui(widget.agent.uiLanguage, '费用对比')),
            ),
            if (widget.onClose != null)
              IconButton(
                tooltip: '关闭设置',
                onPressed: widget.onClose,
                icon: const Icon(Icons.close_rounded, size: 20),
              ),
          ],
          title: Text(
            editing == null
                ? ui(widget.agent.uiLanguage, '模型服务')
                : editing!.isEmpty
                ? ui(widget.agent.uiLanguage, '新建连接')
                : ui(widget.agent.uiLanguage, '编辑连接'),
          ),
        ),
        body: AnimatedBuilder(
          animation: widget.agent,
          builder: (context, _) => Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: ListView(
                key: ValueKey(
                  editing == null ? 'list-$sourceFilter' : 'editor-$editing',
                ),
                padding: const EdgeInsets.all(24),
                children: editing == null
                    ? _list()
                    : [
                        Material(
                          color: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: const BorderSide(color: Color(0xFFE8E8E8)),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(22),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: _editor(),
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
  }

  bool inTab(Json profile) {
    if (profile['localModelId'] != null) return false;
    if (profile['inferenceMode'] == 'local') return sourceFilter == 'local';
    return sourceFilter ==
        (connectionExecutionLocation(profile) == 'cloud' ? 'cloud' : 'online');
  }

  List<Widget> _list() => [
    SegmentedButton<String>(
      showSelectedIcon: false,
      style: ButtonStyle(
        backgroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? const Color(0xFF252525)
              : Colors.white,
        ),
        foregroundColor: WidgetStateProperty.resolveWith(
          (states) => states.contains(WidgetState.selected)
              ? Colors.white
              : const Color(0xFF727272),
        ),
        side: const WidgetStatePropertyAll(
          BorderSide(color: Color(0xFFE5E5E5)),
        ),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        ),
        padding: const WidgetStatePropertyAll(
          EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        ),
        textStyle: const WidgetStatePropertyAll(
          TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
        ),
      ),
      segments: [
        ButtonSegment(
          value: 'local',
          label: Text(ui(widget.agent.uiLanguage, '本地模型')),
          icon: Icon(Icons.computer_outlined),
        ),
        ButtonSegment(
          value: 'online',
          label: Text(ui(widget.agent.uiLanguage, '本地 API')),
          icon: const Icon(Icons.dns_outlined),
        ),
        ButtonSegment(
          value: 'cloud',
          label: Text(ui(widget.agent.uiLanguage, '云端 API')),
          icon: const Icon(Icons.cloud_outlined),
        ),
      ],
      selected: {sourceFilter},
      onSelectionChanged: (value) =>
          setState(() => sourceFilter = value.single),
    ),
    const SizedBox(height: 20),
    if (sourceFilter == 'cloud') ...[
      Text(
        ui(widget.agent.uiLanguage, '选择服务商，添加云端连接'),
        style: Theme.of(context).textTheme.titleMedium,
      ),
      const SizedBox(height: 10),
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final preset in cloudProviders)
            ActionChip(
              key: ValueKey('cloud-preset-${preset.id}'),
              avatar: const Icon(Icons.add, size: 16),
              label: Text(ui(widget.agent.uiLanguage, preset.name)),
              onPressed: widget.agent.busy ? null : () => newCloud(preset),
            ),
        ],
      ),
      const SizedBox(height: 16),
    ],
    InferenceRoutingPanel(
      agent: widget.agent,
      onEditCloud: (profile) {
        edit(profile);
        setState(() => cloudRouteEditor = true);
      },
    ),
    const SizedBox(height: 16),
    if (sourceFilter != 'cloud') ...[
      WorkerRoutingPanel(agent: widget.agent),
      const SizedBox(height: 16),
      Card(
        child: ListTile(
          leading: const Icon(Icons.install_desktop_outlined),
          title: Text(ui(widget.agent.uiLanguage, '部署本机推理')),
          subtitle: Text(ui(widget.agent.uiLanguage, '选择已有模型或网络下载，自动安装、启动并连接')),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => showBackendDeployment(context, widget.agent),
        ),
      ),
      const SizedBox(height: 16),
    ],
    if (sourceFilter == 'local') LocalModelPanel(agent: widget.agent),
    Row(
      children: [
        Expanded(
          child: Text(
            ui(widget.agent.uiLanguage, '选择用于下一轮任务的模型服务'),
            style: const TextStyle(color: Colors.grey),
          ),
        ),
        if (sourceFilter == 'online')
          FilledButton.icon(
            onPressed: widget.agent.busy ? null : () => edit(null),
            icon: const Icon(Icons.add),
            label: Text(ui(widget.agent.uiLanguage, '新建连接')),
          ),
      ],
    ),
    const SizedBox(height: 24),
    for (final profile in widget.agent.connections.where(inTab))
      Card(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    sourceFilter == 'local'
                        ? Icons.computer_outlined
                        : Icons.cloud_outlined,
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      profile['name'] as String? ?? '远端连接',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (sourceFilter == 'cloud' &&
                      widget.agent.cloudImageId == profile['id'])
                    Chip(label: Text(ui(widget.agent.uiLanguage, '已选生图模型')))
                  else if (sourceFilter == 'cloud' &&
                      widget.agent.cloudConnectionId == profile['id'])
                    Chip(label: Text(ui(widget.agent.uiLanguage, '已选云端模型')))
                  else if (sourceFilter != 'cloud' &&
                      widget.agent.activeConnectionId == profile['id'] &&
                      widget.agent.mode == 'rwkv')
                    Chip(label: Text(ui(widget.agent.uiLanguage, '当前连接'))),
                  IconButton(
                    tooltip: '编辑连接',
                    onPressed: widget.agent.busy ? null : () => edit(profile),
                    icon: const Icon(Icons.edit_outlined),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Text(
                '${profile['model']} · ${isImageConnection(profile)
                    ? 'Images API'
                    : profile['protocol'] == 'chat'
                    ? 'Chat Completions'
                    : profile['protocol'] == 'python'
                    ? 'Lightning Python'
                    : 'Lightning CUDA'}',
              ),
              const SizedBox(height: 5),
              Text(
                profile['baseUrl'] as String? ?? '',
                style: const TextStyle(color: Colors.grey),
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                children: [
                  OutlinedButton(
                    onPressed:
                        widget.agent.busy ||
                            (sourceFilter == 'cloud' && cloudLocked)
                        ? null
                        : () {
                            widget.agent.activateConnection(
                              profile['id'] as String,
                            );
                            Navigator.pop(context);
                          },
                    child: Text(
                      ui(
                        widget.agent.uiLanguage,
                        sourceFilter == 'cloud'
                            ? (isImageConnection(profile)
                                  ? '启用生图并切换到全云端'
                                  : '切换到全云端')
                            : '使用此连接',
                      ),
                    ),
                  ),
                  if (sourceFilter == 'cloud' &&
                      widget.agent.inferenceRoute == 'hybrid')
                    OutlinedButton(
                      onPressed: widget.agent.busy || cloudLocked
                          ? null
                          : () => isImageConnection(profile)
                                ? widget.agent.selectCloudImage(profile['id'])
                                : widget.agent.setCloudConnection(
                                    profile['id'] as String,
                                  ),
                      child: Text(ui(widget.agent.uiLanguage, '用于智能混合')),
                    ),
                  TextButton(
                    onPressed: widget.agent.busy
                        ? null
                        : () async {
                            final id = profile['id'] as String;
                            final confirmed = await showDialog<bool>(
                              context: context,
                              builder: (context) => AlertDialog(
                                title: const Text('删除连接？'),
                                content: Text(
                                  '将移除 ${profile['name']} 的配置和已保存凭据。',
                                ),
                                actions: [
                                  TextButton(
                                    onPressed: () =>
                                        Navigator.pop(context, false),
                                    child: Text(
                                      ui(widget.agent.uiLanguage, '取消'),
                                    ),
                                  ),
                                  FilledButton(
                                    onPressed: () =>
                                        Navigator.pop(context, true),
                                    child: const Text('删除'),
                                  ),
                                ],
                              ),
                            );
                            if (confirmed == true) {
                              await widget.agent.deleteConnection(id);
                            }
                          },
                    child: const Text('删除'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    if (sourceFilter == 'online' && !widget.agent.connections.any(inTab))
      const Padding(
        padding: EdgeInsets.symmetric(vertical: 36),
        child: Text('尚未添加此类模型服务，点击“新建连接”配置。'),
      ),
    const SizedBox(height: 15),
    const Divider(),
    ListTile(
      leading: const Icon(Icons.science_outlined),
      title: Text(ui(widget.agent.uiLanguage, '本地演示')),
      subtitle: Text(ui(widget.agent.uiLanguage, '离线读取资料并运行固定规则，不调用大模型')),
      trailing: OutlinedButton(
        onPressed: widget.agent.busy
            ? null
            : () {
                widget.agent.setMode('local');
                Navigator.pop(context);
              },
        child: Text(ui(widget.agent.uiLanguage, '使用演示模式')),
      ),
    ),
    const Padding(
      padding: EdgeInsets.only(top: 18),
      child: Text(
        '连接配置保存到本机，令牌和自定义请求头由系统安全存储保存。此应用不提供联网搜索。',
        style: TextStyle(color: Colors.grey, fontSize: 12),
      ),
    ),
  ];
  List<Widget> _editor() => [
    TextButton.icon(
      onPressed: testing || saving
          ? null
          : () => setState(() => editing = null),
      icon: const Icon(Icons.arrow_back, size: 16),
      label: Text(ui(widget.agent.uiLanguage, '连接列表')),
    ),
    const SizedBox(height: 14),
    if (cloud) ...[
      Text(
        '${ui(widget.agent.uiLanguage, provider.name)} · ${image ? "Images API" : "Chat Completions"}',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      if (provider.hint != null)
        Text(ui(widget.agent.uiLanguage, provider.hint!)),
      const SizedBox(height: 16),
      _field(token, 'API Key', secret: true),
      SegmentedButton<String>(
        key: const Key('cloud-model-type'),
        segments: [
          ButtonSegment(
            value: 'chat',
            label: Text(ui(widget.agent.uiLanguage, '对话模型')),
          ),
          ButtonSegment(
            value: 'image',
            label: Text(ui(widget.agent.uiLanguage, '生图模型')),
          ),
        ],
        selected: {image ? 'image' : 'chat'},
        onSelectionChanged: testing || saving
            ? null
            : (v) => setState(() {
                manualImage = v.single == 'image';
                if (manualImage != isImageModelId(model.text)) {
                  model.text = manualImage
                      ? (provider.id == 'openai' ? 'gpt-image-1' : '')
                      : (provider.models.firstOrNull ?? '');
                }
                result = null;
              }),
      ),
      if (newModelType) const Text('模型类型已改变，保存时将新建连接，原连接会保留。'),
      if (image)
        const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text(
            '文生图使用 /images/generations，改图使用 /images/edits。服务地址保留到 API 根路径，例如 https://next-token.cc/v1。',
          ),
        ),
      const SizedBox(height: 16),
      _field(model, '模型 ID', hint: ui(widget.agent.uiLanguage, '可手动输入或选择下方模型')),
      if (!image && provider.models.isNotEmpty && models.isEmpty)
        Wrap(
          spacing: 8,
          runSpacing: 6,
          children: [
            for (final id in provider.models)
              ChoiceChip(
                label: Text(id),
                selected: model.text.trim() == id,
                onSelected: testing || saving
                    ? null
                    : (_) => setState(() {
                        model.text = id;
                        result = null;
                      }),
              ),
          ],
        ),
      const SizedBox(height: 16),
    ],
    if (inferenceMode == 'local')
      const Padding(
        padding: EdgeInsets.only(bottom: 16),
        child: Text('请先启动本机 GGUF 服务；使用 Chat Completions，模型请求串行执行，无需 API Key。'),
      ),
    _field(name, ui(widget.agent.uiLanguage, '连接名称'), hint: '例如：公司推理服务'),
    _field(
      address,
      ui(widget.agent.uiLanguage, '服务地址'),
      hint: cloud ? 'https://…/v1' : 'http://127.0.0.1:8000/v1',
    ),
    if (cloud && address.text.trim().startsWith('http://'))
      Text(
        ui(widget.agent.uiLanguage, 'HTTP 未加密，建议使用 HTTPS 保护密钥和数据。'),
        style: const TextStyle(color: Colors.deepOrange),
      ),
    if (cloud) ..._connectionTests(),
    if (!image) ..._protocolOptions(),
    if (!cloud) ..._connectionTests(),
    ..._generationOptions(),
  ];

  List<Widget> _protocolOptions() => [
    if (inferenceMode != 'local')
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(ui(widget.agent.uiLanguage, '支持图片识别（OCR）')),
        value: supportsVision,
        onChanged: testing || saving
            ? null
            : (v) => setState(() => supportsVision = v),
      ),
    if (!cloud || protocol != 'chat')
      DropdownButtonFormField<String>(
        dropdownColor: Colors.white,
        borderRadius: BorderRadius.circular(12),
        elevation: 4,
        style: const TextStyle(fontSize: 13, color: Color(0xFF252525)),
        value: protocol,
        decoration: const InputDecoration(labelText: '接口协议'),
        items: const [
          DropdownMenuItem(
            value: 'chat',
            child: Text('OpenAI 兼容 · Chat Completions'),
          ),
          DropdownMenuItem(
            value: 'rwkv',
            child: Text('RWKV Lightning CUDA · Batch'),
          ),
          DropdownMenuItem(
            value: 'python',
            child: Text('RWKV Lightning Python'),
          ),
        ],
        onChanged: testing
            ? null
            : (value) => setState(() => protocol = value!),
      ),
    const SizedBox(height: 16),
    if (protocol == 'chat' &&
        inferenceMode != 'local' &&
        (!cloud || provider.id != 'anthropic'))
      SwitchListTile(
        title: Text(ui(widget.agent.uiLanguage, 'JSON 输出模式')),
        subtitle: const Text('RWKV 模型默认开启，约束工具调用和结果格式。服务不支持时可关闭。'),
        value: jsonOutput ?? model.text.trim().toLowerCase().startsWith('rwkv'),
        onChanged: testing || saving
            ? null
            : (value) => setState(() => jsonOutput = value),
      ),
    if (protocol == 'chat' &&
        inferenceMode != 'local' &&
        (!cloud || provider.id == 'rwkv'))
      SwitchListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(ui(widget.agent.uiLanguage, '关闭模型深度思考')),
        subtitle: const Text('服务支持时，缩短开始输出正文前的等待。'),
        value: enableThinking == false,
        onChanged: testing || saving
            ? null
            : (value) => setState(() {
                enableThinking = value ? false : null;
                result = null;
              }),
      ),
    if (!cloud && inferenceMode != 'local')
      _field(token, 'API Key / Password', secret: true, hint: '留空使用环境变量'),
    if (inferenceMode != 'local')
      ExpansionTile(
        title: Text(ui(widget.agent.uiLanguage, '自定义请求头')),
        subtitle: const Text('Cloudflare Access 或其他网关认证'),
        children: [
          WindowsTextEditing(
            controller: headers,
            enabled: !testing && !saving,
            child: TextField(
              controller: headers,
              enabled: !testing && !saving,
              minLines: 2,
              maxLines: 5,
              decoration: const InputDecoration(
                hintText: 'CF-Access-Client-Id: …\nCF-Access-Client-Secret: …',
              ),
            ),
          ),
          const SizedBox(height: 16),
        ],
      ),
  ];

  List<Widget> _connectionTests() => [
    if (cloud && cloudLocked)
      Text(ui(widget.agent.uiLanguage, '离线或敏感会话中仅可保存配置。'))
    else if (cloud && widget.agent.inferenceRoute == 'edge') ...[
      Text(ui(widget.agent.uiLanguage, '全端侧已禁止外部请求。测试云端前请切换路由。')),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton(
          onPressed: widget.agent.busy || saving
              ? null
              : () => widget.agent.setInferenceRoute('hybrid'),
          child: Text(ui(widget.agent.uiLanguage, '切换到智能混合')),
        ),
      ),
    ],
    const SizedBox(height: 12),
    Wrap(
      spacing: 12,
      runSpacing: 8,
      children: [
        OutlinedButton.icon(
          onPressed: cannotTest ? null : () => test(false),
          icon: const Icon(Icons.sync),
          label: Text(ui(widget.agent.uiLanguage, '测试连接 / 获取模型')),
        ),
        OutlinedButton.icon(
          onPressed: cannotTest ? null : () => test(true),
          icon: const Icon(Icons.play_arrow_outlined),
          label: Text(ui(widget.agent.uiLanguage, image ? '测试生图' : '测试生成')),
        ),
      ],
    ),
    if (cloud && !image)
      Text(
        ui(widget.agent.uiLanguage, '部分服务不提供模型列表，可直接填写模型 ID 测试生成。测试生成可能产生费用。'),
        style: const TextStyle(fontSize: 12, color: Colors.grey),
      ),
    if (testing)
      const Padding(
        padding: EdgeInsets.all(12),
        child: LinearProgressIndicator(),
      ),
    if (result != null)
      Padding(
        padding: const EdgeInsets.symmetric(vertical: 14),
        child: SelectableText(
          '${result!['summary']}${result!['latencyMs'] != null ? ' · ${result!['latencyMs']} ms' : ''}',
          style: TextStyle(
            color: result!['ok'] == true ? Colors.teal : Colors.deepOrange,
          ),
        ),
      ),
    const SizedBox(height: 16),
    if (!cloud) _field(model, '模型名称（可选）', hint: '留空自动获取，或填写模型 ID'),
    if (models.isNotEmpty)
      DropdownButtonFormField<String>(
        dropdownColor: Colors.white,
        borderRadius: BorderRadius.circular(12),
        elevation: 4,
        style: const TextStyle(fontSize: 13, color: Color(0xFF252525)),
        value: models.contains(model.text) ? model.text : null,
        decoration: InputDecoration(
          labelText: ui(widget.agent.uiLanguage, '服务返回的模型'),
        ),
        isExpanded: true,
        items: models
            .map(
              (value) => DropdownMenuItem(
                value: value,
                child: Text(value, overflow: TextOverflow.ellipsis),
              ),
            )
            .toList(),
        onChanged: testing || saving
            ? null
            : (value) => setState(() {
                model.text = value!;
                result = null;
              }),
      ),
    const SizedBox(height: 12),
  ];

  Widget _requestTimeout() => DropdownButtonFormField<int>(
    key: const Key('model-request-timeout'),
    initialValue: requestTimeoutSeconds,
    decoration: InputDecoration(
      labelText: ui(widget.agent.uiLanguage, '单次请求超时'),
      helperText: image
          ? '包含上传、等待云端响应和下载时间。超时后不会自动重发。'
          : '包括服务端排队和完整生成，长回答或多角色分析建议至少 15 分钟',
      helperMaxLines: 2,
    ),
    items: {120, 300, 600, 900, 1800, 3600, requestTimeoutSeconds}
        .map(
          (seconds) => DropdownMenuItem(
            value: seconds,
            child: Text('${seconds ~/ 60} 分钟'),
          ),
        )
        .toList(),
    onChanged: testing || saving
        ? null
        : (value) => setState(() => requestTimeoutSeconds = value!),
  );

  List<Widget> _generationOptions() => [
    if (image) _requestTimeout(),
    if (!image)
      ExpansionTile(
        title: Text(ui(widget.agent.uiLanguage, '生成与并发参数')),
        initiallyExpanded: false,
        children: [
          WindowsTextEditing(
            controller: concurrency,
            enabled: inferenceMode != 'local' && !testing && !saving,
            child: TextField(
              key: const Key('model-concurrency'),
              controller: concurrency,
              keyboardType: TextInputType.number,
              enabled: inferenceMode != 'local' && !testing && !saving,
              decoration: InputDecoration(
                labelText: '并发模型请求',
                helperText: inferenceMode == 'local'
                    ? '本地模型当前固定为 1'
                    : '填写正整数，例如 4、6、8；实际并发受模型服务能力影响',
              ),
            ),
          ),
          const SizedBox(height: 16),
          WindowsTextEditing(
            controller: contextWindow,
            child: TextField(
              key: const Key('model-context-window'),
              controller: contextWindow,
              keyboardType: TextInputType.number,
              decoration: InputDecoration(
                labelText: ui(widget.agent.uiLanguage, '上下文窗口 Token（可选）'),
                helperText: '留空时优先读取服务报告的窗口，未知时按 32K 估算。文档过长将分批分析。',
                helperMaxLines: 2,
              ),
            ),
          ),
          const SizedBox(height: 16),
          DropdownButtonFormField<int>(
            dropdownColor: Colors.white,
            borderRadius: BorderRadius.circular(12),
            elevation: 4,
            style: const TextStyle(fontSize: 13, color: Color(0xFF252525)),
            value:
                [
                  1024,
                  2048,
                  4096,
                  8192,
                  16384,
                  32768,
                  65536,
                ].contains(maxTokens)
                ? maxTokens
                : 4096,
            decoration: InputDecoration(
              labelText: ui(widget.agent.uiLanguage, '单次最大输出 Token'),
              helperText: '分析文档时最多使用窗口的 1/4，给输入资料保留空间。',
            ),
            items: [1024, 2048, 4096, 8192, 16384, 32768, 65536]
                .map((n) => DropdownMenuItem(value: n, child: Text('$n')))
                .toList(),
            onChanged: (value) => setState(() => maxTokens = value!),
          ),
          const SizedBox(height: 12),
          _requestTimeout(),
          const SizedBox(height: 12),
          Text('温度：${temperature.toStringAsFixed(1)}'),
          Slider(
            value: temperature,
            min: 0,
            max: 2,
            divisions: 20,
            onChanged: (value) => setState(() => temperature = value),
          ),
          if (protocol == 'rwkv') ...[
            _field(stateId, 'State ID（已在服务器注册，可选）'),
            _field(adapterId, 'Adapter ID（已在服务器注册，可选）'),
          ],
        ],
      ),
    const SizedBox(height: 24),
    if (cloud)
      OutlinedButton(
        onPressed: testing || saving || widget.agent.busy
            ? null
            : () => save(activate: false),
        child: Text(ui(widget.agent.uiLanguage, '保存配置')),
      ),
    if (!cloud || !cloudLocked && (!cloudRouteEditor || image))
      FilledButton(
        onPressed: testing || saving || widget.agent.busy ? null : () => save(),
        child: Text(
          ui(
            widget.agent.uiLanguage,
            saving
                ? '正在保存…'
                : cloud
                ? '保存并切换到全云端'
                : '保存并使用',
          ),
        ),
      ),
    const SizedBox(height: 12),
    if (!image)
      const Text(
        '获取模型成功仅代表列表接口可达；“测试生成”会实际请求一次模型。',
        style: TextStyle(color: Colors.grey, fontSize: 12),
      ),
  ];
  bool get cannotTest =>
      testing ||
      saving ||
      (cloud && (cloudLocked || widget.agent.inferenceRoute == 'edge'));

  Widget _field(
    TextEditingController controller,
    String label, {
    String? hint,
    bool secret = false,
  }) => Padding(
    key: ObjectKey(controller),
    padding: const EdgeInsets.only(bottom: 16),
    child: WindowsTextEditing(
      controller: controller,
      enabled: !testing && !saving,
      child: TextField(
        controller: controller,
        onChanged: (_) => setState(() {
          result = null;
          if (controller == address || controller == token) models = [];
        }),
        enabled: !testing && !saving,
        obscureText: secret,
        decoration: InputDecoration(
          labelText: ui(widget.agent.uiLanguage, label),
          hintText: hint,
        ),
      ),
    ),
  );
}
