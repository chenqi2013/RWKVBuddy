import 'dart:convert';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'agent_controller.dart';
import 'workspace_language.dart';

// A plugin package only declares a connector. It cannot install code or credentials.
Json parseMcpManifest(String contents) {
  final m = jsonDecode(contents);
  if (m is! Json ||
      m['name'] is! String ||
      m['url'] is! String ||
      m.keys.any((k) => !['name', 'url', 'transport'].contains(k)) ||
      (m['transport'] ?? 'streamable-http') != 'streamable-http') {
    throw const FormatException('只支持 name、url 和可选 transport 字段，请勿导入命令或密钥');
  }
  final name = (m['name'] as String).trim();
  final url = (m['url'] as String).trim();
  final uri = Uri.tryParse(url);
  if (name.isEmpty ||
      name.length > 64 ||
      name == AgentController.statisticsId ||
      RegExp(r'[\x00-\x1f]').hasMatch(name) ||
      url.length > 2048 ||
      uri == null ||
      uri.host.isEmpty ||
      uri.hasFragment ||
      uri.hasQuery ||
      uri.userInfo.isNotEmpty ||
      !(uri.scheme == 'https' ||
          uri.scheme == 'http' &&
              ['localhost', '127.0.0.1', '::1'].contains(uri.host))) {
    throw const FormatException('请填写有效名称和 HTTPS 或本机 HTTP 地址，地址中不可包含凭据和查询参数');
  }
  return {'name': name, 'url': url};
}

class ToolApproval extends StatelessWidget {
  const ToolApproval({super.key, required this.agent, required this.request});
  final AgentController agent;
  final Json request;

  @override
  Widget build(BuildContext context) {
    if (request['name'] == 'image.videoFrames') return _videoFrames();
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
                request['action'] == '调用本机统计工具'
                    ? ui(agent.uiLanguage, '仅在本机计算，请核对下列数字。')
                    : external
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

  Widget _videoFrames() {
    final frames = (request['frames'] as List).cast<Json>();
    return AlertDialog(
      title: Text('确认上传 ${frames.length} 张视频关键帧？'),
      content: SizedBox(
        width: 600,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '将向 ${request['target']} 的 ${request['model']} 发送以下画面和描述，生成 1 张图片，可能产生费用。原视频和音频保留在本机。',
              ),
              const SizedBox(height: 14),
              Wrap(
                spacing: 10,
                runSpacing: 10,
                children: [
                  for (final (index, frame) in frames.indexed)
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Image.memory(
                          base64Decode(frame['preview']),
                          width: 172,
                          height: 112,
                          fit: BoxFit.contain,
                        ),
                        Text(
                          '图 ${index + 1} · ${frame['seconds']} 秒',
                          style: const TextStyle(fontSize: 12),
                        ),
                      ],
                    ),
                ],
              ),
              const Divider(height: 24),
              SelectableText(
                request['prompt'],
                style: const TextStyle(fontSize: 13),
              ),
              const SizedBox(height: 12),
              const Text(
                '请核对画面中的人脸和隐私信息。2 分钟未确认将自动取消。',
                style: TextStyle(fontSize: 12),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => agent.decideTool(request, false),
          child: const Text('取消上传'),
        ),
        FilledButton(
          onPressed: () => agent.decideTool(request, true),
          child: const Text('确认上传并生图'),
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
  late bool stats = agent.useStatistics;
  bool get installed =>
      profiles[AgentController.statisticsId] == AgentController.statisticsId;
  String t(String s) => ui(agent.uiLanguage, s);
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

  Future<void> _plugins({bool remove = false, bool importFile = false}) async {
    if (testing || agent.busy) return;
    setState(() {
      testing = true;
      status = '';
      ok = false;
    });
    try {
      String name = AgentController.statisticsId, address = name;
      if (importFile) {
        final file = await openFile(
          acceptedTypeGroups: const [
            XTypeGroup(label: 'MCP', extensions: ['json']),
          ],
        );
        if (!mounted || file == null) return;
        if (await file.length() > 16384)
          throw const FormatException('MCP 配置文件过大');
        final m = parseMcpManifest(await file.readAsString());
        name = m['name'];
        address = m['url'];
        if (!mounted) return;
        final approved = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: Text(
              t(profiles.containsKey(name) ? '更新 MCP 插件' : '安装 MCP 插件'),
            ),
            content: SelectableText(
              '$name\n$address\n\n${t("只导入连接配置，不执行脚本。启用后请单独填写凭据。")}',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: Text(t('取消')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: Text(t('确认')),
              ),
            ],
          ),
        );
        if (!mounted || approved != true) return;
      } else if (!remove) {
        final r = await agent.checkTools({'builtin': 'statistics'});
        if (r['ok'] != true ||
            !(r['tools'] as List).contains('mcp.statistics')) {
          throw StateError(r['summary'] ?? 'MCP 初始化失败');
        }
      }
      if (!mounted) return;
      final next = Json.from(profiles);
      if (remove) {
        next.remove(name);
      } else {
        next[name] = address;
      }
      await agent.savePlugins(next);
      if (!mounted) return;
      profiles
        ..clear()
        ..addAll(next);
      if (importFile) {
        profile.text = name;
        url.text = address;
        token.clear();
        stats = false;
        remote = agent.inferenceRoute != 'edge';
      } else {
        stats = !remove;
        if (stats) remote = false;
      }
      ok = true;
      status = t(
        remove
            ? '已卸载'
            : importFile
            ? '已导入，启用前请检查连接和鉴权'
            : '已安装并验证 mcp.statistics',
      );
    } catch (e) {
      status = '${t("操作失败")}  $e';
    } finally {
      if (mounted) setState(() => testing = false);
    }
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
      if (remote && profile.text.trim() == AgentController.statisticsId)
        throw const FormatException('名称已被内置插件占用');
      if (local || remote || stats) {
        final result = await agent.checkTools({
          if (stats) 'builtin': 'statistics',
          if (local) 'folder': folder,
          if (remote) 'url': url.text.trim(),
          if (remote) 'token': token.text.trim(),
        });
        if (result['ok'] != true) {
          throw StateError(result['summary'] as String? ?? '连接失败');
        }
        if (!mounted) return;
        final names = result['tools'] as List;
        status = agent.uiLanguage == 'en'
            ? '${names.length} tools found\n${names.join(', ')}'
            : '已发现 ${names.length} 个工具\n${names.join('、')}';
        ok = true;
      }
      if (save && mounted && !agent.busy) {
        if (remote)
          profiles[profile.text.trim().isEmpty
              ? url.text.trim()
              : profile.text.trim()] = url.text
              .trim();
        if (remote && agent.inferenceRoute == 'edge')
          throw StateError('仅本地模式禁止外部插件');
        await agent.savePlugins(profiles);
        if (!mounted ||
            agent.busy ||
            (remote && agent.inferenceRoute == 'edge'))
          return;
        agent.useStatistics = stats && installed;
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
            Row(
              children: [
                Expanded(
                  child: Text(
                    t('MCP 插件'),
                    style: Theme.of(context).textTheme.titleMedium,
                  ),
                ),
                TextButton.icon(
                  onPressed: testing ? null : () => _plugins(importFile: true),
                  icon: const Icon(Icons.file_open_outlined),
                  label: Text(t('导入插件 JSON')),
                ),
              ],
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.analytics_outlined),
              title: Text(t('本机数据统计')),
              subtitle: Text(t('数量、总和、平均值、极值。随应用提供，无需密钥。')),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (installed)
                    Switch(
                      value: stats,
                      onChanged: testing
                          ? null
                          : (on) => setState(() {
                              stats = on;
                              if (on) remote = false;
                              status = '';
                            }),
                    ),
                  TextButton(
                    key: const Key('statistics-install'),
                    onPressed: testing
                        ? null
                        : () => _plugins(remove: installed),
                    child: Text(t(installed ? '卸载' : '安装')),
                  ),
                ],
              ),
            ),
            if (stats) SelectableText(t('示例：请调用 mcp.statistics 统计 12、18、30。')),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(
                ui(
                  agent.uiLanguage,
                  agent.inferenceRoute == 'edge'
                      ? '外部 MCP 服务（仅本地模式已禁用）'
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
                      if (v) stats = false;
                      status = '';
                    }),
            ),
            if (remote) ...[
              Wrap(
                spacing: 5,
                children: [
                  for (final key in profiles.keys.where(
                    (k) => k != AgentController.statisticsId,
                  ))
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
        onPressed: testing || (!local && !remote && !stats)
            ? null
            : () => _apply(false),
        child: Text(ui(agent.uiLanguage, '测试并列出工具')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(ui(agent.uiLanguage, '取消')),
      ),
      FilledButton(
        onPressed: testing ? null : () => _apply(true),
        child: Text(
          ui(agent.uiLanguage, local || remote || stats ? '应用到当前对话' : '关闭工具'),
        ),
      ),
    ],
  );
}
