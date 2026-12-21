import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/external_tools.dart';

void main() {
  test(
    'plugin import only accepts declarative HTTP services without executable code or credentials',
    () {
      expect(
        parseMcpManifest(
          '{"name":"业务查询","url":"https://example.org/mcp"}',
        )['name'],
        '业务查询',
      );
      expect(
        parseMcpManifest(
          '{"name":"local","url":"http://127.0.0.1:8500/mcp"}',
        )['name'],
        'local',
      );
      for (final data in [
        '{"name":"shell","url":"https://example.org/mcp","command":"cmd"}',
        '{"name":"bad","url":"http://example.org/mcp"}',
        '{"name":"bad","url":"https://user:password@example.org/mcp"}',
        '{"name":"bad","url":"https://example.org/mcp?token=secret"}',
        '{"name":"buddy:statistics","url":"https://example.org/mcp"}',
        '{"name":"bad","url":"file:///C:/users"}',
      ]) {
        expect(() => parseMcpManifest(data), throwsFormatException);
      }
    },
  );
  test('cloud status never marks invalid auth or missing models healthy', () {
    String health(Json result) => AgentController.cloudHealth(result, 'model');
    expect(health({'ok': false, 'summary': 'HTTP 401'}), 'unavailable');
    expect(
      health({
        'ok': true,
        'models': ['other'],
      }),
      'missing',
    );
    expect(
      health({
        'ok': true,
        'models': ['model'],
        'latencyMs': 750,
      }),
      'weak',
    );
    expect(
      health({
        'ok': true,
        'models': ['model'],
        'latencyMs': 30,
      }),
      'online',
    );
  });
}
