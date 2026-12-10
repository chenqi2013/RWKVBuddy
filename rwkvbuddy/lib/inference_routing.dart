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
