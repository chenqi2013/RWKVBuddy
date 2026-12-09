import 'package:flutter/material.dart';
import 'agent_controller.dart';

String tokenCount(num count) => count.toInt().toString().replaceAllMapped(
  RegExp(r'(\d)(?=(\d{3})+(?!\d))'),
  (match) => '${match[1]},',
);

class TokenUsage {
  TokenUsage(Iterable<Json> records, {Map? ocr}) {
    final metrics = [
      for (final record in records)
        if ((record['kind'] == 'model' || record['kind'] == 'html') &&
            record['generation'] is Map)
          record['generation'] as Map,
      if (ocr != null) ocr,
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
    final prices = agent.usageComparison;
    final configured =
        prices['inputPerMillion'] is num && prices['outputPerMillion'] is num;
    final selfHosted = prices['selfHosted'] == true;
    final amount = usage.referenceCost(prices);
    return Container(
      key: ValueKey('usage-summary-${turn['id']}'),
      margin: const EdgeInsets.symmetric(vertical: 10),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: const Color(0xFFF1F6F4),
        border: Border.all(color: const Color(0xFFDCE8E1)),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          LayoutBuilder(
            builder: (context, constraints) {
              final metrics = Wrap(
                spacing: 28,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('本轮已记录用量', style: TextStyle(fontSize: 12)),
                      const SizedBox(height: 4),
                      Text(
                        '${usage.estimated ? '≈ ' : ''}${tokenCount(usage.total)} tokens',
                        key: ValueKey('usage-total-${turn['id']}'),
                        style: const TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      Text(
                        '${usage.inputComplete && usage.hasUsage ? '输入 ${tokenCount(usage.promptTokens)}' : '输入 ${usage.promptTokens > 0 ? '≥ ${tokenCount(usage.promptTokens)}' : '未回传'}'} · 输出 ${tokenCount(usage.completionTokens)}',
                        style: const TextStyle(
                          fontSize: 12,
                          color: Color(0xFF53665B),
                        ),
                      ),
                    ],
                  ),
                  if (configured)
                    Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          selfHosted ? '预计节省云端 API 费用' : '云端 API 费用参考',
                          style: const TextStyle(fontSize: 12),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          '≈ \$${amount.toStringAsFixed(amount > 0 && amount < .01 ? 6 : 4)}',
                          key: ValueKey('usage-cost-${turn['id']}'),
                          style: const TextStyle(
                            fontSize: 24,
                            color: Color(0xFF277650),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          '${prices['name'] ?? '自定义单价'} · 按已记录用量估算',
                          style: const TextStyle(
                            fontSize: 11,
                            color: Color(0xFF53665B),
                          ),
                        ),
                      ],
                    ),
                ],
              );
              final edit = TextButton.icon(
                key: ValueKey('usage-edit-${turn['id']}'),
                onPressed: () => showUsagePriceDialog(context, agent),
                icon: const Icon(Icons.tune, size: 16),
                label: Text(configured ? '调整对比单价' : '设置费用对比'),
              );
              if (constraints.maxWidth < 560) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Align(alignment: Alignment.centerRight, child: edit),
                    const SizedBox(height: 4),
                    metrics,
                  ],
                );
              }
              return Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: metrics),
                  const SizedBox(width: 12),
                  edit,
                ],
              );
            },
          ),
          const SizedBox(height: 8),
          Text(
            [
              '统计本轮分析、重试和 OCR 的已回传用量；≈ 表示估算。',
              if (usage.hasUsage && !usage.inputComplete)
                '部分输入 token 未回传，合计和费用尚不完整。',
              if (!configured) '设置对比单价后显示美元费用估算。',
              if (configured)
                '参考单价：输入 \$${prices['inputPerMillion']} / 百万，输出 \$${prices['outputPerMillion']} / 百万 tokens。',
              if (prices['pricingCheckedOn'] != null)
                '默认公开价核对日期：${prices['pricingCheckedOn']}；可编辑。',
              if (configured && selfHosted) '仅对比云端 API 费用，不含硬件、电费等运行成本。',
            ].join(' '),
            style: const TextStyle(
              fontSize: 11,
              color: Color(0xFF65766C),
              height: 1.5,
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
    builder: (context) => _UsagePriceDialog(initial: agent.usageComparison),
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
            const Text('填写用来对比的云端模型单价。金额按已记录 token 估算，不代表账单。'),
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
