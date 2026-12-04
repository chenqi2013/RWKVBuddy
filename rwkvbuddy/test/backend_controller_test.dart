import 'dart:convert';
import 'dart:io';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:rwkvbuddy/agent_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  FlutterSecureStorage.setMockInitialValues({});
  for (final managed in [true, false]) {
    test(
      'auto-start follows the selected connection: managed=$managed',
      () async {
        final root = await Directory.systemTemp.createTemp(
          'buddy-backend-controller-',
        );
        final data = await Directory('${root.path}/runs').create();
        final profile = <String, dynamic>{
          'id': managed ? 'managed-gufo' : 'remote',
          'name': 'test',
          'model': 'm1',
          'baseUrl': 'http://127.0.0.1:18083/v1',
          'protocol': 'chat',
          'inferenceMode': 'online',
          if (managed) 'managedGufo': true,
        };
        await File('${root.path}/settings.json').writeAsString(
          jsonEncode({
            'mode': 'rwkv',
            'config': profile,
            'connections': [profile],
            'activeConnectionId': profile['id'],
          }),
        );
        final ready = jsonEncode({
          'sampleWorkspace': root.path,
          'dataRoot': data.path,
          'runs': [],
          'baseUrl': '',
          'model': '',
          'backend': {
            'status': 'stopped',
            'config': {'autoStart': true},
            'message': '本机推理尚未启动',
          },
        });
        await File('${root.path}/service.mjs').writeAsString('''
import readline from 'node:readline';
import {appendFileSync} from 'node:fs';
const send = (type,payload) => console.log(JSON.stringify({type,payload}));
send('service.ready',$ready);
readline.createInterface({input:process.stdin}).on('line',line=>{
 const c=JSON.parse(line);
 appendFileSync('commands.jsonl',JSON.stringify(c)+'\\n');
 if(c.type==='shutdown')process.exit(0);
 if(c.type==='backend.start'){
   send('backend.state',{status:'loading',busy:true,message:'加载中'});
   setTimeout(()=>{
     const profile={id:'managed-gufo',name:'本机 Gufo',managedGufo:true,inferenceMode:'online',protocol:'chat',model:'m1',baseUrl:'http://127.0.0.1:18084/v1',concurrency:2};
     send('backend.state',{status:'ready',busy:false,message:'模型已加载',profile});
     send('backend.result',{requestId:c.requestId,ok:true,profile});
   },25);
 }
 if(c.type==='backend.stop'){
   send('backend.state',{status:'stopped',message:'推理已停止'});
   send('backend.result',{requestId:c.requestId,ok:true});
 }
 if(c.type==='simulate.backend.log')send('backend.state',{status:'ready',message:'模型已加载',logs:'new-log',profile:{id:'managed-gufo',managedGufo:true,model:'m1',baseUrl:'http://127.0.0.1:18084/v1'}});
 if(c.type==='connection.test')send('connection.result',{requestId:c.requestId,ok:true,models:['m1']});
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
            startsWith('buddy-backend-controller-'),
          );
          await root.delete(recursive: true);
        });
        Future<void> until(bool Function() condition) async {
          for (var i = 0; i < 160 && !condition(); i++) {
            await Future<void>.delayed(const Duration(milliseconds: 25));
          }
          expect(condition(), true, reason: agent.error);
        }

        await agent.connect();
        await until(() => agent.connected && !agent.backendOperation);
        if (managed) {
          await until(
            () =>
                agent.backendState['status'] == 'ready' &&
                !agent.backendOperation,
          );
          expect(agent.modelConnectionLabel, '本机模型已加载');
          expect(agent.modelConnectionVerified, true);
          expect(agent.config['baseUrl'], 'http://127.0.0.1:18084/v1');
          final saved = jsonDecode(
            await File('${root.path}/settings.json').readAsString(),
          );
          expect(saved['config']['managedGufo'], true);
          agent.config['maxTokens'] = 1234;
          agent.send({'type': 'simulate.backend.log'});
          await until(() => agent.backendState['logs'] == 'new-log');
          expect(
            agent.config['maxTokens'],
            1234,
            reason: 'Runtime logs must preserve edited generation settings',
          );
          await agent.backendCommand('backend.stop');
          expect(agent.modelConnectionLabel, '本机推理未就绪');
          expect(agent.modelConnectionVerified, false);
        } else {
          await Future<void>.delayed(const Duration(milliseconds: 150));
          final commands = await File(
            '${root.path}/commands.jsonl',
          ).readAsString();
          expect(commands, isNot(contains('backend.start')));
          expect(agent.config['id'], 'remote');
        }
      },
    );
  }
}
