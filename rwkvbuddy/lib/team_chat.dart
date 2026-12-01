import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'agent_controller.dart';
import 'team_builder.dart';
import 'trace_view.dart';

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
    final visibleMessages = [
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
      ...messages,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: [
              const Icon(Icons.groups_outlined, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  team['name'] as String,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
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
              Chip(
                visualDensity: VisualDensity.compact,
                label: Text(
                  '${member['name']} · ${_memberStatus(member['id'] as String, messages)}',
                  style: const TextStyle(fontSize: 11),
                ),
              ),
          ],
        ),
        if ((turn['tasks'] as Map? ?? {}).isNotEmpty)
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
        for (var index = 0; index < visibleMessages.length; index++)
          _message(context, visibleMessages[index], records, index),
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
          title: const Text('公共资料准备', style: TextStyle(fontSize: 12)),
          children: [trace],
        ),
        if (onExport != null)
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: onExport,
              icon: const Icon(Icons.download_outlined, size: 16),
              label: const Text('导出讨论记录'),
            ),
          ),
      ],
    );
  }

  bool _isPlanning(Json record) =>
      record['roleId'] == 'host' &&
      record['kind'] == 'model' &&
      record['input']?['members'] is List;

  String _memberStatus(String id, List<Json> messages) {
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
    if (matches.isEmpty) return turn['status'] == 'running' ? '等待发言' : '未参与';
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
    final running =
        message['status'] == 'running' && turn['status'] == 'running';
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
    final hasTokens = generation is Map &&
        (generation['completionTokens'] as num? ?? 0) > 0;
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
    return Padding(
      key: ValueKey('role-message-${message['id']}'),
      padding: const EdgeInsets.only(top: 20, bottom: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          CircleAvatar(
            radius: 17,
            backgroundColor: color.withValues(alpha: .12),
            child: Text(
              (message['name'] as String).characters.first,
              style: TextStyle(color: color, fontSize: 13),
            ),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Text(
                      message['name'] as String,
                      style: const TextStyle(
                        fontWeight: FontWeight.w600,
                        fontSize: 12,
                      ),
                    ),
                    const SizedBox(width: 8),
                    Text(
                      running
                          ? message['kind'] == 'planning'
                                ? '正在分工'
                                : latest['phase'] == 'queued'
                                ? '等待模型资源'
                                : '正在处理'
                          : message['status'] == 'running'
                          ? '已中断'
                          : statusLabel(message['status'] as String?),
                      style: TextStyle(fontSize: 11, color: color),
                    ),
                  ],
                ),
                if (ownRecords.isNotEmpty)
                  ExpansionTile(
                    key: ValueKey(
                      'role-process-${turn['id']}-${message['id']}',
                    ),
                    tilePadding: EdgeInsets.zero,
                    initiallyExpanded: running,
                    title: Text(
                      '执行过程 · ${ownRecords.length} 步',
                      style: const TextStyle(fontSize: 12),
                    ),
                    children: [
                      TraceView(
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
                    ],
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
                        MarkdownBody(
                          data: content.isNotEmpty ? content : draft,
                          selectable: true,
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
          ),
        ],
      ),
    );
  }
}
