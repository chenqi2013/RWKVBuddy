import 'dart:convert';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'agent_controller.dart';
import 'workspace_language.dart';

class ToolApproval extends StatelessWidget {
  const ToolApproval({super.key, required this.agent, required this.request});
  final AgentController agent;
  final Json request;

  @override
  Widget build(BuildContext context) {
    final external = (request['name'] as String).startsWith('mcp.');
    return AlertDialog(
      icon: const Icon(Icons.gpp_maybe_outlined, color: Color(0xffb35328)),
      title: Text(
        '${ui(agent.uiLanguage, '安全确认')} · ${ui(agent.uiLanguage, request['action'])}',
      ),
      content: SizedBox(
        width: 540,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                '工具  ${request['name']}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              const SizedBox(height: 8),
              SelectableText('${request['target']}'),
              const SizedBox(height: 12),
              Text(
                external
                    ? ui(
                        agent.uiLanguage,
                        '下列参数会发送到此服务，可能修改外部数据。仅在信任服务且参数符合预期时允许。',
                      )
                    : ui(
                        agent.uiLanguage,
                        '请核对文件路径和操作内容。覆盖将替换原文，删除会将原文件改名暂存到同一目录。',
                      ),
              ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                color: const Color(0xfff5f6f8),
                child: SelectableText(
                  const JsonEncoder.withIndent('  ').convert(request['args']),
                  style: const TextStyle(fontSize: 13),
                ),
              ),
              const SizedBox(height: 12),
              Text(ui(agent.uiLanguage, '仅对本次操作生效，2 分钟未确认将自动拒绝。')),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => agent.decideTool(request, false),
          child: Text(ui(agent.uiLanguage, '拒绝')),
        ),
        FilledButton(
          onPressed: () => agent.decideTool(request, true),
          child: Text(ui(agent.uiLanguage, '仅允许本次')),
        ),
      ],
    );
  }
}

class ExternalToolsDialog extends StatefulWidget {
  const ExternalToolsDialog({super.key, required this.agent});
  final AgentController agent;
  @override
  State<ExternalToolsDialog> createState() => _ExternalToolsDialogState();
}

class _ExternalToolsDialogState extends State<ExternalToolsDialog> {
  late final agent = widget.agent;
  late final profiles = Json.from(agent.mcpProfiles);
  late final profile = TextEditingController(
    text:
        profiles.keys.where((k) => profiles[k] == agent.toolUrl).firstOrNull ??
        '',
  );
  late final url = TextEditingController(text: agent.toolUrl);
  late final token = TextEditingController(text: agent.toolToken);
  late String folder = agent.toolFolder;
  late bool local = agent.useFolder, remote = agent.useMcp;
  bool testing = false;
  String status = '';
  bool ok = false;
  @override
  void dispose() {
    profile.dispose();
    url.dispose();
    token.dispose();
    super.dispose();
  }

  Future<void> _pick() async {
    final path = await getDirectoryPath(confirmButtonText: '授权此文件夹');
    if (!mounted || path == null) return;
    setState(() {
      folder = path;
      local = true;
      status = '';
    });
  }

  Future<void> _apply(bool save) async {
    if (testing) return;
    setState(() {
      testing = true;
      status = '';
      ok = false;
    });
    try {
      if (local && folder.isEmpty) throw const FormatException('请选择要授权的知识库文件夹');
      if (remote && url.text.trim().isEmpty) {
        throw const FormatException('请填写 MCP 服务地址');
      }
      if (local || remote) {
        final result = await agent.checkTools({
          if (local) 'folder': folder,
          if (remote) 'url': url.text.trim(),
          if (remote) 'token': token.text.trim(),
        });
        if (result['ok'] != true) {
          throw StateError(result['summary'] as String? ?? '连接失败');
        }
        if (!mounted) return;
        final names = result['tools'] as List;
        status = '已发现 ${names.length} 个工具\n${names.join('、')}';
        ok = true;
      }
      if (save && mounted && !agent.busy) {
        if (remote)
          profiles[profile.text.trim().isEmpty
              ? url.text.trim()
              : profile.text.trim()] = url.text
              .trim();
        agent.mcpProfiles = profiles;
        agent.useFolder = local;
        agent.useMcp = remote;
        agent.toolFolder = folder;
        // Persist only a successfully checked endpoint. Tokens remain in memory.
        if (remote || url.text.trim().isEmpty) agent.toolUrl = url.text.trim();
        agent.toolToken = remote ? token.text.trim() : '';
        agent.update();
        await agent.savePreferences();
        if (mounted) Navigator.pop(context);
      }
    } catch (e) {
      status = '操作失败  $e';
    } finally {
      if (mounted) {
        setState(() {
          testing = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(ui(agent.uiLanguage, '外部工具')),
    content: SizedBox(
      width: 570,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              ui(
                agent.uiLanguage,
                '只对当前对话启用。切换任务后自动关闭。工具结果会交给当前路由选择的模型，使用云端时请确认资料可外发。',
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(ui(agent.uiLanguage, '本地知识库与文件')),
              subtitle: Text(
                ui(
                  agent.uiLanguage,
                  '检索和读取 UTF-8 文本，支持 TXT、MD、CSV、TSV，单个文件最多 1 MB。',
                ),
              ),
              value: local,
              onChanged: testing
                  ? null
                  : (v) => setState(() {
                      local = v;
                      status = '';
                    }),
            ),
            OutlinedButton.icon(
              onPressed: testing ? null : _pick,
              icon: const Icon(Icons.folder_open_outlined),
              label: Text(
                folder.isEmpty ? '选择授权文件夹' : folder,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            const SizedBox(height: 12),
            const Divider(),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                ui(
                  agent.uiLanguage,
                  agent.inferenceRoute == 'edge'
                      ? 'MCP 服务（仅本地模式已禁用）'
                      : 'MCP 服务',
                ),
              ),
              subtitle: Text(
                ui(agent.uiLanguage, '使用 Streamable HTTP 连接外部数据、知识库或桌面工具。'),
              ),
              value: remote,
              onChanged: testing || agent.inferenceRoute == 'edge'
                  ? null
                  : (v) => setState(() {
                      remote = v;
                      status = '';
                    }),
            ),
            if (remote) ...[
              Wrap(
                spacing: 5,
                children: [
                  for (final key in profiles.keys)
                    InputChip(
                      label: Text(key),
                      selected: key == profile.text,
                      onPressed: testing
                          ? null
                          : () => setState(() {
                              profile.text = key;
                              url.text = profiles[key];
                              token.clear();
                              status = '';
                            }),
                      onDeleted: testing
                          ? null
                          : () => setState(() {
                              profiles.remove(key);
                              if (profile.text == key) {
                                profile.clear();
                                url.clear();
                                token.clear();
                                remote = false;
                              }
                              status = '';
                            }),
                    ),
                ],
              ),
              TextField(
                controller: profile,
                enabled: !testing,
                decoration: InputDecoration(
                  labelText: ui(agent.uiLanguage, '连接名称（同名更新）'),
                ),
              ),
              TextField(
                controller: url,
                enabled: !testing,
                autocorrect: false,
                onChanged: (_) {
                  token.clear();
                  setState(() => status = '');
                },
                decoration: InputDecoration(
                  labelText: ui(agent.uiLanguage, 'HTTPS 或本机 HTTP 地址'),
                  hintText: 'http://127.0.0.1:8080/mcp',
                ),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: token,
                enabled: !testing,
                obscureText: true,
                enableSuggestions: false,
                autocorrect: false,
                onChanged: (_) => setState(() => status = ''),
                decoration: InputDecoration(
                  labelText: ui(agent.uiLanguage, 'Bearer Token（可选，仅本次运行有效）'),
                ),
              ),
            ],
            const SizedBox(height: 16),
            Text(
              ui(
                    agent.uiLanguage,
                    '新建、覆盖、删除、用记事本打开文件，以及每次 MCP 工具调用，都会单独请求确认。',
                  ) +
                  ' ' +
                  ui(agent.uiLanguage, '群聊仅由最终答复成员调用。'),
              style: const TextStyle(fontSize: 13, color: Color(0xff83643a)),
            ),
            if (testing) const LinearProgressIndicator(),
            if (status.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: SelectableText(
                  status,
                  style: TextStyle(color: ok ? Colors.teal : Colors.red),
                ),
              ),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: testing || (!local && !remote) ? null : () => _apply(false),
        child: Text(ui(agent.uiLanguage, '测试并列出工具')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(ui(agent.uiLanguage, '取消')),
      ),
      FilledButton(
        onPressed: testing ? null : () => _apply(true),
        child: Text(ui(agent.uiLanguage, local || remote ? '应用到当前对话' : '关闭工具')),
      ),
    ],
  );
}
