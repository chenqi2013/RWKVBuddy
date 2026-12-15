import 'package:flutter/material.dart';
import 'agent_controller.dart';
import 'workspace_language.dart';

class WorkerRoutingPanel extends StatefulWidget {
  const WorkerRoutingPanel({super.key, required this.agent});
  final AgentController agent;
  @override
  State<WorkerRoutingPanel> createState() => _WorkerRoutingPanelState();
}

class _WorkerRoutingPanelState extends State<WorkerRoutingPanel> {
  bool detecting = false;
  String error = '';
  Future<void> detect() async {
    setState(() {
      detecting = true;
      error = '';
    });
    try {
      await widget.agent.detectWorker();
    } catch (failure) {
      if (mounted) setState(() => error = failure.toString());
    } finally {
      if (mounted) setState(() => detecting = false);
    }
  }

  Future<void> edit() async {
    final profile = widget.agent.workerConnection ?? {};
    final address = TextEditingController(
      text: profile['baseUrl'] as String? ?? 'http://127.0.0.1:7861/v1',
    );
    final model = TextEditingController(
      text: profile['model'] as String? ?? 'rwkv-g1n-7b-4119',
    );
    final key = TextEditingController(text: profile['apiKey'] as String? ?? '');
    String message = '';
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, updateDialog) => AlertDialog(
          title: const Text('RWKV 网页生成连接'),
          content: SizedBox(
            width: 460,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: address,
                  decoration: const InputDecoration(
                    labelText: '服务地址（支持 /v1/completions 续写）',
                  ),
                ),
                TextField(
                  controller: model,
                  decoration: const InputDecoration(labelText: '网页生成模型名称'),
                ),
                TextField(
                  controller: key,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'API Key（可选）'),
                ),
                if (message.isNotEmpty)
                  Text(message, style: const TextStyle(color: Colors.red)),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: Text(ui(widget.agent.uiLanguage, '取消')),
            ),
            FilledButton(
              onPressed: () async {
                final uri = Uri.tryParse(address.text.trim());
                if (uri == null ||
                    !['http', 'https'].contains(uri.scheme) ||
                    uri.host.isEmpty ||
                    uri.userInfo.isNotEmpty ||
                    uri.hasQuery ||
                    uri.hasFragment ||
                    model.text.trim().isEmpty) {
                  updateDialog(() => message = '请填写有效服务地址和模型名称');
                  return;
                }
                try {
                  await widget.agent.saveConnection({
                    'id': 'rwkv-subtasks',
                    'name': 'RWKV 网页生成',
                    'baseUrl': address.text.trim(),
                    'model': model.text.trim(),
                    'apiKey': key.text,
                    'protocol': 'chat',
                    'inferenceMode': 'online',
                    'concurrency': profile['workerConcurrency'] ?? 6,
                    'workerConcurrency': profile['workerConcurrency'] ?? 6,
                    'workerTransport': 'chat',
                    'workerBatch': true,
                    'htmlRenderer': true,
                    'htmlTransport': 'completions',
                  }, activate: false);
                  widget.agent.configureWorker(true, 'rwkv-subtasks');
                  if (dialogContext.mounted) Navigator.pop(dialogContext);
                } catch (failure) {
                  if (dialogContext.mounted)
                    updateDialog(() => message = failure.toString());
                }
              },
              child: const Text('保存并启用'),
            ),
          ],
        ),
      ),
    );
    // Dialog route disposal finishes after its closing animation.
    await Future<void>.delayed(const Duration(milliseconds: 300));
    address.dispose();
    model.dispose();
    key.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final agent = widget.agent, profile = widget.agent.htmlConnection;
    return Card(
      child: ExpansionTile(
        title: Text(
          ui(
            agent.uiLanguage,
            agent.inferenceRoute == 'edge' ? 'Inkling 分析与 RWKV 网页' : '分析与网页生成',
          ),
        ),
        subtitle: Text(
          agent.delegateToRwkv
              ? ui(agent.uiLanguage, '已启用：主模型完成分析，RWKV 制作 HTML 网页')
              : ui(agent.uiLanguage, '配置用于 HTML 排版的 RWKV 模型'),
        ),
        initiallyExpanded: agent.delegateToRwkv,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SwitchListTile(
                  key: const Key('rwkv-delegation-switch'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(ui(widget.agent.uiLanguage, '根据问题按需生成网页')),
                  subtitle: Text(
                    '主模型判断本轮是否需要网页；需要时根据完整回答生成 ${agent.htmlPageCount} 个网页，普通问答直接回复。',
                  ),
                  value: agent.delegateToRwkv,
                  onChanged:
                      agent.busy || (profile == null && !agent.delegateToRwkv)
                      ? null
                      : (enabled) => agent.configureWorker(
                          enabled,
                          agent.workerConnectionId,
                        ),
                ),
                const SizedBox(height: 12),
                SwitchListTile(
                  key: const Key('html-bind-data'),
                  contentPadding: EdgeInsets.zero,
                  title: Text(ui(widget.agent.uiLanguage, '保留原文数据与真实图表')),
                  subtitle: const Text(
                    '文档解读保留回答中的章节、步骤和表格。数据报告保留原始数值和单位，按实际数据绘图。网页模型只负责排版。',
                  ),
                  value: agent.htmlBindData,
                  onChanged: agent.busy ? null : agent.setHtmlBindData,
                ),
                const SizedBox(height: 12),
                InputDecorator(
                  decoration: const InputDecoration(
                    labelText: '网页生成数量',
                    helperText: '默认 1 个，可选择 1–5 个；自动保存，下次生成或重试时生效。',
                    helperMaxLines: 2,
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<int>(
                      key: const Key('html-page-count'),
                      value: agent.htmlPageCount,
                      isExpanded: true,
                      isDense: true,
                      items: [
                        for (var count = 1; count <= 5; count++)
                          DropdownMenuItem(
                            value: count,
                            child: Text('$count 个网页'),
                          ),
                      ],
                      onChanged: agent.busy
                          ? null
                          : (value) {
                              if (value != null) agent.setHtmlPageCount(value);
                            },
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                InputDecorator(
                  decoration: const InputDecoration(
                    labelText: '模型输出长度上限',
                    helperText:
                        '默认 8000 字符。数据报告只生成简短布局，原文和图表本机填入、不计模型输出；自由网页按整页限制。',
                    helperMaxLines: 3,
                  ),
                  child: DropdownButtonHideUnderline(
                    child: DropdownButton<int>(
                      key: const Key('html-max-characters'),
                      value: agent.htmlMaxCharacters,
                      isExpanded: true,
                      isDense: true,
                      items: [
                        for (final limit in htmlCharacterLimits)
                          DropdownMenuItem(
                            value: limit,
                            child: Text('$limit 字符'),
                          ),
                      ],
                      onChanged: agent.busy
                          ? null
                          : (value) {
                              if (value != null) {
                                agent.setHtmlMaxCharacters(value);
                              }
                            },
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text('主模型：${agent.taskConfig['model'] ?? '尚未选择'}'),
                if (profile != null)
                  Text('网页模型：${profile['model']} · ${profile['baseUrl']}'),
                const SizedBox(height: 8),
                Text(
                  '网页模板：蓝白分析看板 · 正文优先 · 精简 CSS · 保留趋势图\n端侧：Temperature 1 · Top K 500 · Top P 0.5\n云端：Temperature 0.2 · Top P 0.9 · 关闭思考与重复惩罚\n本次上限 ${agent.htmlMaxCharacters} 字符；Token 预算随长度调整，智能混合按任务难度选择位置。',
                  style: TextStyle(fontSize: 12),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      key: const Key('detect-rwkv-worker'),
                      onPressed: agent.busy || detecting || !agent.connected
                          ? null
                          : detect,
                      icon: const Icon(Icons.search),
                      label: Text(detecting ? '正在检测…' : '检测本机 RWKV 并启用'),
                    ),
                    TextButton(
                      onPressed: agent.busy || detecting ? null : edit,
                      child: const Text('手动配置'),
                    ),
                  ],
                ),
                if (error.isNotEmpty)
                  SelectableText(
                    error,
                    style: const TextStyle(color: Colors.red),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
