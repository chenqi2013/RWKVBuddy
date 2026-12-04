import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'agent_controller.dart';

Future<void> showBackendDeployment(
  BuildContext context,
  AgentController agent,
) => showDialog<void>(
  context: context,
  builder: (_) => Dialog(
    insetPadding: const EdgeInsets.all(24),
    child: SizedBox(
      width: 760,
      height: 820,
      child: BackendDeployment(agent: agent),
    ),
  ),
);

class BackendDeployment extends StatefulWidget {
  const BackendDeployment({super.key, required this.agent});
  final AgentController agent;
  @override
  State<BackendDeployment> createState() => _BackendDeploymentState();
}

class _BackendDeploymentState extends State<BackendDeployment> {
  final modelPath = TextEditingController();
  final visionPath = TextEditingController();
  final draftPath = TextEditingController();
  final runtimeArchive = TextEditingController();
  final runtimeFolder = TextEditingController();
  String runtimeMirror = 'auto';
  final downloadDirectory = TextEditingController();
  final proxy = TextEditingController();
  final model = TextEditingController(text: 'inkling-2-mini');
  String source = 'local';
  String mirror = 'modelscope';
  int contextSize = 65536, sessions = 2, cacheGB = 2;
  bool autoStart = true, draft = true;
  bool configureAccess = true;
  String error = '';
  @override
  void initState() {
    super.initState();
    final saved =
        widget.agent.backendState['plan'] ??
        widget.agent.backendState['config'];
    if (saved is Map) {
      modelPath.text = saved['modelPath'] as String? ?? '';
      visionPath.text = saved['visionPath'] as String? ?? '';
      draftPath.text = saved['draftPath'] as String? ?? '';
      model.text = saved['model'] as String? ?? 'inkling-2-mini';
      contextSize = (saved['context'] as num? ?? 65536).toInt();
      sessions = (saved['sessions'] as num? ?? 2).toInt();
      cacheGB = (saved['cacheGB'] as num? ?? 2).toInt();
      autoStart = saved['autoStart'] != false;
      draft = saved['draftEnabled'] != false;
      if (saved['source'] == 'download' || saved['source'] == 'local')
        source = saved['source'] as String;
      if (saved['mirror'] is String) mirror = saved['mirror'] as String;
      if (saved['draft'] is bool) draft = saved['draft'] as bool;
      downloadDirectory.text = saved['downloadDirectory'] as String? ?? '';
      runtimeArchive.text = saved['runtimeArchive'] as String? ?? '';
      runtimeFolder.text = saved['runtimeFolder'] as String? ?? '';
      runtimeMirror = saved['runtimeMirror'] as String? ?? 'auto';
      proxy.text = saved['proxy'] as String? ?? '';
      configureAccess = saved['configureAccess'] != false;
    }
  }

  @override
  void dispose() {
    for (final controller in [
      modelPath,
      visionPath,
      draftPath,
      runtimeArchive,
      runtimeFolder,
      downloadDirectory,
      proxy,
      model,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> pick(
    TextEditingController controller, {
    bool zip = false,
  }) async {
    final file = await openFile(
      acceptedTypeGroups: [
        XTypeGroup(
          label: zip ? 'Gufo 安装包' : 'GGUF 模型',
          extensions: [zip ? 'zip' : 'gguf'],
        ),
      ],
    );
    if (file != null && mounted) setState(() => controller.text = file.path);
  }

  Future<void> command(String type) async {
    setState(() => error = '');
    try {
      await widget.agent.backendCommand(
        type,
        options: type == 'backend.deploy'
            ? {
                'source': source,
                'mirror': mirror,
                'draft': draft,
                'modelPath': modelPath.text.trim(),
                'visionPath': visionPath.text.trim(),
                'draftPath': draftPath.text.trim(),
                'runtimeArchive': runtimeArchive.text.trim(),
                'runtimeFolder': runtimeFolder.text.trim(),
                'runtimeMirror': runtimeMirror,
                'downloadDirectory': downloadDirectory.text.trim(),
                'configureAccess': configureAccess,
                'proxy': proxy.text.trim(),
                'model': source == 'download'
                    ? 'inkling-2-mini'
                    : model.text.trim(),
                'context': contextSize,
                'sessions': sessions,
                'cacheGB': cacheGB,
                'autoStart': autoStart,
              }
            : null,
      );
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    }
  }

  String bytes(num value) => '${(value / 1073741824).toStringAsFixed(2)} GB';
  Widget fileField(
    String label,
    TextEditingController controller, {
    bool optional = false,
    bool zip = false,
    bool enabled = true,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      controller: controller,
      enabled: enabled,
      decoration: InputDecoration(
        labelText: label,
        hintText: optional ? '可选；模型组件也可放到主模型同目录' : '请选择文件',
        border: const OutlineInputBorder(),
        isDense: true,
        suffixIcon: IconButton(
          tooltip: '选择$label',
          onPressed: enabled ? () => pick(controller, zip: zip) : null,
          icon: const Icon(Icons.folder_open_outlined),
        ),
      ),
    ),
  );
  Widget selectInt(
    String label,
    int value,
    List<int> values,
    void Function(int) changed,
    bool enabled, {
    String Function(int)? title,
  }) {
    final choices = {...values, value}.toList()..sort();
    return DropdownButtonFormField<int>(
      initialValue: value,
      decoration: InputDecoration(
        labelText: label,
        border: const OutlineInputBorder(),
        isDense: true,
      ),
      items: choices
          .map(
            (number) => DropdownMenuItem(
              value: number,
              child: Text(title?.call(number) ?? '$number'),
            ),
          )
          .toList(),
      onChanged: enabled ? (value) => setState(() => changed(value!)) : null,
    );
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: widget.agent,
    builder: (context, _) {
      final agent = widget.agent;
      final state = agent.backendState;
      final busy = agent.backendOperation || state['busy'] == true;
      final enabled = agent.connected && !agent.busy && !busy;
      final supported = state['supported'] != false;
      final ready = state['status'] == 'ready';
      final progress = state['progress'] is Map
          ? state['progress'] as Map
          : null;
      final total = progress?['total'] as num?;
      final done = progress?['bytes'] as num? ?? 0;
      final fraction = total != null && total > 0
          ? (done / total).clamp(0.0, 1.0)
          : null;
      final color = ready
          ? Colors.green
          : state['status'] == 'failed'
          ? Colors.red
          : busy
          ? Colors.blue
          : Colors.grey;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(24, 16, 12, 8),
            child: Row(
              children: [
                const Icon(Icons.install_desktop_outlined),
                const SizedBox(width: 10),
                const Expanded(
                  child: Text(
                    '部署本机推理',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  tooltip: '关闭（后台操作继续）',
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                const Text(
                  '模型在这台电脑运行。首次部署后，打开应用即可使用；关闭应用时停止推理，模型文件会保留。已有 Gufo API 启动器时，请先退出再部署。',
                ),
                const SizedBox(height: 12),
                if (!supported)
                  const Text(
                    '一键部署目前支持 Windows x64。',
                    style: TextStyle(color: Colors.red),
                  ),
                if (state['memoryGB'] != null)
                  Text(
                    '本机内存 ${state['memoryGB']} GB · 当前可用约 ${state['freeMemoryGB']} GB',
                    style: const TextStyle(color: Colors.grey),
                  ),
                const SizedBox(height: 16),
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    border: Border.all(color: color),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Icon(
                            ready
                                ? Icons.check_circle_outline
                                : busy
                                ? Icons.hourglass_top
                                : Icons.info_outline,
                            color: color,
                            size: 20,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              state['message'] as String? ?? '尚未部署本机推理',
                              key: const Key('backend-status'),
                            ),
                          ),
                        ],
                      ),
                      if (busy) ...[
                        const SizedBox(height: 12),
                        LinearProgressIndicator(value: fraction),
                        if (progress != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 8),
                            child: Text(
                              '${bytes(done)}${total != null ? ' / ${bytes(total)}' : ''}',
                            ),
                          ),
                      ],
                      if (ready) ...[
                        const SizedBox(height: 8),
                        Text(
                          agent.usesManagedBackend
                              ? '已自动配置为当前模型服务，可以返回聊天。'
                              : '本机推理已就绪，点击“启动并使用”可切换到此服务。',
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(height: 20),
                SegmentedButton<String>(
                  segments: const [
                    ButtonSegment(
                      value: 'local',
                      label: Text('选择本地模型'),
                      icon: Icon(Icons.folder_open_outlined),
                    ),
                    ButtonSegment(
                      value: 'download',
                      label: Text('网络下载模型'),
                      icon: Icon(Icons.download_outlined),
                    ),
                  ],
                  selected: {source},
                  onSelectionChanged: enabled
                      ? (values) => setState(() => source = values.single)
                      : null,
                ),
                const SizedBox(height: 20),
                if (source == 'local') ...[
                  fileField('主模型（GGUF）', modelPath, enabled: enabled),
                  const Text(
                    'Inkling-2-Mini 会自动查找同目录的 mmproj-BF16.gguf（图片 OCR）及 dspark-Inkling-2-Mini-Q8_0.gguf（加速）。也可以在高级设置中指定。',
                    style: TextStyle(color: Colors.grey),
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('启用同目录草稿模型加速（如有）'),
                    value: draft,
                    onChanged: enabled
                        ? (value) => setState(() => draft = value!)
                        : null,
                  ),
                ] else ...[
                  const Text(
                    'Inkling-2-Mini · Q4_K_XL · 支持图片 OCR',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    '主模型及图片组件约 18.3 GB，草稿模型另需约 0.5 GB。推理组件约 350 MB，安装后请预留至少 22 GB 磁盘空间。支持中断后续传。',
                  ),
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    initialValue: mirror,
                    decoration: const InputDecoration(
                      labelText: '模型下载源',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'modelscope',
                        child: Text('ModelScope'),
                      ),
                      DropdownMenuItem(value: 'hfmirror', child: Text('HF 镜像')),
                      DropdownMenuItem(
                        value: 'huggingface',
                        child: Text('Hugging Face'),
                      ),
                    ],
                    onChanged: enabled
                        ? (value) => setState(() => mirror = value!)
                        : null,
                  ),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('同时下载草稿模型以加速生成'),
                    value: draft,
                    onChanged: enabled
                        ? (value) => setState(() => draft = value!)
                        : null,
                  ),
                  TextField(
                    controller: downloadDirectory,
                    enabled: enabled,
                    decoration: InputDecoration(
                      labelText: '模型保存文件夹（可选）',
                      hintText: '默认保存在应用数据目录',
                      border: const OutlineInputBorder(),
                      isDense: true,
                      suffixIcon: IconButton(
                        tooltip: '选择模型保存文件夹',
                        onPressed: enabled
                            ? () async {
                                final path = await getDirectoryPath();
                                if (path != null && mounted)
                                  setState(() => downloadDirectory.text = path);
                              }
                            : null,
                        icon: const Icon(Icons.folder_open_outlined),
                      ),
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('高级设置'),
                  children: [
                    const SizedBox(height: 8),
                    if (source == 'local') ...[
                      TextField(
                        controller: model,
                        enabled: enabled,
                        decoration: const InputDecoration(
                          labelText: '模型名称',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 12),
                      fileField(
                        '图片识别组件',
                        visionPath,
                        optional: true,
                        enabled: enabled,
                      ),
                      fileField(
                        '草稿模型',
                        draftPath,
                        optional: true,
                        enabled: enabled,
                      ),
                    ],
                    Row(
                      children: [
                        Expanded(
                          child: selectInt(
                            '上下文',
                            contextSize,
                            [32768, 65536, 131072, 262144],
                            (v) => contextSize = v,
                            enabled,
                            title: (n) => '${n ~/ 1024}K',
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: selectInt(
                            '并发数',
                            sessions,
                            [1, 2, 3, 4, 7],
                            (v) => sessions = v,
                            enabled,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: selectInt(
                            '内存缓存',
                            cacheGB,
                            [0, 2, 4, 8, 12],
                            (v) => cacheGB = v,
                            enabled,
                            title: (n) => '$n GB',
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    const Text(
                      '默认 64K、2 路并发、2 GB 缓存。调大上下文或并发会增加内存占用和发热；低内存电脑可先选 32K、1 路。',
                      style: TextStyle(color: Colors.grey),
                    ),
                    const SizedBox(height: 16),
                    fileField(
                      'Gufo 官方安装包（ZIP，可选）',
                      runtimeArchive,
                      zip: true,
                      optional: true,
                      enabled: enabled,
                    ),
                    TextField(
                      controller: runtimeFolder,
                      enabled: enabled,
                      decoration: InputDecoration(
                        labelText: '已有 Gufo 组件文件夹（可选）',
                        hintText: '包含 gufo.exe 和配套 DLL 的文件夹',
                        isDense: true,
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          tooltip: '选择已有 Gufo 组件文件夹',
                          icon: const Icon(Icons.folder_open_outlined),
                          onPressed: enabled
                              ? () async {
                                  final path = await getDirectoryPath();
                                  if (path != null && mounted)
                                    setState(() => runtimeFolder.text = path);
                                }
                              : null,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    DropdownButtonFormField<String>(
                      initialValue: runtimeMirror,
                      decoration: const InputDecoration(
                        labelText: '推理组件下载源',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                      items: const [
                        DropdownMenuItem(
                          value: 'auto',
                          child: Text('自动（优先本机，其次镜像，失败转官方）'),
                        ),
                        DropdownMenuItem(
                          value: 'mirror',
                          child: Text('GitHub 镜像（GHFast）'),
                        ),
                        DropdownMenuItem(
                          value: 'github',
                          child: Text('官方 GitHub'),
                        ),
                      ],
                      onChanged: enabled
                          ? (value) => setState(() => runtimeMirror = value!)
                          : null,
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      '优先查找本机已有的 Gufo 0.38.1 安装包或完整组件，校验后复用；找不到才下载。组件下载源与模型下载源分别设置，下载文件均校验 SHA-256。',
                      style: TextStyle(color: Colors.grey),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: proxy,
                      enabled: enabled,
                      decoration: const InputDecoration(
                        labelText: '下载代理（可选）',
                        hintText: 'http://127.0.0.1:7890',
                        border: OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('下次打开应用时自动启动此后端'),
                  subtitle: const Text('部署时保存；仅在当前选择本机 Gufo 服务时启动。'),
                  value: autoStart,
                  onChanged: enabled
                      ? (value) => setState(() => autoStart = value!)
                      : null,
                ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('配置 Windows 本机访问权限'),
                  subtitle: const Text('首次部署可能需要管理员确认，仅允许这台电脑访问模型。'),
                  value: configureAccess,
                  onChanged: enabled
                      ? (value) => setState(() => configureAccess = value!)
                      : null,
                ),
                if (state['config'] != null)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton.icon(
                      onPressed: enabled
                          ? () => command('backend.repair')
                          : null,
                      icon: const Icon(Icons.admin_panel_settings_outlined),
                      label: const Text('修复本机访问权限'),
                    ),
                  ),
                if (state['root'] != null)
                  SelectableText(
                    '部署位置：${state['root']}',
                    style: const TextStyle(fontSize: 12, color: Colors.grey),
                  ),
                if (error.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: SelectableText(
                      error,
                      style: const TextStyle(color: Colors.red),
                    ),
                  ),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  title: const Text('运行日志'),
                  children: [
                    Container(
                      width: double.infinity,
                      constraints: const BoxConstraints(maxHeight: 240),
                      padding: const EdgeInsets.all(12),
                      color: const Color(0xFF171717),
                      child: SingleChildScrollView(
                        reverse: true,
                        child: SelectableText(
                          state['logs'] as String? ?? '暂无日志',
                          style: const TextStyle(
                            fontFamily: 'Consolas',
                            fontSize: 12,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.all(16),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 12,
              runSpacing: 8,
              children: [
                if (busy)
                  OutlinedButton(
                    onPressed: () => agent.cancelBackendOperation(),
                    child: const Text('取消操作'),
                  ),
                if (!busy && ready)
                  OutlinedButton(
                    onPressed: enabled ? () => command('backend.stop') : null,
                    child: const Text('停止推理'),
                  ),
                if (!busy && state['config'] != null)
                  OutlinedButton(
                    onPressed: enabled ? () => command('backend.start') : null,
                    child: const Text('启动并使用'),
                  ),
                FilledButton.icon(
                  key: const Key('deploy-backend'),
                  onPressed: enabled && supported
                      ? () => command('backend.deploy')
                      : null,
                  icon: const Icon(Icons.rocket_launch_outlined, size: 18),
                  label: Text(ready ? '应用设置并重新启动' : '一键部署并使用'),
                ),
              ],
            ),
          ),
        ],
      );
    },
  );
}
