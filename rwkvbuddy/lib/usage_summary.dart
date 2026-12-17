import 'package:flutter/material.dart';
import 'agent_controller.dart';
import 'cost_center.dart';

String tokenCount(num count) => count.toInt().toString().replaceAllMapped(
  RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
  (match) => '${match[1]},',
);

class TokenUsage {
  TokenUsage(Iterable<Json> records, {Map? ocr}) {
    final metrics = [
      for (final record in records)
        if (['model', 'html', 'routing', 'ocr'].contains(record['kind']) &&
            record['generation'] is Map)
          record['generation'] as Map,
      if (ocr != null && !records.any((record) => record['kind'] == 'ocr')) ocr,
    ];
    for (final metric in metrics) {
      final output = metric['completionTokens'] as num? ?? 0;
      final input = metric['promptTokens'] as num?;
      completionTokens += output.toInt();
      promptTokens += input?.toInt() ?? 0;
      inputComplete =
          inputComplete && input != null && metric['inputComplete'] != false;
      estimated = estimated || metric['source'] == 'estimated';
    }
    hasUsage = metrics.isNotEmpty;
  }

  int promptTokens = 0;
  int completionTokens = 0;
  bool inputComplete = true;
  bool estimated = false;
  bool hasUsage = false;
  int get total => promptTokens + completionTokens;
  double referenceCost(Json prices) =>
      (promptTokens * (prices['inputPerMillion'] as num? ?? 0) +
          completionTokens * (prices['outputPerMillion'] as num? ?? 0)) /
      1000000;
}

class UsageSummary extends StatelessWidget {
  const UsageSummary({
    super.key,
    required this.agent,
    required this.turn,
    required this.records,
  });
  final AgentController agent;
  final Json turn;
  final List<Json> records;

  @override
  Widget build(BuildContext context) {
    if (turn['mode'] == 'local') return const SizedBox.shrink();
    final usage = TokenUsage(
      records,
      ocr: turn['ocrProgress']?['usage'] as Map?,
    );
    final ledger = Ledger(agent.uiLanguage);
    String tx(String zh, String en) => agent.uiLanguage == 'en' ? en : zh;
    for (final r in [
      ...agent.turns,
      {...turn, 'traces': records},
    ])
      ledger.add(r);
    final tracked =
        turn['routing'] != null || agent.turns.any((r) => r['routing'] != null);
    final prices = agent.usageComparison;
    final configured =
        prices['inputPerMillion'] is num && prices['outputPerMillion'] is num;
    final selfHosted = prices['selfHosted'] == true;
    final amount = usage.referenceCost(prices);
    final formattedAmount = amount > 0 && amount < .01
        ? '< \$0.01'
        : '≈ \$${amount.toStringAsFixed(2)}';
    final details = [
      '本轮分析、重试、网页和 OCR 的已记录用量；≈ 表示估算。',
      if (usage.hasUsage && !usage.inputComplete) '部分输入 token 未回传，费用仅按已记录部分估算。',
      if (configured)
        '参考单价：输入 \$${prices['inputPerMillion']} / 百万，输出 \$${prices['outputPerMillion']} / 百万 tokens。',
      if (configured && selfHosted) '预计节省仅对比云端 API 费用，不含硬件、电费等成本。',
    ].join(' ');
    return Container(
      key: ValueKey('usage-summary-${turn['id']}'),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F6F4),
        border: Border.all(color: const Color(0xFFDCE8E1)),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Expanded(
            child: InkWell(
              onTap: () => showDialog<void>(
                context: context,
                builder: (ctx) => AlertDialog(
                  title: Text(
                    tx(
                      '会话累计 · 按调用时参考价估算',
                      'Conversation totals at reference rates',
                    ),
                  ),
                  content: SizedBox(
                    width: 570,
                    child: SingleChildScrollView(
                      child: SelectableText(
                        '${ledger.label}\n${ledger.calls.join("\n\n")}',
                      ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(tx('关闭', 'Close')),
                    ),
                  ],
                ),
              ),
              child: Tooltip(
                key: ValueKey('usage-details-${turn['id']}'),
                message: tracked
                    ? tx(
                        '会话累计 · ${ledger.label}\n点击展开每轮明细',
                        '${ledger.label}\nOpen for details',
                      )
                    : details,
                child: Align(
                  alignment: Alignment.centerLeft,
                  heightFactor: 1,
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    alignment: Alignment.centerLeft,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          tracked
                              ? '${ledger.t("本地")} ${ledger.tokensOf(ledger.local)} tokens · ${ledger.t("云端")} ${ledger.tokensOf(ledger.cloud)} tokens'
                              : '${usage.estimated ? '≈ ' : ''}${tokenCount(usage.total)} tokens',
                          key: ValueKey('usage-total-${turn['id']}'),
                          maxLines: 1,
                          style: const TextStyle(fontSize: 13),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          tracked
                              ? '· ${ledger.t("估算节省")} ${ledger.saved}'
                              : configured
                              ? '· ${selfHosted ? '预计节省' : '参考费用'} $formattedAmount'
                              : '· 费用待设置',
                          key: ValueKey('usage-cost-${turn['id']}'),
                          maxLines: 1,
                          style: const TextStyle(
                            fontSize: 13,
                            color: Color(0xFF277650),
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          const SizedBox(width: 8),
          SizedBox(
            width: 28,
            height: 28,
            child: IconButton(
              key: ValueKey('usage-edit-${turn['id']}'),
              tooltip: tx(
                configured ? '调整对比单价' : '设置费用对比',
                'Edit reference rates',
              ),
              padding: EdgeInsets.zero,
              iconSize: 16,
              onPressed: () => showUsagePriceDialog(context, agent),
              icon: const Icon(Icons.tune),
            ),
          ),
        ],
      ),
    );
  }
}

Future<void> showUsagePriceDialog(
  BuildContext context,
  AgentController agent,
) async {
  final result = await showDialog<Json>(
    context: context,
    builder: (context) => _UsagePriceDialog(
      initial: agent.referencePrice,
      model: agent.comparisonModel,
      english: agent.uiLanguage == 'en',
    ),
  );
  if (result != null) agent.setUsageComparison(result);
}

class _UsagePriceDialog extends StatefulWidget {
  const _UsagePriceDialog({
    required this.initial,
    required this.model,
    required this.english,
  });
  final String model;
  final bool english;
  final Json initial;
  @override
  State<_UsagePriceDialog> createState() => _UsagePriceDialogState();
}

class _UsagePriceDialogState extends State<_UsagePriceDialog> {
  Json? get reference => officialReferencePrice(widget.model);
  String tr(String zh, String en) => widget.english ? en : zh;
  late final name = TextEditingController(
    text: widget.initial['name'] as String? ?? '',
  );
  late final input = TextEditingController(
    text: '${widget.initial['inputPerMillion'] ?? ''}',
  );
  late final output = TextEditingController(
    text: '${widget.initial['outputPerMillion'] ?? ''}',
  );
  late bool selfHosted = widget.initial['selfHosted'] == true;
  String? error;

  @override
  void dispose() {
    name.dispose();
    input.dispose();
    output.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('费用对比单价', 'Reference rates')),
    content: SizedBox(
      width: 420,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.model.isNotEmpty) Text(widget.model),
            Text(
              reference == null
                  ? tr(
                      '暂无此模型的官方参考价。请手动填写，未配置时金额不可计算。',
                      'No published rate on file. Enter prices to enable estimates.',
                    )
                  : '${tr("官方参考价", "Reference rates")} · ${reference!["name"]} · ${reference!["pricingCheckedOn"]}',
            ),
            Text(
              tr(
                '按连接与模型分别保存，估算结果不代表账单。',
                'Saved per connection and model. Estimates only.',
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: name,
              decoration: InputDecoration(
                labelText: tr('对比模型名称（选填）', 'Reference model (optional)'),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('usage-input-price'),
              controller: input,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: tr(
                  '输入价格（美元 / 百万 tokens）',
                  'Input (USD / 1M tokens)',
                ),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('usage-output-price'),
              controller: output,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: InputDecoration(
                labelText: tr(
                  '输出价格（美元 / 百万 tokens）',
                  'Output (USD / 1M tokens)',
                ),
              ),
            ),
            const SizedBox(height: 12),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: selfHosted,
              onChanged: (value) => setState(() => selfHosted = value == true),
              title: Text(
                tr(
                  '当前为自部署，展示预计节省的云端 API 费用',
                  'Estimate cloud savings for self-hosted models',
                ),
              ),
              subtitle: Text(
                tr(
                  '不含硬件、电费等成本；收费 API 连接请保持关闭。',
                  'Excludes hardware and electricity. Disable for paid APIs.',
                ),
              ),
              controlAffinity: ListTileControlAffinity.leading,
            ),
            if (error != null)
              Text(error!, style: const TextStyle(color: Colors.red)),
          ],
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: reference == null
            ? null
            : () => Navigator.pop(context, reference),
        child: Text(tr('恢复默认', 'Restore rates')),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(tr('取消', 'Cancel')),
      ),
      FilledButton(
        onPressed: () {
          final inputPrice = double.tryParse(input.text.trim());
          final outputPrice = double.tryParse(output.text.trim());
          if (inputPrice == null ||
              outputPrice == null ||
              !inputPrice.isFinite ||
              !outputPrice.isFinite ||
              inputPrice < 0 ||
              outputPrice < 0) {
            setState(
              () => error = tr(
                '请输入大于或等于 0 的有效美元单价',
                'Enter a non-negative USD rate',
              ),
            );
            return;
          }
          Navigator.pop(context, <String, dynamic>{
            'name': name.text.trim().isEmpty ? '自定义单价' : name.text.trim(),
            'inputPerMillion': inputPrice,
            'outputPerMillion': outputPrice,
            'selfHosted': selfHosted,
          });
        },
        child: Text(tr('保存单价', 'Save rates')),
      ),
    ],
  );
}
