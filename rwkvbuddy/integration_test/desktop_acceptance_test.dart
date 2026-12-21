import 'dart:io';
import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:rwkvbuddy/main.dart';
import 'package:rwkvbuddy/agent_controller.dart';
import 'package:rwkvbuddy/cost_center.dart';
import 'package:rwkvbuddy/delivery_panel.dart';
import 'package:webview_windows/webview_windows.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('desktop model, real office previews, costs and history restore', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    final temp = await Directory.systemTemp.createTemp('buddy-check-');
    final mock = await File('${temp.path}/fixture.cjs').writeAsString(r'''
const http=require('node:http');
const server=http.createServer(async(req,res)=>{
 const chunks=[];for await(const c of req)chunks.push(c);
 const body=Buffer.concat(chunks).toString();
 const vision=body.includes('data:image/png;base64,');
 if(req.method==='POST' && body.includes('mcp.statistics')){
   const result=body.includes('average')?{answer:'合计 60，平均 20'}:{tool:'mcp.statistics',arguments:{values:[12,18,30]}};
   res.setHeader('content-type','application/json');
   res.end(JSON.stringify({choices:[{message:{content:JSON.stringify(result)}}]}));
   return;
 }
 if(req.method==='POST'&&req.url.startsWith('/cloud/')){req.socket.destroy();return;}
 res.setHeader('content-type','application/json');
 res.end(JSON.stringify(req.method==='GET'?{data:[{id:'check'}]}:{
 choices:[{message:{content:JSON.stringify(vision?{text:'票据 123'}:{answer:'完成办公交付',files:[
 {name:'明细.xlsx',sheets:[{name:'一月',rows:[[123]]},{name:'二月',rows:[[456]]}]},
 {name:'结论.docx',content:'# 报告\n确认销售明细'},
 {name:'报告.pdf',content:'# 报告\n确认数据'}
 ]})}}],usage:{prompt_tokens:120,completion_tokens:60}}));
});
server.listen(0,'127.0.0.1',()=>console.log(server.address().port));
process.stdin.resume();process.stdin.on('end',()=>server.close());
''');
    final root =
        Platform.environment['RWKVBUDDY_SERVICE_DIR'] ??
        '${File(Platform.resolvedExecutable).parent.path}/agent-service';
    final runtime = File('$root/runtime/node.exe');
    final server = await Process.start(
      await runtime.exists() ? runtime.path : 'agent-service/runtime/node.exe',
      [mock.path],
    );
    final port = await server.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .first;
    final a = AgentController(
      serviceEnvironment: {
        'RWKVBUDDY_SERVICE_DIR': root,
        'RWKVBUDDY_DATA_DIR': '${temp.path}/runs',
      },
    );
    addTearDown(() async {
      await a.shutdown();
      a.dispose();
      server.kill();
      await server.exitCode;
      if (temp.parent.absolute.path == Directory.systemTemp.absolute.path &&
          temp.path
              .split(Platform.pathSeparator)
              .last
              .startsWith('buddy-check-'))
        await temp.delete(recursive: true);
    });
    Future<void> until(bool Function() ok) async {
      for (var n = 0; n < 180 && !ok(); n++) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(ok(), true, reason: '${a.error} ${a.notice}');
    }

    await tester.pumpWidget(MyApp(controller: a));
    await until(() => a.connected);
    a.config = {
      'baseUrl': 'http://127.0.0.1:$port/v1',
      'protocol': 'chat',
      'model': 'check',
    };
    a.mode = 'rwkv';
    a.delegateToRwkv = false;
    a.update();
    final source = await File(
      '${temp.path}/sales.csv',
    ).writeAsString('amount\n123');
    a.addFiles([source.path]);
    await until(() => a.inspections[source.path]?['state'] == '已就绪');
    a.start('整理报表');
    await until(() => !a.busy);
    expect(a.run?['status'], 'completed', reason: a.error);
    final ledger = Ledger()..add({...a.run!, 'traces': a.traces});
    expect(ledger.local.total, 180);
    expect(a.pendingFiles, isEmpty);
    final id = a.runId;
    a.newTask();
    a.load(id);
    await until(() => a.runId == id);
    await tester.pump();
    await tester.tap(find.byTooltip('交付物与工作区'));
    await tester.pumpAndSettle();
    final pane = find.byType(DeliveryPanel);
    Finder item(String label) =>
        find.descendant(of: pane, matching: find.text(label));
    await tester.tap(item('明细.xlsx'));
    await until(() => item('二月').evaluate().isNotEmpty);
    await tester.tap(item('二月'));
    await tester.pumpAndSettle();
    expect(item('456'), findsOneWidget);
    for (final filename in ['结论.docx', '报告.pdf']) {
      await tester.tap(
        find.descendant(of: pane, matching: find.byIcon(Icons.arrow_back)),
      );
      await tester.pumpAndSettle();
      await tester.tap(item(filename));
      await until(() => find.byType(Webview).evaluate().isNotEmpty);
      await tester.pump(const Duration(milliseconds: 500));
    }
    a.newTask();
    final picture = await File('${temp.path}/invoice.png').writeAsBytes(
      base64Decode(
        'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=',
      ),
    );
    a.addFiles([picture.path]);
    await until(() => a.inspections[picture.path]?['state'] == '待 OCR');
    a.start('识别图片');
    await until(() => !a.busy);
    expect(a.run?['status'], 'completed', reason: a.error);
    expect(
      a.traces.where((r) => r['kind'] == 'ocr' && r['status'] == 'completed'),
      hasLength(1),
    );
    expect((Ledger()..add({...a.run!, 'traces': a.traces})).local.total, 360);
    a.newTask();
    await tester.pumpAndSettle();
    await tester.tap(find.text('外部工具').first);
    await tester.pumpAndSettle();
    final install = find.byKey(const Key('statistics-install'));
    await tester.ensureVisible(install);
    await tester.tap(install);
    await until(() => a.statisticsInstalled);
    await tester.pumpAndSettle();
    await tester.tap(find.text('应用到当前对话'));
    await until(() => a.useStatistics);
    await tester.pumpAndSettle();
    expect(a.inferenceRoute, 'edge');
    a.start('请调用 mcp.statistics 统计 12、18、30');
    await until(() => a.pendingApproval != null || !a.busy);
    expect(a.pendingApproval?['name'], 'mcp.statistics');
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('仅允许本次'));
    await until(() => !a.busy);
    expect(a.run?['status'], 'completed', reason: a.error);
    final call = a.traces.singleWhere((t) => t['name'] == 'mcp.statistics');
    expect(call['status'], 'completed');
    expect(jsonDecode(jsonDecode(call['output'])['text'])['sum'], 60);
    expect(a.run?['answer'], contains('平均 20'));
    a.newTask();
    expect(a.statisticsInstalled, true);
    expect(a.useStatistics, false);
    await tester.pumpAndSettle();
    await tester.tap(find.text('外部工具').first);
    await tester.pumpAndSettle();
    await tester.ensureVisible(install);
    await tester.tap(install);
    await until(() => !a.statisticsInstalled);
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消').last);
    await tester.pumpAndSettle();
    // A loopback endpoint acts as an interrupted cloud connection. No data
    // or credentials go to a live cloud service during this exercise.
    a.newTask();
    a.connections = [
      ...a.connections,
      {
        ...a.config,
        'id': 'mock-cloud',
        'executionLocation': 'cloud',
        'baseUrl': 'http://127.0.0.1:$port/cloud/v1',
        'apiKey': 'fixture',
      },
    ];
    a.cloudConnectionId = 'mock-cloud';
    a.inferenceRoute = 'cloud';
    a.start('验证网络中断');
    await until(() => !a.busy && a.turns.isNotEmpty);
    expect(a.turns.last['status'], 'pending');
    expect(a.run?['parentRunId'], a.turns.last['id']);
    expect(a.inferenceRoute, 'edge');
    expect(a.run?['status'], 'completed', reason: a.error);
    final resumed = a.runId;
    await until(
      () => a.history.any((h) => h['id'] == resumed && h['turnCount'] == 2),
    );
    expect(a.history.any((h) => h['id'] == a.turns.last['id']), isFalse);
    a.pinRun(resumed, true);
    a.send({'type': 'run.rename', 'runId': resumed, 'title': '断网接管测试'});
    await until(
      () => a.history.any(
        (h) =>
            h['id'] == resumed && h['pinned'] == true && h['title'] == '断网接管测试',
      ),
    );
    a.networkChange('local');
    await tester.pump(const Duration(milliseconds: 400));
    expect(a.runId, resumed);
    expect(a.inferenceRoute, 'edge');
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
