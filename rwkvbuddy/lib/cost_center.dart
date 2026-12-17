import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'agent_controller.dart';
import 'workspace_language.dart';

class Meter {
  int input = 0, output = 0, count = 0, missing = 0, unknownTokens = 0;
  double usd = 0;
  int get total => input + output;
  bool get complete => count > 0 && missing == 0;
  String get amount => complete ? '≈ \$${usd.toStringAsFixed(2)} USD' : '不可计算';
  String get tokens => count == 0
      ? '—'
      : unknownTokens == count && total == 0
      ? '未回传'
      : '$total${unknownTokens > 0 ? '（部分）' : ''}';
  void add(Map? g, Map? price) {
    count++;
    if (g == null || g['source'] == 'estimated') {
      missing++;
      unknownTokens++;
      return;
    }
    final x = g['promptTokens'], y = g['completionTokens'];
    bool valid(Object? number) =>
        number is num && number.isFinite && number >= 0;
    if (valid(x)) input += (x as num).toInt();
    if (valid(y)) output += (y as num).toInt();
    final inRate = price?['inputPerMillion'],
        outRate = price?['outputPerMillion'];
    if (!valid(x) || !valid(y) || g['inputComplete'] == false) {
      unknownTokens++;
      missing++;
      return;
    }
    if (!valid(inRate) || !valid(outRate)) {
      missing++;
      return;
    }
    usd += (x * inRate + y * outRate) / 1000000;
  }
}

class Ledger {
  Ledger([this.language = 'zh']);
  final String language;
  String t(String key) => ui(language, key);
  String tokensOf(Meter m) => language == 'en'
      ? m.tokens
            .replaceAll('未回传', 'Not reported')
            .replaceAll('（部分）', ' (partial)')
      : m.tokens;
  String amountOf(Meter m) => t(m.amount);
  final local = Meter(), cloud = Meter();
  final people = <String, Meter>{};
  final days = <String, Meter>{};
  final calls = <String>[];
  final models = <String>{};
  String get breakdown => [
    if (local.count > 0)
      '${t("本地")} ${t("输入")} ${local.input} / ${t("输出")} ${local.output}',
    if (cloud.count > 0)
      '${t("云端")} ${t("输入")} ${cloud.input} / ${t("输出")} ${cloud.output}',
  ].join(' · ');
  final seen = <String>{};
  int unknown = 0;
  String get mode => local.count > 0
      ? cloud.count > 0
            ? '端云协同'
            : '纯本地'
      : cloud.count > 0
      ? '纯云端'
      : '未记录';
  String get saved => unknown > 0 ? t('不可计算') : amountOf(local);
  String get label =>
      '${t("本地")} ${tokensOf(local)} tokens · ${t("估算节省")} $saved · ${t("云端")} ${tokensOf(cloud)} tokens';
  void add(Json run) {
    final routing = run['routing'];
    final turnPrice = routing?['price'] as Map?;
    final decisions = (routing?['decisions'] as List? ?? []).cast<Map>();
    for (final r in run['traces'] as List? ?? []) {
      final kind = r['kind'];
      final price = r['price'] as Map? ?? turnPrice;
      if (!['model', 'html', 'routing', 'ocr'].contains(kind)) continue;
      if (r['id'] != null && !seen.add('${run['id']}/${r['id']}')) continue;
      final stage = kind == 'model' ? 'analysis' : kind;
      final matching = decisions
          .where((d) => d['stage'] == stage && d['model'] == r['name'])
          .toList();
      final d = matching.map((m) => m['location']).toSet().length == 1
          ? matching.last
          : null;
      final loc =
          r['location'] ??
          r['context']?['route']?['location'] ??
          r['input']?['location'] ??
          (kind == 'routing' ? 'edge' : d?['location']);
      final name =
          (run['team']?['members'] as List? ?? [])
              .where((m) => m['id'] == r['roleId'])
              .firstOrNull?['name'] ??
          (r['roleId'] == 'host' ? '主持人' : run['persona']?['name'] ?? 'Buddy');
      final metrics = r['generation'] as Map?;
      if (r['name'] != null) models.add(r['name']);
      final day =
          (DateTime.tryParse(
                    '${r['startedAt'] ?? run['createdAt']}',
                  )?.toLocal().toString() ??
                  '时间未知')
              .split(' ')
              .first;
      if (loc == 'edge') {
        local.add(metrics, price);
        (people[name] ??= Meter()).add(metrics, price);
        (days[day] ??= Meter()).add(metrics, price);
      } else if (loc == 'cloud') {
        cloud.add(metrics, price);
      } else {
        unknown++;
      }
      if (language == 'en') {
        calls.add(
          '$name · ${r["name"]} · ${loc == 'cloud'
              ? 'Cloud'
              : loc == 'edge'
              ? 'Local'
              : 'Unknown'} · ${metrics?['source'] == 'estimated' ? 'Estimated ' : ''}Input ${metrics?['promptTokens'] ?? '—'} / Output ${metrics?['completionTokens'] ?? '—'} · ${r["reason"] ?? d?["reason"] ?? ""}\n${r['startedAt'] ?? ''}  ${r['id'] ?? ''}  USD / 1M ${price?['inputPerMillion'] ?? '—'} / ${price?['outputPerMillion'] ?? '—'}',
        );
        continue;
      }
      calls.add(
        '$name · ${r["name"]} · ${loc == 'cloud'
            ? '云端'
            : loc == 'edge'
            ? '本地'
            : '位置未知'} · ${metrics?['source'] == 'estimated' ? '估算' : ''}输入 ${metrics?['promptTokens'] ?? '—'} / 输出 ${metrics?['completionTokens'] ?? '—'} · ${r["reason"] ?? d?["reason"] ?? ""}\n${r['startedAt'] ?? ''}  ${r['id'] ?? ''}  参考 USD/百万 ${price?['inputPerMillion'] ?? '—'} / ${price?['outputPerMillion'] ?? '—'}',
      );
    }
  }
}

List<Json> readBills(String root) {
  final rows = <Json>[];
  if (root.isEmpty) return rows;
  for (final folder in Directory(
    root,
  ).listSync(followLinks: false).whereType<Directory>()) {
    if (!RegExp(r'[a-f0-9-]{36}$').hasMatch(folder.path)) continue;
    try {
      final r =
          jsonDecode(File('${folder.path}/run.json').readAsStringSync())
              as Json;
      rows.add(bill(r));
    } on FileSystemException {
      continue;
    } on FormatException {
      continue;
    }
  }
  return rows;
}

Json bill(Json r) => {
  for (final k in [
    'id',
    'conversationId',
    'createdAt',
    'question',
    'title',
    'team',
    'persona',
  ])
    k: r[k],
  'routing': r['routing'],
  'traces': [
    for (final t in r['traces'] as List? ?? [])
      if (['model', 'html', 'routing', 'ocr'].contains(t['kind']))
        {
          for (final k in [
            'id',
            'kind',
            'location',
            'roleId',
            'name',
            'reason',
            'startedAt',
            'price',
            'generation',
          ])
            k: t[k],
        },
  ],
};

class CostCenter extends StatefulWidget {
  const CostCenter(this.agent, {super.key});
  final AgentController agent;
  @override
  State<CostCenter> createState() => _Costs();
}

class _Costs extends State<CostCenter> {
  late final future = widget.agent.exhibition
      ? Future.value(<Json>[])
      : compute(readBills, widget.agent.dataRoot);
  String query = '', mode = '全部';
  int days = 0;
  String tr(String k) => ui(widget.agent.uiLanguage, k);
  @override
  Widget build(BuildContext context) => Dialog(
    child: SizedBox(
      width: 920,
      height: 760,
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    tr('算力与成本中心'),
                    style: Theme.of(context).textTheme.titleLarge,
                  ),
                ),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
            Wrap(
              spacing: 6,
              children: [
                for (final e in const {
                  1: '今日',
                  7: '近 7 天',
                  30: '近 30 天',
                  0: '全部时间',
                }.entries)
                  ChoiceChip(
                    label: Text(tr(e.value)),
                    selected: e.key == days,
                    onSelected: (_) => setState(() => days = e.key),
                  ),
                DropdownButton<String>(
                  value: mode,
                  items: [
                    for (final s in ['全部', '纯本地', '端云协同', '纯云端', '未记录'])
                      DropdownMenuItem(value: s, child: Text(tr(s))),
                  ],
                  onChanged: (v) => setState(() => mode = v!),
                ),
                SizedBox(
                  width: 175,
                  child: TextField(
                    decoration: InputDecoration(
                      hintText: tr('搜索任务'),
                      prefixIcon: const Icon(Icons.search),
                    ),
                    onChanged: (s) => setState(() => query = s.toLowerCase()),
                  ),
                ),
              ],
            ),
            Expanded(
              child: FutureBuilder<List<Json>>(
                future: future,
                builder: (context, s) {
                  if (s.hasError) return Text('读取记录失败 ${s.error}');
                  if (!s.hasData)
                    return const Center(child: CircularProgressIndicator());
                  final a = widget.agent;
                  final all =
                      {
                        for (final r in [
                          ...s.data!,
                          ...a.turns,
                          if (a.run != null) {...a.run!, 'traces': a.traces},
                        ])
                          r['id']: r,
                      }.values.toList()..sort(
                        (a, b) =>
                            '${a["createdAt"]}'.compareTo('${b["createdAt"]}'),
                      );
                  final now = DateTime.now(),
                      since = DateTime(now.year, now.month, now.day - days + 1);
                  final groups = <String, List<Json>>{};
                  for (final r in all) {
                    if (days > 0 &&
                        (DateTime.tryParse(
                              '${r["createdAt"]}',
                            )?.isBefore(since) ??
                            true))
                      continue;
                    (groups[r['conversationId'] ?? r['id']] ??= []).add(r);
                  }
                  final total = Ledger(a.uiLanguage);
                  final entries = <Widget>[];
                  for (final turns in groups.values.toList().reversed) {
                    final ledger = Ledger(a.uiLanguage);
                    for (final r in turns) {
                      ledger.add(r);
                    }
                    if (mode != '全部' && mode != ledger.mode) continue;
                    if (!turns.any(
                      (r) =>
                          '${r["title"]} ${r["question"]} ${r["team"]?["name"]}'
                              .toLowerCase()
                              .contains(query),
                    ))
                      continue;
                    for (final r in turns) {
                      total.add(r);
                    }
                    final r = turns.first;
                    entries.add(
                      ExpansionTile(
                        title: Text(
                          '${tr(r['team'] == null ? '对话' : '专家团')} · ${turns.where((e) => e["title"] != null).lastOrNull?['title'] ?? r['question']}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        subtitle: Text(
                          '${DateTime.tryParse('${r['createdAt']}')?.toLocal().toString().split('.').first ?? ''} · ${tr(ledger.mode)} · ${ledger.label}',
                        ),
                        children: [
                          for (final turn in turns)
                            ListTile(
                              title: Text(turn['question'] ?? ''),
                              subtitle: SelectableText(
                                (Ledger(
                                  a.uiLanguage,
                                )..add(turn)).calls.join('\n'),
                              ),
                            ),
                        ],
                      ),
                    );
                  }
                  final people = total.people.entries.toList()
                    ..sort((a, b) => b.value.total.compareTo(a.value.total));
                  final dates = total.days.keys.toList()..sort();
                  return ListView(
                    children: [
                      const Divider(),
                      Text(
                        total.label,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Text(tr('按实际调用和当时参考价估算，非账单。缺少费率或用量时不可计算。')),
                      if (total.unknown > 0)
                        Text('${total.unknown} 次调用未记录执行位置，未计入节省'),
                      if (dates.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        Text(tr('每日节省趋势 · 本地 Tokens / USD')),
                        SizedBox(
                          height: 138,
                          child: CustomPaint(
                            painter: _Trend([
                              for (final d in dates) total.days[d]!,
                            ]),
                          ),
                        ),
                        SingleChildScrollView(
                          scrollDirection: Axis.horizontal,
                          child: Row(
                            children: [
                              for (final d in dates)
                                Padding(
                                  padding: const EdgeInsets.all(6),
                                  child: Text(
                                    '$d\n${total.tokensOf(total.days[d]!)} tokens\n${total.amountOf(total.days[d]!)}',
                                  ),
                                ),
                            ],
                          ),
                        ),
                        Text(
                          tr('员工贡献排行'),
                          style: Theme.of(context).textTheme.titleMedium,
                        ),
                        for (final p in people)
                          ListTile(
                            dense: true,
                            title: Text(p.key),
                            subtitle: LinearProgressIndicator(
                              value:
                                  p.value.total /
                                  math.max(1, total.local.total),
                            ),
                            trailing: Text(
                              '${total.tokensOf(p.value)} tokens · ${total.amountOf(p.value)}',
                            ),
                          ),
                      ],
                      const Divider(),
                      ...entries,
                      if (entries.isEmpty) Center(child: Text(tr('暂无记录'))),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _Trend extends CustomPainter {
  _Trend(this.values);
  final List<Meter> values;
  @override
  void paint(Canvas canvas, Size size) {
    for (final money in [false, true]) {
      final series = values
          .map(
            (m) => money
                ? (m.complete ? m.usd : null)
                : m.unknownTokens > 0
                ? null
                : m.total.toDouble(),
          )
          .toList();
      final maxValue = series.whereType<double>().fold<double>(0, math.max);
      final brush = Paint()
        ..color = money ? Colors.deepOrange : Colors.teal
        ..strokeWidth = 2;
      Offset? last;
      for (int i = 0; i < series.length; i++) {
        if (series[i] == null) {
          last = null;
          continue;
        }
        final p = Offset(
          10 + i * (size.width - 20) / math.max(1, series.length - 1),
          size.height -
              10 -
              (size.height - 28) * series[i]! / (maxValue == 0 ? 1 : maxValue) -
              (money ? 6 : 0),
        );
        if (last != null) canvas.drawLine(last, p, brush);
        canvas.drawCircle(p, 3, brush);
        last = p;
      }
    }
  }

  @override
  bool shouldRepaint(_Trend old) => true;
}
