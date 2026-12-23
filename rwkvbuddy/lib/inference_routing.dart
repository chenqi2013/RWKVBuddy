import 'dart:io';

const cloudRoutingPreset = <String, dynamic>{
  'id': 'rwkv-cloud-shenzhen',
  'name': 'RWKV 云端',
  'baseUrl': 'http://115.29.220.210:58866/v1',
  'model': 'rwkv-ds41f-1017',
  'protocol': 'chat',
  'inferenceMode': 'online',
  'executionLocation': 'cloud',
  'concurrency': 99,
  'maxTokens': 4096,
  'temperature': .2,
  'requestTimeoutSeconds': 900,
  'jsonOutput': true,
  'enableThinking': false,
  'supportsVision': true,
  'logprobs': false,
  'htmlTransport': 'openai-chat',
};

// Early check for visible inputs, before requiring a cloud key. The service
// also checks extracted document text, OCR results and later tool responses.
final _financialInput = RegExp(
  r'财务|财报|财税|会计报表|会计凭证|审计底稿|记账凭证|科目余额|总[账帐]|明细[账帐]|[账帐]簿|[账帐]龄|对[账帐]|发票|报销|纳税|增值税|税额|价税合计|开票金额|银行流水|资金流水|交易流水|现金日记[账帐]|[账帐]单|收支明细|收支表|收支记录|资金台[账帐]|收款明细|付款明细|应收[账帐款]|应付[账帐款]|资产负债|损益表|现金流|营收|营业收入|销售额|销售收入|销售数据|销售明细|销售报表|销售台[账帐]|营业成本|销售成本|成本(?:表|核算|分析|明细)|利润|毛利|净利率|预算表|预算执行|费用明细|工资单|工资表|薪资表|薪资明细'
  r'|(?:^|[^a-z])(?:financ(?:e|ial)|invoices?|balance[ _-]?sheet|income[ _-]?statement|bank[ _-]?statement|cash[ _-]?flow|accounts?[ _-]?(?:payable|receivable)|payroll|(?:general[ _-]?)?ledger|revenue|gross[ _-]?(?:profit|margin)|net[ _-]?profit|p&l)(?![a-z])',
  caseSensitive: false,
);

bool hasFinancialInput(Iterable<String> inputs) =>
    inputs.any(_financialInput.hasMatch);

String connectionExecutionLocation(Map<String, dynamic> profile) {
  if (profile['localModelId'] != null ||
      profile['inferenceMode'] == 'local' ||
      profile['managedGufo'] == true)
    return 'edge';
  if (profile['executionLocation'] == 'cloud') return 'cloud';
  final host =
      Uri.tryParse(profile['baseUrl'] as String? ?? '')?.host.toLowerCase() ??
      '';
  final address = InternetAddress.tryParse(
    host.replaceAll(RegExp(r'[\[\]]'), ''),
  );
  final bytes = address?.rawAddress;
  final privateV4 =
      address?.type == InternetAddressType.IPv4 &&
      bytes != null &&
      (bytes[0] == 127 ||
          bytes[0] == 10 ||
          bytes[0] == 192 && bytes[1] == 168 ||
          bytes[0] == 169 && bytes[1] == 254 ||
          bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31 ||
          bytes[0] == 100 && bytes[1] >= 64 && bytes[1] <= 127);
  if (host.isEmpty ||
      host == 'localhost' ||
      host == '::1' ||
      host == '[::1]' ||
      privateV4 ||
      address?.type == InternetAddressType.IPv6 &&
          RegExp(r'^\[?(f[cd]|fe80:)').hasMatch(host) ||
      !host.contains('.') && !host.contains(':') ||
      host.endsWith('.local') ||
      host.endsWith('.localhost') ||
      host.endsWith('.ts.net') ||
      host.endsWith('.lan'))
    return 'edge';
  return 'cloud';
}

String inferenceRouteLabel(String mode) => switch (mode) {
  'cloud' => '全云端',
  'hybrid' => '端云混合',
  _ => '全端侧',
};
