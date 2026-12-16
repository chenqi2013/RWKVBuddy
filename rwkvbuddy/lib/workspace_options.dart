import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'agent_controller.dart';
import 'workspace_language.dart';
import 'team_presets.dart';

Future<void> workspaceOptions(
  BuildContext context,
  AgentController a, {
  bool project = false,
}) async {
  String t(String k) => ui(a.uiLanguage, k);
  String root = a.projectRoot;
  Json pref = Json.from(project ? a.projectSettings : a.policies);
  List<String> folders = List.from(pref['folders'] ?? []);
  final changed = await showDialog<bool>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: Text(t(project ? '项目工作区' : '隐私与路由规则')),
        content: SizedBox(
          width: 460,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (project) ...[
                  Text(t('选择项目后，新对话和专家团沿用该目录。可单独添加附件。')),
                  for (final path in {
                    ...a.projects.keys,
                    if (root.isNotEmpty) root,
                  })
                    ListTile(
                      selected: root == path,
                      leading: Icon(
                        root == path
                            ? Icons.radio_button_checked
                            : Icons.radio_button_unchecked,
                      ),
                      title: Text(path),
                      onTap: () => set(() {
                        root = path;
                        pref = Json.from(a.projects[path] ?? {});
                      }),
                    ),
                  TextButton.icon(
                    onPressed: () async {
                      final p = await getDirectoryPath();
                      if (ctx.mounted && p != null)
                        set(() {
                          root = p;
                          pref = Json.from(a.projects[p] ?? {});
                        });
                    },
                    icon: const Icon(Icons.create_new_folder_outlined),
                    label: Text(t('选择项目目录')),
                  ),
                  if (root.isNotEmpty) ...[
                    TextFormField(
                      key: ValueKey(root),
                      initialValue: pref['note'],
                      maxLines: 3,
                      maxLength: 800,
                      onChanged: (v) => pref['note'] = v,
                      decoration: InputDecoration(labelText: t('项目说明')),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: pref['authorized'] == true,
                      onChanged: (v) => set(() => pref['authorized'] = v),
                      title: Text(t('允许本项目资料发送到云端模型')),
                      subtitle: Text(t('隐私目录、敏感词和仅本地规则始终优先')),
                    ),
                    TextButton(
                      onPressed: () => set(() => root = ''),
                      child: Text(t('切换到无项目')),
                    ),
                  ],
                ] else ...[
                  Text(t('隐私目录'), style: Theme.of(ctx).textTheme.titleMedium),
                  for (final p in folders)
                    ListTile(
                      title: Text(p),
                      trailing: IconButton(
                        onPressed: () => set(() => folders.remove(p)),
                        icon: const Icon(Icons.close),
                      ),
                    ),
                  TextButton.icon(
                    onPressed: () async {
                      final p = await getDirectoryPath();
                      if (ctx.mounted && p != null && !folders.contains(p))
                        set(() => folders.add(p));
                    },
                    icon: const Icon(Icons.add),
                    label: Text(t('添加文件夹')),
                  ),
                  TextFormField(
                    initialValue: (pref['words'] as List? ?? []).join('\n'),
                    decoration: InputDecoration(labelText: t('敏感词（每行一个）')),
                    maxLines: 3,
                    onChanged: (v) => pref['words'] = v
                        .split('\n')
                        .map((s) => s.trim())
                        .where((s) => s.isNotEmpty)
                        .toList(),
                  ),
                  const SizedBox(height: 16),
                  Text('${t("本地优先的最高难度")}  ${pref["threshold"] ?? 3} / 5'),
                  Slider(
                    min: 1,
                    max: 5,
                    divisions: 4,
                    value: (pref['threshold'] ?? 3).toDouble(),
                    onChanged: (v) => set(() => pref['threshold'] = v.round()),
                  ),
                  SwitchListTile(
                    value: pref['banner'] != false,
                    onChanged: (v) => set(() => pref['banner'] = v),
                    title: Text(t('显示断网接管横幅')),
                    subtitle: Text(t('关闭提示仍会自动接管')),
                  ),
                ],
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(t('取消')),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(t('保存')),
          ),
        ],
      ),
    ),
  );
  if (changed != true) return;
  if (project) {
    final switching = root != a.projectRoot;
    if (root.isNotEmpty) a.projects[root] = pref;
    a.projectRoot = root;
    if (switching) a.newTask();
  } else {
    a.policies = {...pref, 'folders': folders};
  }
  a.update();
  await a.savePreferences();
}

const functions = ['财务', '法务', '销售', '策划', '设计', '文案', '研发'];
const symbols = {
  'person': Icons.person,
  'chart': Icons.bar_chart,
  'idea': Icons.lightbulb_outline,
  'document': Icons.description_outlined,
  'contract': Icons.article,
  'check': Icons.code,
  'shield': Icons.shield_outlined,
};
const palette = {
  '青绿': 0xff207656,
  '蓝色': 0xff3665ad,
  '紫色': 0xff7951ac,
  '橙色': 0xffb25512,
};
Widget employeeIcon(Map r) => CircleAvatar(
  radius: 14,
  backgroundColor: Color(palette[r['color']] ?? 0xff51667a),
  child: Icon(
    symbols[r['icon']] ?? Icons.person,
    color: Colors.white,
    size: 16,
  ),
);
Future<void> employees(BuildContext context, AgentController a) async {
  String t(String k) => ui(a.uiLanguage, k);
  var filter = '全部';
  const roles = {
    '财务': 'finance',
    '法务': 'contract',
    '销售': 'sales',
    '策划': 'strategy',
    '设计': 'designer',
    '文案': 'copywriter',
    '研发': 'developer',
  };
  Future<void> edit(BuildContext ctx, Json initial) async {
    final r = Json.from(initial);
    final prompt = TextEditingController(text: r['prompt']);
    final form = GlobalKey<FormState>();
    final save = await showDialog<bool>(
      context: ctx,
      builder: (c) => StatefulBuilder(
        builder: (c, set) => AlertDialog(
          title: Text(t('数字员工设置')),
          content: SizedBox(
            width: 490,
            child: SingleChildScrollView(
              child: Form(
                key: form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    TextFormField(
                      initialValue: r['name'],
                      maxLength: 20,
                      decoration: InputDecoration(labelText: t('名称')),
                      onChanged: (v) => r['name'] = v.trim(),
                      validator: (v) =>
                          v == null ||
                              v.trim().isEmpty ||
                              RegExp(r'[\s@，。！？、:：;；]').hasMatch(v) ||
                              ['主持人', '全体'].contains(v) ||
                              a.availableExperts.any(
                                (e) => e['id'] != r['id'] && e['name'] == v,
                              )
                          ? t('请填写有效且唯一的名称')
                          : null,
                    ),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final e in symbols.entries)
                          ChoiceChip(
                            label: Icon(e.value, size: 16),
                            selected: r['icon'] == e.key,
                            onSelected: (_) => set(() => r['icon'] = e.key),
                          ),
                      ],
                    ),
                    Wrap(
                      spacing: 6,
                      children: [
                        for (final e in palette.entries)
                          ChoiceChip(
                            label: Icon(
                              Icons.circle,
                              color: Color(e.value),
                              size: 16,
                            ),
                            selected: r['color'] == e.key,
                            onSelected: (_) => set(() => r['color'] = e.key),
                          ),
                      ],
                    ),
                    DropdownButtonFormField<String>(
                      initialValue: r['category'] ?? '财务',
                      items: [
                        for (final f in functions)
                          DropdownMenuItem(value: f, child: Text(t(f))),
                      ],
                      onChanged: (v) => set(() => r['category'] = v),
                    ),
                    TextFormField(
                      initialValue: r['bio'],
                      maxLength: 100,
                      decoration: InputDecoration(labelText: t('一句话简介')),
                      onChanged: (v) => r['bio'] = v,
                    ),
                    TextButton(
                      onPressed: () {
                        final base = expertCatalog.firstWhere(
                          (e) => e['id'] == roles[r['category'] ?? '财务'],
                        );
                        prompt.text =
                            '职责  ${base["prompt"]}\n步骤  确认目标与资料，核对依据，执行并复核。\n输出  结论、依据与建议。';
                      },
                      child: Text(t('套用职能模板')),
                    ),
                    TextFormField(
                      controller: prompt,
                      maxLength: 1200,
                      maxLines: 5,
                      decoration: InputDecoration(labelText: t('职责、工作步骤与输出规范')),
                      validator: (v) => v!.trim().isEmpty ? t('请填写职责') : null,
                    ),
                    DropdownButtonFormField<String>(
                      initialValue: r['route'] ?? 'global',
                      items: [
                        for (final e in const {
                          'global': '跟随全局',
                          'edge': '仅本地',
                          'cloud': '优先云端',
                        }.entries)
                          DropdownMenuItem(
                            value: e.key,
                            child: Text(t(e.value)),
                          ),
                      ],
                      onChanged: (v) => r['route'] = v,
                    ),
                  ],
                ),
              ),
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c), child: Text(t('取消'))),
            FilledButton(
              onPressed: () {
                if (form.currentState!.validate()) Navigator.pop(c, true);
              },
              child: Text(t('保存')),
            ),
          ],
        ),
      ),
    );
    if (save == true) {
      r['id'] ??= 'person_${DateTime.now().microsecondsSinceEpoch}';
      r['category'] ??= '财务';
      r['prompt'] = prompt.text.trim();
      a.expertLibrary = [
        ...a.expertLibrary.where((e) => e['id'] != r['id']),
        r,
      ];
      a.update();
      await a.savePreferences();
    }
  }

  await showDialog<void>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) {
        final available = {
          for (final e in roles.entries)
            e.value: <String, dynamic>{
              ...expertCatalog.firstWhere((m) => m['id'] == e.value),
              'category': e.key,
            },
          for (final r in a.expertLibrary)
            r['id']: {
              'category':
                  roles.entries
                      .where((e) => e.value == r['id'])
                      .firstOrNull
                      ?.key ??
                  '策划',
              ...r,
            },
        };
        return AlertDialog(
          title: Text(t('数字员工库')),
          content: SizedBox(
            width: 660,
            height: 490,
            child: Column(
              children: [
                Wrap(
                  spacing: 5,
                  children: [
                    for (final f in ['全部', ...functions])
                      ChoiceChip(
                        label: Text(t(f)),
                        selected: filter == f,
                        onSelected: (_) => set(() => filter = f),
                      ),
                  ],
                ),
                Expanded(
                  child: ListView(
                    children: [
                      for (final r in available.values)
                        if (filter == '全部' || filter == r['category'])
                          ExpansionTile(
                            leading: employeeIcon(r),
                            title: Text(r['name']),
                            subtitle: Text(
                              '${t(r["category"])} · ${r["bio"] ?? r["prompt"]}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            children: [
                              SelectableText(r['prompt']),
                              Text(t('可用技能：资料读取、检索和计算。外部工具另行授权。')),
                              Wrap(
                                children: [
                                  TextButton(
                                    onPressed: () async {
                                      await edit(ctx, r);
                                      if (ctx.mounted) set(() {});
                                    },
                                    child: Text(
                                      t(
                                        a.expertLibrary.any(
                                              (e) => e['id'] == r['id'],
                                            )
                                            ? '编辑'
                                            : '配置并安装',
                                      ),
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () {
                                      a.newTask();
                                      a.persona = Json.from(r);
                                      a.update();
                                      Navigator.pop(ctx);
                                      Navigator.pop(context);
                                    },
                                    child: Text(t('立即使用')),
                                  ),
                                ],
                              ),
                            ],
                          ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () async {
                await edit(ctx, {
                  'icon': 'person',
                  'color': '青绿',
                  'category': filter == '全部' ? '财务' : filter,
                });
                if (ctx.mounted) set(() {});
              },
              child: Text(t('新建数字员工')),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(t('关闭')),
            ),
          ],
        );
      },
    ),
  );
}
