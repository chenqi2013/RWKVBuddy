import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'agent_controller.dart';
import 'team_builder.dart';
import 'trace_view.dart';
import 'usage_summary.dart';
import 'role_content.dart';
import 'workspace_options.dart';
import 'workspace_language.dart';

const _memberColors = [
  Color(0xFF7667A0),
  Color(0xFF4D8575),
  Color(0xFFB38740),
  Color(0xFF547FA5),
];

class TeamControls extends StatelessWidget {
  const TeamControls({super.key, required this.agent, required this.onMention});
  final AgentController agent;
  final ValueChanged<String> onMention;

  Future<void> _edit(BuildContext context) async {
    final result = await showTeamBuilder(context, agent);
    if (result != null) agent.configureTeam(true, result);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(6, 2, 6, 8),
    child: Wrap(
      spacing: 8,
      runSpacing: 4,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        TextButton.icon(
          onPressed: agent.busy ? null : () => _edit(context),
          icon: const Icon(Icons.tune, size: 16),
          label: Text(
            '${agent.team['name']} · ${(agent.team['members'] as List).length + 1}人',
          ),
        ),
        for (final m in (agent.team['members'] as List))
          Tooltip(message: m['name'], child: employeeIcon(m)),
        PopupMenuButton<String>(
          tooltip: '@成员',
          enabled: !agent.busy,
          onSelected: onMention,
          icon: const Icon(Icons.alternate_email, size: 19),
          itemBuilder: (_) => [
            const PopupMenuItem(
              height: 36,
              padding: EdgeInsets.symmetric(horizontal: 12),
              value: '全体',
              child: Text('@全体'),
            ),
            for (final member in agent.team['members'] as List)
              PopupMenuItem(
                height: 36,
                padding: const EdgeInsets.symmetric(horizontal: 12),
                value: member['name'] as String,
                child: Text('@${member['name']}'),
              ),
            const PopupMenuItem(
              height: 36,
              padding: EdgeInsets.symmetric(horizontal: 12),
              value: '主持人',
              child: Text('@主持人'),
            ),
          ],
        ),
      ],
    ),
  );
}

class TeamConversation extends StatelessWidget {
  String tr(String key) => ui(agent.uiLanguage, key);
  const TeamConversation({
    super.key,
    required this.agent,
    required this.turn,
    required this.trace,
    this.files,
    this.onExport,
    this.onExportTrace,
  });
  final AgentController agent;
  final Json turn;
  final Widget trace;
  final Widget? files;
  final VoidCallback? onExport;
  final VoidCallback? onExportTrace;

  @override
  Widget build(BuildContext context) {
    final messages = (turn['messages'] as List? ?? []).cast<Json>();
    final records = turn['id'] == agent.runId
        ? agent.traces
        : (turn['traces'] as List? ?? []).cast<Json>();
    final team = turn['team'] as Map;
    final planning = records.where(_isPlanning).toList();
    final hostMessages = [
      if (planning.isNotEmpty)
        <String, dynamic>{
          'id': 'planning-${turn['id']}',
          'roleId': 'host',
          'name': '主持人',
          'kind': 'planning',
          'status': planning.last['status'],
          'content':
              turn['assignmentSummary'] ?? planning.last['progress'] ?? '',
        },
      ...messages.where((message) => message['roleId'] == 'host'),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              const Icon(Icons.groups_outlined, size: 18),
              Text(
                team['name'] as String,
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
              Text(
                '${speakingModeLabel(team['speakingMode'] as String? ?? 'sequential')} · ${(team['members'] as List).length + 1} 位成员',
                style: const TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
        ),
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final member in [
              ...team['members'] as List,
              {'id': 'host', 'name': '主持人'},
            ])
              RoleStatusBadge(
                label:
                    '${member['name']} · ${tr(_memberStatus(member['id'] as String, messages, records))}',
                status: _memberStatus(
                  member['id'] as String,
                  messages,
                  records,
                ),
              ),
          ],
        ),
        if (team['speakingMode'] == 'assigned' &&
            (turn['tasks'] as Map? ?? {}).isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 12),
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFFF7F7F7),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  '主持人 · 本轮分工',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                const SizedBox(height: 6),
                for (final task in (turn['tasks'] as Map).values)
                  Text(
                    '${task['name']}：${task['task']}',
                    style: const TextStyle(fontSize: 12, height: 1.8),
                  ),
              ],
            ),
          ),
        for (final message in hostMessages.where(
          (m) => m['kind'] == 'planning',
        ))
          _message(context, message, records, 0),
        Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 10),
          child: Text(
            tr('成员协作'),
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
          ),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final roster = team['members'] as List;
            if (roster.isEmpty) return const SizedBox.shrink();
            final capacity = (constraints.maxWidth / 260).floor().clamp(1, 3);
            final rows = (roster.length / (capacity < 1 ? 1 : capacity)).ceil();
            final columns = (roster.length / rows).ceil();
            return Column(
              key: ValueKey('role-grid-${turn['id']}'),
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var start = 0; start < roster.length; start += columns)
                  Padding(
                    padding: EdgeInsets.only(top: start == 0 ? 0 : 12),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        for (
                          var index = start;
                          index < start + columns && index < roster.length;
                          index++
                        ) ...[
                          if (index > start) const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              key: ValueKey(
                                'role-column-${roster[index]['id']}',
                              ),
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (!messages.any(
                                  (m) => m['roleId'] == roster[index]['id'],
                                ))
                                  _message(
                                    context,
                                    {
                                      'id': 'waiting-${roster[index]['id']}',
                                      'roleId': roster[index]['id'],
                                      'name': roster[index]['name'],
                                      'placeholder': true,
                                      'status': 'queued',
                                      'content':
                                          (turn['tasks']
                                              as Map?)?[roster[index]['id']]?['task'] ??
                                          (_memberStatus(
                                                    roster[index]['id'],
                                                    messages,
                                                    records,
                                                  ) ==
                                                  '未分配'
                                              ? '本轮未分配任务'
                                              : '等待该成员参与本轮讨论'),
                                    },
                                    records,
                                    index,
                                  ),
                                for (final message in messages.where(
                                  (m) => m['roleId'] == roster[index]['id'],
                                ))
                                  _message(context, message, records, index),
                              ],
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
        for (final message in hostMessages.where(
          (m) => m['kind'] != 'planning',
        ))
          Padding(
            padding: const EdgeInsets.only(top: 18),
            child: _message(context, message, records, 0),
          ),
        if (turn['status'] != 'running' &&
            (turn['error'] as String? ?? '').isNotEmpty)
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              turn['error'] as String,
              style: const TextStyle(color: Colors.redAccent),
            ),
          ),
        ExpansionTile(
          tilePadding: EdgeInsets.zero,
          title: Text(tr('公共资料准备'), style: const TextStyle(fontSize: 12)),
          children: [trace],
        ),
        if (onExport != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: onExport,
              icon: const Icon(Icons.download_outlined, size: 16),
              label: Text(tr('导出讨论记录')),
            ),
          ),
      ],
    );
  }

  bool _isPlanning(Json record) =>
      record['roleId'] == 'host' &&
      record['kind'] == 'model' &&
      record['input']?['members'] is List;

  String _memberStatus(String id, List<Json> messages, List<Json> records) {
    final matches = messages.where((message) => message['roleId'] == id);
    final tasks = turn['tasks'] as Map? ?? {};
    if (matches.isEmpty &&
        (turn['team'] as Map)['speakingMode'] == 'assigned') {
      if (id != 'host' && tasks.isNotEmpty && !tasks.containsKey(id)) {
        return '未分配';
      }
      if (id == 'host' && tasks.isEmpty && turn['status'] == 'running') {
        return '正在分工';
      }
    }
    if (matches.isEmpty)
      return turn['status'] == 'running'
          ? id == 'host'
                ? '等待汇总'
                : '等待发言'
          : '未参与';
    final ownModels = records.where(
      (r) => r['roleId'] == id && r['kind'] == 'model',
    );
    if (matches.last['status'] == 'running' &&
        turn['status'] == 'running' &&
        ownModels.isNotEmpty &&
        ownModels.last['status'] == 'running' &&
        ownModels.last['phase'] == 'queued')
      return '等待模型资源';
    return matches.last['status'] == 'running'
        ? turn['status'] == 'running'
              ? '正在处理'
              : '已中断'
        : statusLabel(matches.last['status'] as String?);
  }

  Widget _message(
    BuildContext context,
    Json message,
    List<Json> records,
    int index,
  ) {
    final placeholder = message['placeholder'] == true;
    final running =
        !placeholder &&
        message['status'] == 'running' &&
        turn['status'] == 'running';
    final ownRecords = records
        .where(
          (record) =>
              record['roleId'] == message['roleId'] &&
              (message['kind'] == 'planning'
                  ? _isPlanning(record)
                  : !_isPlanning(record)) &&
              (record['messageId'] == null ||
                  record['messageId'] == message['id']),
        )
        .toList();
    final models = ownRecords.where((record) => record['kind'] == 'model');
    final latest = models.isEmpty ? <String, dynamic>{} : models.last;
    final generation = latest['generation'];
    final hasTokens =
        generation is Map && (generation['completionTokens'] as num? ?? 0) > 0;
    final modelStatus = switch (latest['phase']) {
      'queued' => '等待模型资源…',
      'requesting' => '已发出请求，等待模型响应…',
      'streaming' when hasTokens && latest['characters'] == 0 =>
        '模型正在推理，正文尚未开始…',
      'streaming' when hasTokens => '模型正在生成回答…',
      _ => '正在分析，等待模型返回…',
    };
    final content = message['content'] as String? ?? '';
    final draft = running ? latest['answerPreview'] as String? ?? '' : '';
    final roster = (turn['team'] as Map)['members'] as List;
    final memberIndex = roster.indexWhere(
      (member) => member['id'] == message['roleId'],
    );
    final color = message['roleId'] == 'host'
        ? const Color(0xFF4D8575)
        : _memberColors[(memberIndex < 0 ? index : memberIndex) %
              _memberColors.length];
    final status = placeholder
        ? _memberStatus(
            message['roleId'] as String,
            (turn['messages'] as List? ?? []).cast<Json>(),
            records,
          )
        : running
        ? message['kind'] == 'planning'
              ? '正在分工'
              : latest['phase'] == 'queued'
              ? '等待模型资源'
              : '正在处理'
        : message['status'] == 'running'
        ? '已中断'
        : statusLabel(message['status'] as String?);
    final usage = TokenUsage(ownRecords);
    return Material(
      key: ValueKey('role-message-${message['id']}'),
      color: Colors.white,
      shape: RoundedRectangleBorder(
        side: BorderSide(color: roleStatusColor(status), width: 2),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                CircleAvatar(
                  radius: 15,
                  backgroundColor: color.withValues(alpha: .12),
                  child: Text(
                    (message['name'] as String).characters.first,
                    style: TextStyle(color: color, fontSize: 12),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    message['name'] as String,
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 4),
                if (content.isNotEmpty)
                  IconButton(
                    tooltip: tr('复制结果'),
                    icon: const Icon(Icons.copy_outlined, size: 15),
                    visualDensity: VisualDensity.compact,
                    onPressed: () =>
                        Clipboard.setData(ClipboardData(text: content)),
                  ),
                RoleStatusBadge(
                  key: ValueKey('role-status-${message['id']}'),
                  label: tr(status),
                  status: status,
                ),
              ],
            ),
            if (message['final'] == true)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  tr('本轮汇总'),
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
            if ((message['model'] as String? ?? '').isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '${tr("执行模型：")}${message['model']}',
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFF65716B),
                  ),
                ),
              ),
            if ((latest['location'] ?? message['location']) != null)
              Tooltip(
                message: latest['reason'] ?? message['routeReason'] ?? '',
                child: Text(
                  [
                    if (message['reusedFrom'] != null) '沿用上轮',
                    (latest['location'] ?? message['location']) == 'cloud'
                        ? '☁ ${tr("云端")}'
                        : '● ${tr("本地")}',
                    if (message['createdAt'] != null &&
                        message['finishedAt'] != null)
                      '${DateTime.parse(message['finishedAt']).difference(DateTime.parse(message['createdAt'])).inSeconds} 秒',
                  ].join(' · '),
                  style: const TextStyle(fontSize: 11),
                ),
              ),
            if (message['reusedFrom'] != null &&
                message['status'] == 'completed')
              Text(tr('沿用上次成果')),
            if (message['status'] == 'failed' &&
                message['roleId'] != 'host' &&
                agent.runId == turn['id'] &&
                !agent.busy)
              TextButton.icon(
                onPressed: () => agent.replay(turn, role: message['roleId']),
                icon: const Icon(Icons.refresh),
                label: Text(tr('重试此专家并更新汇总')),
              ),
            if (message['fallbackFrom'] != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  'RWKV 未完成，已由主模型接管',
                  style: TextStyle(fontSize: 11, color: Colors.orange.shade800),
                ),
              ),
            if (usage.hasUsage)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  '${usage.estimated ? '≈ ' : ''}${tokenCount(usage.total)} tokens · 输出 ${tokenCount(usage.completionTokens)}${usage.inputComplete ? ' · 输入 ${tokenCount(usage.promptTokens)}' : ' · 输入未完整回传'}',
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFF65716B),
                  ),
                ),
              ),
            if (generation is Map && generation['physicalBatch'] != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '本角色 ${generation['tokensPerSecond'] == null ? '测速中' : '${(generation['tokensPerSecond'] as num).toStringAsFixed(1)} tok/s'} · 合批 B${generation['physicalBatch']}'
                  '${generation['batchTokensPerSecond'] == null ? '' : ' · 批次总解码 ${(generation['batchTokensPerSecond'] as num).toStringAsFixed(1)} tok/s'}',
                  style: const TextStyle(
                    fontSize: 11,
                    color: Color(0xFF65716B),
                  ),
                ),
              ),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (ownRecords.isNotEmpty)
                  RoleProcessPanel(
                    key: ValueKey(
                      'role-process-${turn['id']}-${message['id']}',
                    ),
                    live: running,
                    latestStep: ownRecords.last['id'] as String,
                    steps: ownRecords.length,
                    scrollId:
                        'role-process-scroll-${turn['id']}-${message['id']}',
                    child: TraceView(
                      key: ValueKey('role-traces-${message['id']}'),
                      agent: agent,
                      turn: turn,
                      traceIds: ownRecords
                          .map((record) => record['id'] as String)
                          .toSet(),
                      showHeading: false,
                      showAnswerDraft: false,
                      onExport: onExportTrace ?? () {},
                    ),
                  ),
                Container(
                  width: double.infinity,
                  margin: const EdgeInsets.only(top: 7),
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: .045),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (content.isNotEmpty || draft.isNotEmpty)
                        LiveRoleScroll(
                          key: ValueKey(
                            'role-answer-follow-${turn['id']}-${message['id']}',
                          ),
                          id: 'role-answer-scroll-${turn['id']}-${message['id']}',
                          live: running,
                          maxHeight: message['roleId'] == 'host' ? 520 : 360,
                          child: MarkdownBody(
                            sizedImageBuilder: (config) => Text(
                              config.alt ??
                                  config.title ??
                                  config.uri.toString(),
                            ),
                            data: content.isNotEmpty ? content : draft,
                            selectable: true,
                            styleSheet:
                                MarkdownStyleSheet.fromTheme(
                                  Theme.of(context),
                                ).copyWith(
                                  p: const TextStyle(
                                    fontSize: 13,
                                    height: 1.75,
                                    color: Color(0xFF303932),
                                  ),
                                  h1: const TextStyle(
                                    fontSize: 19,
                                    fontWeight: FontWeight.w700,
                                  ),
                                  h2: const TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  h3: const TextStyle(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  blockSpacing: 12,
                                  tableHead: const TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w600,
                                  ),
                                  tableBody: const TextStyle(
                                    fontSize: 12,
                                    height: 1.6,
                                  ),
                                  tableColumnWidth:
                                      const IntrinsicColumnWidth(),
                                  tableCellsPadding: const EdgeInsets.all(10),
                                  tableBorder: TableBorder.all(
                                    color: const Color(0xFFDCE5DF),
                                  ),
                                  tableHeadAlign: TextAlign.left,
                                ),
                          ),
                        ),
                      if (running) ...[
                        if (draft.isNotEmpty) const SizedBox(height: 10),
                        Row(
                          children: [
                            SizedBox(
                              width: 14,
                              height: 14,
                              child: CircularProgressIndicator(
                                strokeWidth: 1.6,
                                color: color,
                              ),
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                latest['progress'] as String? ?? modelStatus,
                                style: const TextStyle(
                                  fontSize: 12,
                                  color: Colors.grey,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (draft.isNotEmpty)
                          const Text(
                            '生成中，尚未提交',
                            style: TextStyle(fontSize: 11, color: Colors.grey),
                          ),
                      ],
                      if (message['error'] != null)
                        Text(
                          message['error'] as String,
                          style: const TextStyle(
                            color: Colors.redAccent,
                            fontSize: 12,
                          ),
                        ),
                    ],
                  ),
                ),
                if (message['final'] == true) files ?? const SizedBox.shrink(),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

Color roleStatusColor(String status) => switch (status) {
  '正在处理' => const Color(0xFF2563EB),
  '正在分工' => const Color(0xFF7C3AED),
  '已完成' || '已提交' || '已复核' => const Color(0xFF15803D),
  '失败' || '无法继续' => const Color(0xFFDC2626),
  '等待模型资源' => const Color(0xFFB45309),
  '已中断' => const Color(0xFFC2410C),
  '部分完成' => const Color(0xFFA16207),
  '已取消' || '未分配' || '未参与' => const Color(0xFF6B7280),
  _ => const Color(0xFF64748B),
};

class RoleStatusBadge extends StatelessWidget {
  const RoleStatusBadge({super.key, required this.label, required this.status});
  final String label;
  final String status;

  @override
  Widget build(BuildContext context) {
    final color = roleStatusColor(status);
    final icon = switch (status) {
      '已完成' || '已提交' || '已复核' => Icons.check_circle_outline,
      '正在处理' || '正在分工' => Icons.autorenew,
      '失败' || '无法继续' => Icons.error_outline,
      '已中断' || '已取消' => Icons.pause_circle_outline,
      _ => Icons.schedule,
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
      decoration: BoxDecoration(
        color: color.withValues(alpha: .09),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 13),
          const SizedBox(width: 4),
          Flexible(
            child: Text(label, style: TextStyle(fontSize: 11, color: color)),
          ),
        ],
      ),
    );
  }
}
