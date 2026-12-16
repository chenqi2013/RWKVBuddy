import 'dart:convert';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'agent_controller.dart';
import 'workspace_language.dart';
import 'agent_templates.dart';
import 'team_builder.dart';
import 'workspace_options.dart';

class AgentCenter extends StatefulWidget {
  const AgentCenter({super.key, required this.agent});
  final AgentController agent;
  @override
  State<AgentCenter> createState() => _AgentCenterState();
}

class _AgentCenterState extends State<AgentCenter> {
  late final agent = widget.agent;
  int tab = 0;
  String filter = '', message = '';
  bool working = false;
  bool installed(Json item) =>
      agent.installedTemplates.any((t) => t['id'] == item['id']);

  Future<void> _perform(Future<void> Function() job) async {
    if (working) return;
    setState(() {
      working = true;
      message = '';
    });
    try {
      await job();
    } catch (e) {
      message = '操作失败  $e';
    } finally {
      if (mounted) setState(() => working = false);
    }
  }

  Future<void> _save(Json item) async {
    final path = await getSaveLocation(
      suggestedName: "${item['id']}.json",
      acceptedTypeGroups: const [
        XTypeGroup(label: '智能体模板', extensions: ['json']),
      ],
    );
    if (path == null) return;
    final file = File(path.path);
    if (await file.exists()) {
      if (!mounted) return;
      final yes = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('确认覆盖模板文件？'),
          content: SelectableText(path.path),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(ui(agent.uiLanguage, '取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('覆盖'),
            ),
          ],
        ),
      );
      if (yes != true) return;
    }
    await file.writeAsString(const JsonEncoder.withIndent('  ').convert(item));
    message = '模板已下载到 ${path.path}';
  }

  Future<void> _import(bool network) async {
    Json item;
    if (network) {
      String value = '';
      final address = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: const Text('从链接下载模板'),
          content: SizedBox(
            width: 430,
            child: TextField(
              autofocus: true,
              onChanged: (s) => value = s,
              decoration: const InputDecoration(
                labelText: '模板 JSON 直链',
                hintText: 'https://…/template.json',
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(ui(agent.uiLanguage, '取消')),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, value),
              child: const Text('下载'),
            ),
          ],
        ),
      );
      if (address == null) return;
      item = await downloadAgentTemplate(address);
    } else {
      final file = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(label: '智能体模板', extensions: ['json']),
        ],
      );
      if (file == null) return;
      if (await file.length() > maxTemplateBytes) {
        throw const FormatException('模板超过 64 KB');
      }
      item = decodeAgentTemplate(await file.readAsBytes());
    }
    if (!mounted) return;
    if (agentTemplates.any(
      (builtIn) =>
          builtIn['id'] == item['id'] &&
          jsonEncode(builtIn) != jsonEncode(item),
    )) {
      throw const FormatException('此标识已被内置模板使用，请更换标识');
    }
    if (installed(item)) throw const FormatException('同名标识已安装，请先移除旧版');
    final accept = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('安装「${item['name']}」？'),
        content: SizedBox(
          width: 540,
          child: SingleChildScrollView(child: _details(item)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(ui(agent.uiLanguage, '取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ui(agent.uiLanguage, '安装到本地')),
          ),
        ],
      ),
    );
    if (accept == true && mounted) {
      await agent.installTemplate(item);
      tab = 3;
      filter = '';
    }
  }

  Widget _details(Json item) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      for (final role in item['members'] as List)
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Text("${role['name']}  ·  ${role['prompt']}"),
        ),
      Text(
        "示例任务  ·  ${item['starter']}",
        style: const TextStyle(color: Color(0xff576879)),
      ),
    ],
  );

  Widget _entry(Json item) {
    final single = item['mode'] == 'single';
    final ready = installed(item);
    final roles = item['members'] as List;
    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: const BorderSide(color: Color(0xffe4e7eb)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                CircleAvatar(
                  backgroundColor: single
                      ? const Color(0xffe5f3ee)
                      : const Color(0xffe9edfa),
                  foregroundColor: single
                      ? const Color(0xff28765e)
                      : const Color(0xff4c5d9c),
                  child: Icon(
                    single ? Icons.person_outline : Icons.account_tree_outlined,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        ui(agent.uiLanguage, item['name']),
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        "${ui(agent.uiLanguage, item['industry'])}  ·  ${single ? ui(agent.uiLanguage, '数字员工') : '${roles.length} · ${ui(agent.uiLanguage, speakingModeLabel(item['mode']))}'}",
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xff657486),
                        ),
                      ),
                    ],
                  ),
                ),
                if (ready)
                  const Text('已安装', style: TextStyle(color: Colors.teal)),
                IconButton(
                  tooltip: '下载模板 JSON',
                  onPressed: working ? null : () => _perform(() => _save(item)),
                  icon: const Icon(Icons.file_download_outlined, size: 20),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Text(item['description']),
            if (!single)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  roles
                      .map((r) => r['name'])
                      .join(item['mode'] == 'sequential' ? ' → ' : '  ·  '),
                  style: const TextStyle(
                    color: Color(0xff4c5d9c),
                    fontSize: 13,
                  ),
                ),
              ),
            const SizedBox(height: 10),
            Wrap(
              alignment: WrapAlignment.end,
              spacing: 6,
              runSpacing: 6,
              children: [
                TextButton(
                  onPressed: () => showDialog<void>(
                    context: context,
                    builder: (ctx) => AlertDialog(
                      title: Text(item['name']),
                      content: SizedBox(
                        width: 530,
                        child: SingleChildScrollView(child: _details(item)),
                      ),
                      actions: [
                        TextButton(
                          onPressed: () => Navigator.pop(ctx),
                          child: Text(ui(agent.uiLanguage, '关闭')),
                        ),
                      ],
                    ),
                  ),
                  child: const Text('查看职责'),
                ),
                if (ready && tab == 3)
                  TextButton(
                    onPressed: working
                        ? null
                        : () => _perform(() async {
                            final yes = await showDialog<bool>(
                              context: context,
                              builder: (ctx) => AlertDialog(
                                title: Text("移除「${item['name']}」？"),
                                content: const Text('已创建的对话和已保存的群聊不受影响。'),
                                actions: [
                                  TextButton(
                                    onPressed: () => Navigator.pop(ctx),
                                    child: Text(ui(agent.uiLanguage, '取消')),
                                  ),
                                  FilledButton(
                                    onPressed: () => Navigator.pop(ctx, true),
                                    child: Text(ui(agent.uiLanguage, '移除')),
                                  ),
                                ],
                              ),
                            );
                            if (yes == true) {
                              await agent.removeTemplate(item['id']);
                            }
                          }),
                    child: Text(ui(agent.uiLanguage, '移除')),
                  ),
                if (!ready)
                  OutlinedButton(
                    onPressed: working
                        ? null
                        : () => _perform(() => agent.installTemplate(item)),
                    child: Text(ui(agent.uiLanguage, '安装')),
                  ),
                FilledButton(
                  key: ValueKey("use-${item['id']}"),
                  onPressed: working
                      ? null
                      : () => _perform(() async {
                          if (!ready) await agent.installTemplate(item);
                          if (mounted) Navigator.pop(context, item);
                        }),
                  child: Text(ui(agent.uiLanguage, ready ? '立即使用' : '安装并使用')),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final items = (tab == 3 ? agent.installedTemplates : agentTemplates)
        .where(
          (t) =>
              (tab != 1 || t['mode'] == 'single') &&
              (tab != 2 || t['mode'] != 'single') &&
              [
                t['name'],
                t['industry'],
                ui(agent.uiLanguage, t['industry']),
                ui(agent.uiLanguage, t['name']),
                t['description'],
                for (final m in t['members']) m['name'],
              ].join(' ').toLowerCase().contains(filter.toLowerCase()),
        )
        .toList();
    return Dialog(
      insetPadding: const EdgeInsets.all(20),
      backgroundColor: const Color(0xfff7f8fa),
      child: SizedBox(
        width: 780,
        height: 740,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(22, 14, 22, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      ui(agent.uiLanguage, '智能体中心'),
                      style: const TextStyle(
                        fontSize: 21,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => employees(context, agent),
                    icon: const Icon(Icons.badge_outlined),
                    label: Text(ui(agent.uiLanguage, '数字员工库')),
                  ),
                  IconButton(
                    tooltip: '关闭',
                    onPressed: () => Navigator.pop(context),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Text(
                ui(agent.uiLanguage, '安装后可离线选用，成员同步加入群聊专家库。使用模板会新开对话，示例任务可编辑。'),
                style: const TextStyle(fontSize: 13, color: Color(0xff596574)),
              ),
              const SizedBox(height: 12),
              TextField(
                key: ValueKey(tab),
                onChanged: (s) => setState(() => filter = s.trim()),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: ui(agent.uiLanguage, '搜索行业、员工或工作流'),
                  prefixIcon: Icon(Icons.search),
                ),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: [
                  for (final (i, label) in [
                    '全部',
                    '数字员工',
                    '行业工作流',
                    '已安装',
                  ].indexed)
                    ChoiceChip(
                      label: Text(ui(agent.uiLanguage, label)),
                      selected: i == tab,
                      showCheckmark: false,
                      onSelected: (_) => setState(() {
                        tab = i;
                        filter = '';
                      }),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              if (working) const LinearProgressIndicator(),
              if (message.isNotEmpty)
                Text(
                  message,
                  style: TextStyle(
                    color: message.startsWith('操作失败')
                        ? Colors.red
                        : Colors.teal,
                  ),
                ),
              Expanded(
                child: items.isEmpty
                    ? const Center(child: Text('暂无匹配的模板'))
                    : ListView.builder(
                        key: ValueKey('templates-$tab-$filter'),
                        itemCount: items.length,
                        itemBuilder: (_, i) => _entry(items[i]),
                      ),
              ),
              Wrap(
                alignment: WrapAlignment.end,
                spacing: 12,
                children: [
                  TextButton.icon(
                    onPressed: working
                        ? null
                        : () => _perform(() => _import(false)),
                    icon: const Icon(Icons.folder_open_outlined),
                    label: Text(ui(agent.uiLanguage, '导入本地模板')),
                  ),
                  TextButton.icon(
                    onPressed: working || agent.inferenceRoute == 'edge'
                        ? null
                        : () => _perform(() => _import(true)),
                    icon: const Icon(Icons.cloud_download_outlined),
                    label: Text(ui(agent.uiLanguage, '从链接下载')),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
