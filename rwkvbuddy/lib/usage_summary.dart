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
    final ledger = Ledger();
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
                  title: const Text('会话累计 · 按调用时参考价估算'),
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
                      child: const Text('关闭'),
                    ),
                  ],
                ),
              ),
              child: Tooltip(
                key: ValueKey('usage-details-${turn['id']}'),
                message: tracked ? '会话累计 · ${ledger.label}\n点击展开每轮明细' : details,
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
                              ? '本地 ${ledger.local.tokens} tokens · 云端 ${ledger.cloud.tokens} tokens'
                              : '${usage.estimated ? '≈ ' : ''}${tokenCount(usage.total)} tokens',
                          key: ValueKey('usage-total-${turn['id']}'),
                          maxLines: 1,
                          style: const TextStyle(fontSize: 13),
                        ),
                        const SizedBox(width: 10),
                        Text(
                          tracked
                              ? '· 估算节省 ${ledger.saved}'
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
              tooltip: configured ? '调整对比单价' : '设置费用对比',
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
    builder: (context) => _UsagePriceDialog(initial: agent.referencePrice),
  );
  if (result != null) agent.setUsageComparison(result);
}

class _UsagePriceDialog extends StatefulWidget {
  const _UsagePriceDialog({required this.initial});
  final Json initial;
  @override
  State<_UsagePriceDialog> createState() => _UsagePriceDialogState();
}

class _UsagePriceDialogState extends State<_UsagePriceDialog> {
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
    title: const Text('费用对比单价'),
    content: SizedBox(
      width: 420,
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              '输入与输出按当前云端连接分别保存。恢复默认使用 DeepSeek Flash 非高峰、未缓存参考价（2026-12-02），估算结果不代表账单。',
            ),
            const SizedBox(height: 16),
            TextField(
              controller: name,
              decoration: const InputDecoration(labelText: '对比模型名称（选填）'),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('usage-input-price'),
              controller: input,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: '输入价格（美元 / 百万 tokens）',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('usage-output-price'),
              controller: output,
              keyboardType: const TextInputType.numberWithOptions(
                decimal: true,
              ),
              decoration: const InputDecoration(
                labelText: '输出价格（美元 / 百万 tokens）',
              ),
            ),
            const SizedBox(height: 12),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              value: selfHosted,
              onChanged: (value) => setState(() => selfHosted = value == true),
              title: const Text('当前为自部署，展示预计节省的云端 API 费用'),
              subtitle: const Text('不含硬件、电费等成本；收费 API 连接请保持关闭。'),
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
        onPressed: () => Navigator.pop(context, {...defaultUsageComparison}),
        child: const Text('恢复默认'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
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
            setState(() => error = '请输入大于或等于 0 的有效美元单价');
            return;
          }
          Navigator.pop(context, <String, dynamic>{
            'name': name.text.trim().isEmpty ? '自定义单价' : name.text.trim(),
            'inputPerMillion': inputPrice,
            'outputPerMillion': outputPrice,
            'selfHosted': selfHosted,
          });
        },
        child: const Text('保存单价'),
      ),
    ],
  );
}
