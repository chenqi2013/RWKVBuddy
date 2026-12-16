import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:webview_windows/webview_windows.dart';

// The opaque-origin frame receives inert HTML during streaming. Generated
// scripts only run after a complete page has been accepted for delivery.
const _frameBootstrap = r'''<!doctype html><html><head><meta charset="utf-8">
<style>body{font:15px/1.65 system-ui,sans-serif;margin:0;color:#222;background:white}main,section{max-width:1100px;margin:auto;padding:16px}table{border-collapse:collapse;width:100%}th,td{border:1px solid #ddd;padding:8px;text-align:left}img{max-width:100%}pre{white-space:pre-wrap}</style>
</head><body><script>
addEventListener('message',event=>{
 if(event.source!==parent||event.data?.type!=='preview.update')return;
 const doc=new DOMParser().parseFromString(event.data.html,'text/html');
 const y=scrollY, follow=scrollY>0&&document.documentElement.scrollHeight-scrollY-innerHeight<80;
 let styles=document.getElementById('generated-styles');
 if(!styles){styles=document.createElement('style');styles.id='generated-styles';document.head.append(styles);}
 styles.textContent=Array.from(doc.querySelectorAll('head style')).map(s=>s.textContent).join('\n');
 document.body.className=doc.body.className;document.body.style.cssText=doc.body.style.cssText;
 for(const bad of doc.body.querySelectorAll('script,iframe,object,embed,base,meta,link'))bad.remove();
 for(const element of doc.body.querySelectorAll('*'))for(const attribute of Array.from(element.attributes))
  if(attribute.name.toLowerCase().startsWith('on')||attribute.name==='srcdoc')element.removeAttribute(attribute.name);
 document.body.innerHTML=doc.body.innerHTML;
 scrollTo(0,follow?document.documentElement.scrollHeight:y);
 parent.postMessage({type:'preview.rendered',sequence:event.data.sequence},'*');
});
addEventListener('click',event=>{const a=event.target.closest('a');if(a&&!a.getAttribute('href')?.startsWith('#'))event.preventDefault();});
addEventListener('submit',event=>event.preventDefault());
const css=document.createElement('script');css.src='https://cdn.tailwindcss.com';css.async=true;document.head.append(css);
parent.postMessage({type:'preview.ready'},'*');
</script></body></html>''';

String livePreviewShell({bool isolated = true}) {
  final source = isolated
      ? _frameBootstrap.replaceFirst(RegExp('const css=.*'), '')
      : _frameBootstrap;
  final policies = isolated
      ? "script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data:; font-src data:; connect-src 'none'"
      : "script-src 'unsafe-inline' https:; style-src 'unsafe-inline' https:; img-src https: data:; font-src https: data:; connect-src https:";
  final bootstrap = jsonEncode(source).replaceAll('<', r'\u003c');
  return '''<!doctype html><html><head><meta charset="utf-8">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; $policies; frame-src about: 'self'; base-uri 'none'; form-action 'none'">
<style>html,body,iframe{width:100%;height:100%;margin:0;border:0;background:white;overflow:hidden}</style></head><body>
<iframe id="preview" sandbox="allow-scripts" title="网页实时预览"></iframe><script>
const frame=document.getElementById('preview'),bootstrap=$bootstrap;
let ready=false,pending=null,finalMode=false,sequence=0;
function notify(message){window.chrome?.webview?.postMessage(message);}
addEventListener('message',event=>{
 if(event.source!==frame.contentWindow)return;
 if(event.data?.type==='preview.ready'){ready=true;notify({type:'preview.ready'});if(pending)send();}
 if(event.data?.type==='preview.rendered')notify({type:'preview.rendered',sequence:event.data.sequence});
});
function send(){if(!ready||!pending)return;frame.contentWindow.postMessage({type:'preview.update',html:pending.html,sequence:++sequence},'*');}
window.renderPreview=(html,verified)=>{
 pending={html,verified};
 if(verified){finalMode=true;ready=false;frame.onload=()=>notify({type:'preview.rendered',verified:true});frame.srcdoc=html;return;}
 if(finalMode){finalMode=false;ready=false;frame.onload=null;frame.srcdoc=bootstrap;return;}
 send();
};
frame.srcdoc=bootstrap;
</script></body></html>''';
}

Future<void>? _environment;
Future<void> ensurePreviewEnvironment() async {
  _environment ??= WebviewController.initializeEnvironment(
    userDataPath:
        '${Platform.environment['LOCALAPPDATA'] ?? Directory.systemTemp.path}${Platform.pathSeparator}RWKVBuddy${Platform.pathSeparator}WebView2',
  );
  await _environment;
}

class LiveHtmlPreview extends StatefulWidget {
  const LiveHtmlPreview({
    super.key,
    required this.html,
    required this.verified,
    required this.status,
    this.isolated = true,
    this.sourceBound = false,
    this.freeGeneration = false,
    this.onRendered,
    this.fillAvailableSpace = false,
  });
  final String html;
  final bool verified;
  final String status;
  final bool isolated;
  final bool sourceBound;
  final bool freeGeneration;
  final VoidCallback? onRendered;
  final bool fillAvailableSpace;
  @override
  State<LiveHtmlPreview> createState() => _LiveHtmlPreviewState();
}

class _LiveHtmlPreviewState extends State<LiveHtmlPreview> {
  WebviewController? _controller;
  StreamSubscription<dynamic>? _messages;
  Timer? _timer;
  bool _ready = false, _rendered = false, _paused = false, _sending = false;
  String _error = '', _sent = '';

  @override
  void initState() {
    super.initState();
    unawaited(_initialize());
  }

  Future<void> _initialize() async {
    try {
      if (!Platform.isWindows) throw UnsupportedError('内置实时预览当前支持 Windows');
      if (await WebviewController.getWebViewVersion() == null)
        throw StateError('未安装 Microsoft Edge WebView2 Runtime');
      await ensurePreviewEnvironment();
      if (!mounted) return;
      final controller = WebviewController();
      _controller = controller;
      await controller.initialize();
      if (!mounted) return;
      await controller.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      await controller.setBackgroundColor(Colors.white);
      _messages = controller.webMessage.listen((message) {
        if (!mounted || message is! Map) return;
        if (message['type'] == 'preview.ready') {
          _ready = true;
          _schedule();
        }
        if (message['type'] == 'preview.rendered') {
          if (!_rendered) setState(() => _rendered = true);
          widget.onRendered?.call();
        }
      });
      await controller.loadStringContent(
        livePreviewShell(isolated: widget.isolated),
      );
      if (mounted) setState(() {});
    } catch (error) {
      _environment = null;
      if (mounted) setState(() => _error = '无法初始化网页预览：$error');
    }
  }

  @override
  void didUpdateWidget(covariant LiveHtmlPreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.verified) _paused = false;
    if (oldWidget.html != widget.html || oldWidget.verified != widget.verified)
      _schedule();
  }

  void _schedule() {
    if (!_ready || _paused || widget.html.isEmpty || _timer?.isActive == true)
      return;
    _timer = Timer(
      widget.verified || _sent.isEmpty
          ? Duration.zero
          : const Duration(milliseconds: 200),
      () => unawaited(_flush()),
    );
  }

  Future<void> _flush() async {
    if (!mounted || !_ready || _paused || _sending || _controller == null)
      return;
    final value = '${widget.verified}:${widget.html}';
    if (_sent == value) return;
    _sending = true;
    try {
      await _controller!.executeScript(
        'window.renderPreview(${jsonEncode(widget.html)},${widget.verified});',
      );
      _sent = value;
    } catch (error) {
      if (mounted) setState(() => _error = '网页预览更新失败：$error');
    } finally {
      _sending = false;
      if (mounted && _sent != '${widget.verified}:${widget.html}') _schedule();
    }
  }

  @override
  void dispose() {
    _timer?.cancel();
    unawaited(_messages?.cancel());
    final controller = _controller;
    if (controller != null)
      unawaited(controller.dispose().catchError((Object _) {}));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          const Icon(Icons.web_outlined, size: 16),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              widget.freeGeneration
                  ? widget.html.isEmpty
                        ? '网页预览准备中'
                        : widget.verified
                        ? '网页预览 · 已生成'
                        : widget.status == 'failed' ||
                              widget.status == 'cancelled'
                        ? '网页草稿 · 未作为正式成果'
                        : '实时预览 · 正在生成网页'
                  : widget.sourceBound
                  ? widget.verified
                        ? '网页预览 · 原文内容已保留'
                        : '实时预览 · 原文已保留，正在处理样式'
                  : widget.verified
                  ? '网页预览 · 内容核对已通过'
                  : widget.status == 'failed' || widget.status == 'cancelled'
                  ? '网页草稿 · 未作为正式成果'
                  : widget.status == 'verifying'
                  ? '实时预览 · 网页已生成，正在核对'
                  : '实时预览 · 生成中，内容尚未核对',
              style: const TextStyle(fontSize: 12),
            ),
          ),
          if (!widget.verified)
            TextButton.icon(
              onPressed: () {
                setState(() => _paused = !_paused);
                if (!_paused) _schedule();
              },
              icon: Icon(_paused ? Icons.play_arrow : Icons.pause, size: 16),
              label: Text(_paused ? '继续预览' : '暂停预览'),
            ),
        ],
      ),
      if (_error.isNotEmpty)
        Padding(
          padding: const EdgeInsets.all(12),
          child: SelectableText(_error, style: const TextStyle(fontSize: 12)),
        )
      else if (widget.fillAvailableSpace)
        Expanded(child: _viewport())
      else
        SizedBox(height: widget.html.isEmpty ? 120 : 500, child: _viewport()),
    ],
  );

  Widget _viewport() => ClipRRect(
    borderRadius: BorderRadius.circular(8),
    child: Stack(
      children: [
        if (_controller?.value.isInitialized == true && widget.html.isNotEmpty)
          Webview(
            _controller!,
            permissionRequested: (_, _, _) => WebviewPermissionDecision.deny,
          ),
        if (widget.html.isEmpty)
          const Positioned.fill(
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(12),
                child: Text(
                  '正在生成网页样式与结构，正文就绪后自动预览',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 12, color: Color(0xFF8A8A8A)),
                ),
              ),
            ),
          )
        else if (!_rendered)
          const Positioned(
            top: 12,
            left: 12,
            child: Text('正在渲染网页…', style: TextStyle(fontSize: 12)),
          ),
      ],
    ),
  );
}
