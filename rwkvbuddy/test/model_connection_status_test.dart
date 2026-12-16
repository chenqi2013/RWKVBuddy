import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});
  test(
    'model readiness distinguishes API reachability, generation and stale probes',
    () async {
      final root = await Directory.systemTemp.createTemp('buddy-model-status-');
      final data = await Directory('${root.path}/runs').create();
      final config = <String, dynamic>{
        'baseUrl': 'http://127.0.0.1/available/v1',
        'model': 'm1',
        'protocol': 'chat',
      };
      await File(
        '${root.path}/settings.json',
      ).writeAsString(jsonEncode({'mode': 'rwkv', 'config': config}));
      final ready = jsonEncode({
        'sampleWorkspace': root.path,
        'dataRoot': data.path,
        'runs': [],
        'baseUrl': '',
        'model': '',
      });
      await File('${root.path}/service.mjs').writeAsString('''
import readline from 'node:readline';
const send = event => process.stdout.write(JSON.stringify(event)+'\\n');
send({type:'service.ready', payload:$ready});
readline.createInterface({input:process.stdin}).on('line', line => {
  const c = JSON.parse(line);
  if(c.type==='shutdown') process.exit(0);
  if(c.type==='connection.test') setTimeout(() => send({type:'connection.result', payload:{
    requestId:c.requestId, ok:!c.config.baseUrl.includes('offline'),
    models:['m1'], generation:c.generate, summary:'模型服务连接失败，请检查服务地址和网络'
  }}), c.config.baseUrl.includes('slow') ? 250 : 0);
  if(c.type==='simulate.failure') {
    send({type:'run.started', runId:'run',payload:{run:{id:'run',status:'running'}}});
    send({type:'trace.finished',runId:'run',payload:{trace:{id:'trace',kind:'model',status:'failed',error:'模型服务连接失败，请检查服务地址和网络'}}});
  }
});
''');
      final agent = AgentController(
        autoConnect: false,
        serviceEnvironment: {
          'RWKVBUDDY_SERVICE_DIR': root.path,
          'RWKVBUDDY_DATA_DIR': data.path,
        },
      );
      addTearDown(() async {
        await agent.shutdown();
        agent.dispose();
        expect(root.parent.absolute.path, Directory.systemTemp.absolute.path);
        expect(
          root.path.split(Platform.pathSeparator).last,
          startsWith('buddy-model-status-'),
        );
        await root.delete(recursive: true);
      });
      Future<void> until(bool Function() condition) async {
        for (var i = 0; i < 160 && !condition(); i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
        expect(condition(), isTrue, reason: agent.modelConnectionDetail);
      }

      await agent.connect();
      await until(() => agent.modelApiState == 'reachable');
      expect(agent.modelConnectionLabel, 'API 可达，推理待验证');
      expect(agent.modelConnectionVerified, isFalse);
      await agent.testConnection({...agent.config}, generate: true);
      expect(agent.modelConnectionLabel, '最近推理成功');
      expect(agent.modelConnectionVerified, isTrue);
      agent.config = {...config, 'model': 'missing'};
      agent.update();
      await until(() => agent.modelApiState == 'failed');
      expect(agent.modelApiDetail, contains('模型列表未包含所选模型'));
      agent.config = {...config, 'baseUrl': 'http://127.0.0.1/slow/v1'};
      agent.update();
      await Future<void>.delayed(const Duration(milliseconds: 50));
      agent.config = {...config, 'baseUrl': 'http://127.0.0.1/offline/v1'};
      agent.update();
      await until(() => agent.modelApiState == 'failed');
      await Future<void>.delayed(const Duration(milliseconds: 350));
      expect(agent.modelConnectionLabel, '模型 API 不可用');
      expect(agent.lastModelSuccess, isNull);
      agent.config = {...config};
      agent.update();
      await until(() => agent.modelApiState == 'reachable');
      await agent.testConnection({...agent.config}, generate: true);
      agent.send({'type': 'simulate.failure'});
      await until(() => agent.modelApiState == 'failed');
      expect(agent.modelConnectionVerified, isFalse);
      agent.config = {'inferenceMode': 'local', 'localModelId': 'native'};
      agent.localModelState = {'status': 'idle'};
      agent.update();
      expect(agent.modelConnectionLabel, '本地模型未就绪');
      agent.localModelState = {'status': 'ready', 'modelId': 'other'};
      expect(agent.modelConnectionVerified, isFalse);
      agent.localModelState = {'status': 'ready', 'modelId': 'native'};
      expect(agent.modelConnectionLabel, '本地模型已加载');
      expect(agent.modelConnectionVerified, isTrue);
    },
  );
}
