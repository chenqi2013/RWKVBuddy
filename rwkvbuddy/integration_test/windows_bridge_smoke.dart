// flutter build windows --profile --no-pub -t integration_test/windows_bridge_smoke.dart
// Run the Profile executable with BUDDY_SMOKE_REPORT set to a new file.
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:rwkvbuddy/workspace_controls.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final destination = Platform.environment['BUDDY_SMOKE_REPORT'];
  if (destination == null || File(destination).existsSync()) exit(2);
  runApp(
    const MaterialApp(
      home: Scaffold(body: Center(child: Text('Desktop bridge test'))),
    ),
  );
  final report = <String, dynamic>{};
  try {
    await WidgetsBinding.instance.endOfFrame;
    await desktopChannel.invokeMethod('load');
    report['enter'] = await desktopChannel.invokeMethod<bool>(
      'fullscreen',
      true,
    );
    await Future<void>.delayed(const Duration(seconds: 2));
    report['stats'] = await desktopChannel.invokeMapMethod<String, int>('load');
    report['exit'] = await desktopChannel.invokeMethod<bool>(
      'fullscreen',
      false,
    );
    if (report['enter'] != true ||
        report['exit'] != false ||
        report['stats']['RAM'] == null ||
        report['stats']['CPU'] == null) {
      throw StateError('Fullscreen or CPU/memory sampling failed');
    }
  } catch (error) {
    report['error'] = error.toString();
  }
  final file = await File(destination).create(exclusive: true);
  await file.writeAsString(jsonEncode(report), flush: true);
  exit(report.containsKey('error') ? 1 : 0);
}
