import 'package:flutter/material.dart';
import 'agent_controller.dart';
import 'cloud_providers.dart';
import 'workspace_language.dart';
import 'inference_routing.dart';

import 'usage_summary.dart';

class InferenceRoutingPanel extends StatelessWidget {
  const InferenceRoutingPanel({
    super.key,
    required this.agent,
    required this.onEditCloud,
  });
  final AgentController agent;
  final ValueChanged<Json> onEditCloud;

  @override
  Widget build(BuildContext context) {
    final cloudProfiles = agent.connections
        .where(
          (p) =>
              connectionExecutionLocation(p) == 'cloud' &&
              !isImageConnection(p),
        )
        .toList();
    final edgeProfiles = agent.connections
        .where(
          (p) =>
              connectionExecutionLocation(p) == 'edge' &&
              p['model'] != null &&
              p['workerBatch'] != true,
        )
        .toList();
    return Card(
      child: ExpansionTile(
        title: Text(ui(agent.uiLanguage, '端云路由')),
        subtitle: Text(
          ui(agent.uiLanguage, inferenceRouteLabel(agent.inferenceRoute)),
        ),
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SegmentedButton<String>(
                  key: const Key('inference-route-mode'),
                  showSelectedIcon: false,
                  segments: [
                    ButtonSegment(
                      value: 'edge',
                      label: Text(ui(agent.uiLanguage, '全端侧')),
                      icon: Icon(Icons.computer_outlined),
                    ),
                    ButtonSegment(
                      value: 'cloud',
                      enabled: !agent.offline,
                      tooltip: agent.offline ? '当前处于离线状态' : null,
                      label: Text(ui(agent.uiLanguage, '全云端')),
                      icon: Icon(Icons.cloud_outlined),
                    ),
                    ButtonSegment(
                      value: 'hybrid',
                      label: Text(ui(agent.uiLanguage, '智能混合')),
                      icon: Icon(Icons.alt_route),
                    ),
                  ],
                  selected: {agent.inferenceRoute},
                  onSelectionChanged: agent.busy
                      ? null
                      : (value) => agent.setInferenceRoute(value.single),
                ),
                const SizedBox(height: 12),
                Text(
                  ui(agent.uiLanguage, switch (agent.inferenceRoute) {
                    'cloud' =>
                      '默认使用云端模型。财务和敏感资料仅在本机处理，图片先在本机识别。项目授权限制优先，断网时由本机接管。',
                    'hybrid' =>
                      '先由端侧模型理解任务，再结合难度和上下文选择模型。财务和敏感资料仅在本机处理，图片先在本机识别。可点击顶部锁图标主动标记隐私。',
                    _ => '仅使用本机模型或回环服务，禁用云端、局域网模型和外部插件。',
                  }),
                  style: const TextStyle(fontSize: 12),
                ),
                if (agent.inferenceRoute != 'cloud') ...[
                  const SizedBox(height: 12),
                  DropdownButtonFormField<String>(
                    key: ValueKey('edge-route-${agent.activeConnectionId}'),
                    initialValue:
                        edgeProfiles.any(
                          (p) => p['id'] == agent.activeConnectionId,
                        )
                        ? agent.activeConnectionId
                        : null,
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: ui(agent.uiLanguage, '端侧主模型'),
                    ),
                    items: [
                      for (final p in edgeProfiles)
                        DropdownMenuItem(
                          value: p['id'] as String,
                          child: Text(
                            '${p['name'] ?? p['model']}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                    ],
                    onChanged: agent.busy
                        ? null
                        : (id) {
                            if (id != null) agent.activateConnection(id);
                          },
                  ),
                ],
                const SizedBox(height: 12),
                DropdownButtonFormField<String>(
                  key: ValueKey('cloud-route-${agent.cloudConnectionId}'),
                  initialValue:
                      cloudProfiles.any(
                        (p) => p['id'] == agent.cloudConnectionId,
                      )
                      ? agent.cloudConnectionId
                      : null,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: ui(agent.uiLanguage, '云端模型连接'),
                  ),
                  items: [
                    for (final p in cloudProfiles)
                      DropdownMenuItem(
                        value: p['id'] as String,
                        child: Text(
                          '${p['name'] ?? p['model']}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: agent.busy
                      ? null
                      : (id) {
                          if (id != null) agent.setCloudConnection(id);
                        },
                ),
                if (agent.cloudConnection != null)
                  TextButton.icon(
                    onPressed: () => showUsagePriceDialog(context, agent),
                    icon: const Icon(Icons.payments_outlined, size: 16),
                    label: Text(
                      '${agent.cloudConnection!['model']} · ${ui(agent.uiLanguage, '参考单价')} · USD ${agent.referencePrice['inputPerMillion'] ?? '—'} / ${agent.referencePrice['outputPerMillion'] ?? '—'}',
                    ),
                  ),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    key: const Key('edit-cloud-routing'),
                    onPressed: agent.busy
                        ? null
                        : () => onEditCloud(
                            agent.cloudConnection ?? {...cloudRoutingPreset},
                          ),
                    icon: const Icon(Icons.settings_outlined, size: 16),
                    label: Text(ui(agent.uiLanguage, '配置云端连接')),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class InferenceRoutingSummary extends StatelessWidget {
  const InferenceRoutingSummary({super.key, required this.routing});
  final Json routing;
  @override
  Widget build(BuildContext context) {
    final rows = (routing['decisions'] as List? ?? []).cast<Map>();
    if (rows.isEmpty) return const SizedBox.shrink();
    final last = rows.last;
    final stage = switch (last['stage']) {
      'ocr' => '图片识别',
      'html' => '网页生成',
      _ => '分析',
    };
    final where = last['location'] == 'cloud' ? '云端' : '端侧';
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Tooltip(
        message: rows.reversed
            .take(12)
            .map(
              (r) =>
                  '${r['stage'] == 'ocr'
                      ? '图片识别'
                      : r['stage'] == 'html'
                      ? '网页生成'
                      : '分析'} → ${r['location'] == 'cloud' ? '云端' : '端侧'} · ${r['model']}\n${r['reason']}',
            )
            .join('\n\n'),
        child: Text(
          '${inferenceRouteLabel(routing['mode'] as String? ?? 'edge')} · $stage → $where · ${last['reason']}',
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: const TextStyle(fontSize: 11, color: Color(0xFF64748B)),
        ),
      ),
    );
  }
}
