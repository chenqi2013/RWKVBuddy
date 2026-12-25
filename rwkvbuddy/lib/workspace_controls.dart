import 'dart:async';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'agent_controller.dart';
import 'team_presets.dart';
import 'workspace_language.dart';

const desktopChannel = MethodChannel('buddy/desktop');
const routes = {'hybrid': '智能路由', 'edge': '仅本地', 'cloud': '仅云端'};
const cooperation = {
  'off': '单人问答',
  'auto': '总管家托管',
  'team': '强制多专家协作',
  'solo': '单兵处理',
};
const starterKeys = [
  '请总结附件并列出重点。',
  '请分析数据趋势和异常。',
  '请解释这个项目的结构。',
  '请整理结论和待办事项。',
  '请根据资料生成报告。',
];

Json? delegationPlan(
  String choice,
  String question,
  int files, {
  bool folder = false,
}) {
  if (choice != 'auto' && choice != 'team') return null;
  final tasks = RegExp(
    r'对比|分析|复核|审核|设计|制定|优化|实现|评估|规划|开发|研发|策略|compare|review|plan|analy[sz]|design|comparar|analyser|анализ',
    caseSensitive: false,
  ).allMatches(question).length;
  if (choice == 'auto' &&
      !(tasks >= 2 ||
          tasks > 0 && (files >= 2 || folder || question.length >= 65) ||
          RegExp('多角度|综合分析|专家协作|全面评估|多维度').hasMatch(question)))
    return null;
  final presets = teamPresets;
  final Json team;
  if (RegExp(
    '合同|协议|条款|contract|contrato|contrat|договор',
    caseSensitive: false,
  ).hasMatch(question)) {
    team = presets.firstWhere((t) => t['name'] == '合同审阅团队');
  } else if (RegExp(
    '财务|营收|利润|成本|销售|预算|finance|revenue|sales|ventas|ventes|продаж',
    caseSensitive: false,
  ).hasMatch(question)) {
    team = presets.firstWhere((t) => t['name'] == '财务分析团队');
  } else if (RegExp(
    '设计|创意|开发|文案|代码|研发|design|code|diseño|conception|дизайн',
    caseSensitive: false,
  ).hasMatch(question)) {
    team = creativeTeam;
  } else {
    team = presets.first;
  }
  return {...team, 'speakingMode': choice == 'team' ? 'parallel' : 'assigned'};
}

Future<void> acceptDrop(AgentController agent, List<String> paths) async {
  if (agent.busy || agent.switchingExhibition || paths.isEmpty) return;
  final types = await Future.wait(
    paths.map((p) => FileSystemEntity.type(p, followLinks: false)),
  );
  if (agent.busy || agent.switchingExhibition) return;
  if (types.length == 1 && types.single == FileSystemEntityType.directory) {
    agent.setWorkspace(paths.single);
  } else if (types.every((t) => t == FileSystemEntityType.file)) {
    agent.addFiles(paths);
  } else {
    agent.error = '请单独拖入一个文件夹，或一次拖入多个普通文件';
    agent.update();
  }
}

class LanguagePanel extends StatelessWidget {
  const LanguagePanel(this.agent, {super.key});
  final AgentController agent;
  @override
  Widget build(BuildContext context) {
    String tr(String label) => ui(agent.uiLanguage, label);
    Widget picker(bool response) => DropdownButtonFormField<String>(
      key: ValueKey(response ? 'response-language' : 'ui-language'),
      initialValue: response ? agent.responseLanguage : agent.uiLanguage,
      isExpanded: true,
      decoration: InputDecoration(labelText: tr(response ? '回答语言' : '界面语言')),
      items: [
        if (response) DropdownMenuItem(value: 'auto', child: Text(tr('跟随界面'))),
        for (final e in languages.entries)
          DropdownMenuItem(value: e.key, child: Text(e.value)),
      ],
      onChanged: agent.busy
          ? null
          : (v) {
              if (v != null) agent.setLanguage(v, response: response);
            },
    );
    return Column(
      children: [
        Row(
          children: [
            Expanded(child: picker(false)),
            const SizedBox(width: 12),
            Expanded(child: picker(true)),
          ],
        ),
        SwitchListTile.adaptive(
          contentPadding: EdgeInsets.zero,
          title: Text(tr('启动时加载已选本地模型'), style: const TextStyle(fontSize: 13)),
          value: agent.autoLoadLocal,
          onChanged: (v) {
            agent.autoLoadLocal = v;
            agent.update();
            unawaited(agent.savePreferences());
          },
        ),
      ],
    );
  }
}

class WorkspaceControls extends StatefulWidget {
  const WorkspaceControls(
    this.agent, {
    required this.onSession,
    required this.settings,
    required this.center,
    super.key,
  });
  final AgentController agent;
  final ValueChanged<String> onSession;
  final VoidCallback settings, center;
  @override
  State<WorkspaceControls> createState() => _ControlsState();
}

class _ControlsState extends State<WorkspaceControls> {
  Timer? timer;
  Map<String, int> load = {};
  bool polling = false;
  AgentController get a => widget.agent;
  String tr(String s) => ui(a.uiLanguage, s);
  @override
  void initState() {
    super.initState();
    if (Platform.isWindows) {
      unawaited(sample());
      timer = Timer.periodic(const Duration(seconds: 3), (_) => sample());
    }
  }

  Future<void> sample() async {
    if (polling) return;
    unawaited(a.probeNetwork());
    polling = true;
    try {
      final stats = await desktopChannel.invokeMapMethod<String, int>('load');
      if (mounted && stats != null) {
        if (a.offline && load['Internet'] == 0 && stats['Internet'] == 1)
          a.networkChange('local');
        setState(() => load = stats);
      }
    } on MissingPluginException {
      timer?.cancel();
    } on PlatformException {
      if (mounted) setState(() => load = {});
    } finally {
      polling = false;
    }
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, limits) {
      final width = limits.maxWidth,
          compact = width < (a.uiLanguage == 'zh' ? 600 : 930);
      final enabled = !a.busy && !a.switchingExhibition;
      final ready =
          a.mode == 'rwkv' &&
          (a.inferenceRoute == 'cloud'
              ? a.localStandbyStatus == '就绪'
              : a.modelConnectionVerified);
      final status = tr(
        a.mode == 'local'
            ? '本地演示'
            : ready
            ? '就绪'
            : a.modelApiState == 'reachable'
            ? 'API 可达，推理待验证'
            : a.modelConnectionLabel == '模型正在加载'
            ? '加载中'
            : '未就绪',
      );
      final usage = load.entries
          .where((e) => e.key != 'GB' && e.key != 'Internet')
          .map((e) => '${e.key} ${e.value < 0 ? '—' : '${e.value}%'}')
          .join(' · ');
      final private = a.privateData || a.run?['privateData'] == true;
      final mode = a.concierge;
      final labelStyle = TextStyle(
        fontSize: a.exhibition ? 13 : 12,
        fontWeight: FontWeight.w500,
      );
      Widget menu(
        String id,
        String current,
        Map<String, String> choices,
        IconData icon,
        ValueChanged<String> select,
      ) {
        final label = tr(choices[current]!);
        return PopupMenuButton<String>(
          key: ValueKey(id),
          tooltip: label,
          enabled: id == 'quick-route' ? !a.switchingExhibition : enabled,
          initialValue: current,
          onSelected: select,
          itemBuilder: (_) => [
            for (final e in choices.entries)
              CheckedPopupMenuItem<String>(
                value: e.key,
                enabled: !(e.key == 'cloud' && a.offline),
                checked: current == e.key,
                child: e.key == 'cloud' && a.offline
                    ? Tooltip(message: tr('当前处于离线状态'), child: Text(tr(e.value)))
                    : Text(tr(e.value)),
              ),
          ],
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
            decoration: BoxDecoration(
              color: const Color(0xfff2f5f6),
              borderRadius: BorderRadius.circular(9),
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 16),
                if (!compact) ...[
                  const SizedBox(width: 5),
                  Text(label, style: labelStyle),
                ],
                const Icon(Icons.expand_more, size: 15),
              ],
            ),
          ),
        );
      }

      return ClipRect(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          alignment: Alignment.centerRight,
          child: SizedBox(
            width: width.clamp(390.0, double.infinity),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                Tooltip(
                  message: tr(switch (a.network) {
                    'weak' => '弱网，云端延迟较高',
                    'online' => '云端模型列表已验证，生成能力以实际调用为准',
                    'missing' => '云端未列出所选模型，请检查模型名称和加载状态',
                    'unlisted' => '无法获取云端模型列表，可填写模型 ID 测试生成',
                    'unavailable' => '云端服务异常，请检查鉴权或服务配置',
                    'offline' => '当前处于离线状态',
                    _ => '未探测外网',
                  }),
                  child: Icon(
                    Icons.circle,
                    size: 10,
                    color: switch (a.network) {
                      'weak' || 'unavailable' || 'missing' => Colors.amber,
                      'offline' => Colors.grey,
                      'online' => Colors.green,
                      _ => Colors.blueGrey.shade200,
                    },
                  ),
                ),
                if (a.inferenceRoute == 'edge')
                  Tooltip(
                    message: tr('本应用仅在本机处理数据，禁止云端及外部插件请求'),
                    child: const Icon(Icons.lock_outline, size: 16),
                  ),
                if (width >= (a.exhibition ? 400 : 330))
                  Flexible(
                    child: Tooltip(
                      message: a.inferenceRoute == 'cloud'
                          ? '${a.config["model"] ?? ""} · ${tr(a.localStandbyStatus)}\n$usage'
                          : '${a.modelConnectionLabel}\n${a.modelConnectionDetail}\n$usage',
                      child: TextButton(
                        onPressed: enabled ? widget.settings : null,
                        child: Text(
                          '${load['GB'] == null ? '' : '${load['GB']} GB · '}${a.mode == 'rwkv' ? (a.config['model'] ?? '') : ''} ● ${a.inferenceRoute == 'cloud' ? tr(a.localStandbyStatus) : status}${width >= 815 && usage.isNotEmpty ? '   $usage' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: labelStyle.copyWith(
                            color: ready
                                ? const Color(0xff207656)
                                : const Color(0xff946424),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (!a.groupChat && a.persona == null) ...[
                  menu('concierge', mode, cooperation, Icons.hub_outlined, (v) {
                    a.concierge = v;
                    a.update();
                  }),
                  const SizedBox(width: 6),
                ],
                menu(
                  'quick-route',
                  a.inferenceRoute,
                  routes,
                  Icons.alt_route_rounded,
                  (v) {
                    if (v != 'edge' &&
                        a.cloudImage == null &&
                        (a.cloudConnection?['apiKey'] as String? ?? '')
                            .isEmpty) {
                      widget.settings();
                      return;
                    }
                    if (a.mode == 'local' && v == 'hybrid') {
                      widget.settings();
                      return;
                    }
                    a.setInferenceRoute(v);
                  },
                ),
                if (a.inferenceRoute == 'hybrid' || private)
                  IconButton(
                    tooltip: tr('敏感资料，仅限端侧'),
                    isSelected: private,
                    icon: Icon(
                      private ? Icons.lock : Icons.lock_open_outlined,
                      size: 17,
                    ),
                    onPressed: enabled && a.run?['privateData'] != true
                        ? () {
                            a.privateData = !private;
                            a.update();
                          }
                        : null,
                  ),
                if (a.exhibition) ...[
                  IconButton(
                    tooltip: tr('智能体中心'),
                    icon: const Icon(Icons.groups_outlined),
                    onPressed: enabled ? widget.center : null,
                  ),
                  IconButton(
                    key: const Key('reset-expo'),
                    tooltip: tr('重置演示'),
                    onPressed: enabled ? () => widget.onSession('reset') : null,
                    icon: const Icon(Icons.restart_alt),
                  ),
                ],
                IconButton(
                  key: const Key('toggle-expo'),
                  tooltip: tr(a.exhibition ? '退出演示' : '演示全屏'),
                  onPressed: enabled && a.connected
                      ? () => widget.onSession(a.exhibition ? 'exit' : 'enter')
                      : null,
                  icon: Icon(
                    a.exhibition ? Icons.fullscreen_exit : Icons.fullscreen,
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );
}
