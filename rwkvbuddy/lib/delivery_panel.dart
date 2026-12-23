import 'dart:async';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:webview_windows/webview_windows.dart';
import 'agent_controller.dart';
import 'live_html_preview.dart';
import 'workspace_language.dart';

Future<void> openMediaVideo(String path) async {
  if (!path.toLowerCase().endsWith('.mp4')) throw StateError('视频格式不正确');
  await Process.start(
    Platform.isWindows
        ? 'explorer.exe'
        : Platform.isMacOS
        ? 'open'
        : 'xdg-open',
    [path],
    mode: ProcessStartMode.detached,
  );
}

Future<Json?> resolveArtifact(
  BuildContext context,
  AgentController a,
  Json options,
) async {
  String t(String s) => ui(a.uiLanguage, s);
  var result = await a.artifact(options);
  if (!context.mounted) return null;
  if (result['exists'] == true) {
    final conflict = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(t('同名文件已存在')),
        content: Text(result['path']),
        actions: [
          for (final e in const {
            'cancel': '取消',
            'both': '保留两份',
            'replace': '确认覆盖',
          }.entries)
            TextButton(
              onPressed: () => Navigator.pop(c, e.key),
              child: Text(t(e.value)),
            ),
        ],
      ),
    );
    if (conflict == null || conflict == 'cancel') return null;
    result = await a.artifact({...options, 'conflict': conflict});
  }
  if (!context.mounted) return null;
  return result;
}

bool isMediaReference(Json turn, Json file) =>
    turn['media'] != null &&
    (file['name'] == '视频原帧.png' || file['name'] == '原图.png') &&
    file['imported'] != true;

Iterable<Json> deliveryFiles(Json turn) {
  final files = (turn['deliverables'] as List? ?? []).cast<Json>();
  if (turn['media'] == null) return files;
  return files
      .where((f) => !isMediaReference(turn, f))
      .followedBy(files.where((f) => isMediaReference(turn, f)));
}

class DeliveryPanel extends StatefulWidget {
  const DeliveryPanel(this.agent, this.onClose, {super.key, this.initialMedia});
  final Json? initialMedia;
  final AgentController agent;
  final VoidCallback onClose;

  @override
  State<DeliveryPanel> createState() => _PanelState();
}

class _PanelState extends State<DeliveryPanel> {
  @override
  void initState() {
    super.initState();
    _turnId = a.runId;
    final media = widget.initialMedia;
    if (media != null) {
      unawaited(command(media['turn'], media['file'], 'preview'));
    }
  }

  late String _turnId;
  String? _followName;
  @override
  void didUpdateWidget(covariant DeliveryPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final turn = a.run;
    if (turn == null) return;
    if (a.runId != _turnId) {
      if (turn['parentRunId'] != _turnId || turn['media'] == null) {
        _followName = null;
      }
      _turnId = a.runId;
      selected = null;
      preview = null;
      info = _followName == null ? '' : t('等待本轮图片');
    }
    if (_followName == null || selected != null) return;
    final file = (turn['deliverables'] as List? ?? [])
        .where((f) => f['name'] == _followName)
        .firstOrNull;
    if (file != null) {
      unawaited(command(turn, Json.from(file), 'preview'));
    } else if (turn['status'] != 'running') {
      _followName = null;
      info = '';
    }
  }

  AgentController get a => widget.agent;
  Json? preview;
  String? selected;
  String info = '';
  int sheet = 0;
  String t(String s) => ui(a.uiLanguage, s);
  Future<void> command(Json turn, Json? f, String action) async {
    final id = turn['id'] as String;
    final options = <String, dynamic>{
      'runId': id,
      'fileId': f?['id'],
      'action': action,
    };
    try {
      if (action == 'attachImage') {
        final image = await openFile(
          acceptedTypeGroups: const [
            XTypeGroup(label: 'PNG / JPEG', extensions: ['png', 'jpg', 'jpeg']),
          ],
          confirmButtonText: t('添加成图'),
        );
        if (image == null || !mounted) return;
        final result = await a.artifact({...options, 'path': image.path});
        if (!mounted) return;
        turn['deliverables'] = [
          ...?turn['deliverables'] as List?,
          result['file'],
        ];
        a.update();
        setState(() => info = '');
        return;
      }
      if (action == 'zip') {
        final save = await getSaveLocation(
          suggestedName: 'Buddy-${id.split('-').first}.zip',
        );
        if (save == null) return;
        options['path'] = save.path;
      }
      if (action == 'download') {
        final save = await getSaveLocation(
          suggestedName: f!['name'],
          acceptedTypeGroups: [
            XTypeGroup(
              label: t('成果文件'),
              extensions: [f['name'].split('.').last],
            ),
          ],
        );
        if (save == null) return;
        options['action'] = 'save';
        options['directory'] = File(save.path).parent.path;
        options['name'] = File(save.path).uri.pathSegments.last;
      }
      if (action == 'save') {
        final directory =
            turn['projectInfo']?['root'] ?? await getDirectoryPath();
        if (directory == null) return;
        options['directory'] = directory;
      }
      if (!mounted) return;
      if (action == 'preview') {
        setState(() {
          selected = f!['id'];
          _followName =
              id == a.runId &&
                  turn['media'] != null &&
                  f['format'] == 'png' &&
                  f['imported'] != true
              ? f['name']
              : null;
          preview = null;
          info = t('载入中');
        });
      }
      final result = await resolveArtifact(context, a, options);
      if (!mounted || result == null) return;
      if (action == 'preview') {
        if (selected != f!['id']) return;
        setState(() {
          preview = {...result, 'name': f['name']};
          sheet = 0;
          info = '';
        });
      } else if (action == 'open' || action == 'folder') {
        final file = File(result['path']);
        final path = action == 'folder' ? file.parent.path : file.path;
        if (Platform.isWindows) {
          final asText =
              action == 'open' &&
              !const {
                'docx',
                'xlsx',
                'pdf',
                'png',
                'jpg',
                'jpeg',
                'bmp',
                'webp',
                'mp4',
              }.contains(f?['format']);
          await Process.start(asText ? 'notepad.exe' : 'explorer.exe', [
            path,
          ], mode: ProcessStartMode.detached);
        } else {
          await Process.start(Platform.isMacOS ? 'open' : 'xdg-open', [path]);
        }
      } else {
        setState(() => info = '${t("已保存")} ${result["path"]}');
      }
    } catch (e) {
      if (mounted && (action != 'preview' || selected == f?['id'])) {
        setState(() => info = e.toString());
      }
    }
  }

  Future<void> compare() async {
    if (preview?['sourceImage'] != null) {
      setState(() {
        if (preview?['original'] == null) {
          preview!['original'] = preview!['sourceImage'];
        } else {
          preview!.remove('original');
        }
      });
      return;
    }
    const types = [
      XTypeGroup(
        label: '图片',
        extensions: ['jpg', 'jpeg', 'png', 'bmp', 'webp'],
      ),
    ];
    final src = await openFile(
      acceptedTypeGroups: types,
      confirmButtonText: t('选择原图'),
    );
    if (src == null || !mounted) return;
    final after =
        preview?['image'] ??
        (await openFile(
          acceptedTypeGroups: types,
          confirmButtonText: t('选择成图'),
        ))?.path;
    if (after == null || !mounted) return;
    setState(
      () => preview = {
        'name': t('原图 / 成图'),
        'image': after,
        'original': src.path,
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final turns = [...a.turns, if (a.run != null) a.run!];
    return Material(
      color: Colors.white,
      child: Column(
        children: [
          Row(
            children: [
              IconButton(
                onPressed: preview != null
                    ? () => setState(() {
                        preview = null;
                        selected = null;
                        _followName = null;
                      })
                    : widget.onClose,
                icon: Icon(preview == null ? Icons.close : Icons.arrow_back),
              ),
              Expanded(
                child: Text(
                  preview?['name'] ?? t('交付物与工作区'),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton.icon(
                onPressed: compare,
                icon: const Icon(Icons.compare),
                label: Text(
                  t(
                    preview?['sourceImage'] != null &&
                            preview?['original'] != null
                        ? '查看成图'
                        : '双图对比',
                  ),
                ),
              ),
            ],
          ),
          if (info.isNotEmpty)
            SelectableText(info, style: const TextStyle(fontSize: 12)),
          const Divider(height: 1),
          Expanded(
            child: preview == null
                ? ListView(
                    padding: const EdgeInsets.all(12),
                    children: [
                      for (final (i, turn)
                          in turns.indexed.toList().reversed) ...[
                        ListTile(
                          contentPadding: EdgeInsets.zero,
                          title: Text(
                            'V${i + 1} · ${turn["question"]}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          subtitle: Text(t(statusLabel(turn['status']))),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                tooltip: t('添加成图'),
                                onPressed: a.busy
                                    ? null
                                    : () => command(turn, null, 'attachImage'),
                                icon: const Icon(
                                  Icons.add_photo_alternate_outlined,
                                ),
                              ),
                              ?ifZip(turn),
                            ],
                          ),
                        ),
                        for (final f in deliveryFiles(turn))
                          Card(
                            child: ListTile(
                              title: Text(
                                f['name'],
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                              subtitle: Text(
                                '${f["format"]} · V${i + 1} · ${t(isMediaReference(turn, f)
                                    ? '仅供对照'
                                    : f['imported'] == true
                                    ? '已导入'
                                    : '已生成')}',
                              ),
                              onTap: () => f['format'] == 'html'
                                  ? a.openHtml(turn['id'], f['id'])
                                  : command(
                                      turn,
                                      f,
                                      f['format'] == 'mp4' ? 'open' : 'preview',
                                    ),
                              trailing: PopupMenuButton<String>(
                                onSelected: (k) => command(turn, f, k),
                                itemBuilder: (_) => [
                                  for (final e in const {
                                    'open': '打开文件',
                                    'folder': '打开目录',
                                    'save': '保存到工作区',
                                    'download': '另存为',
                                  }.entries)
                                    PopupMenuItem(
                                      value: e.key,
                                      child: Text(t(e.value)),
                                    ),
                                ],
                              ),
                            ),
                          ),
                        for (final p in turn['htmlGeneration']?['pages'] ?? [])
                          if (p['status'] != 'completed')
                            ListTile(
                              title: Text(
                                '${t("网页")} ${(p["pageIndex"] ?? 0) + 1} · ${t(statusLabel(p["status"]))}',
                              ),
                              subtitle: Text(p['error'] ?? ''),
                            ),
                        for (final f in turn['failedFiles'] ?? [])
                          ListTile(
                            title: Text('${f["name"]} · ${t("失败")}'),
                            subtitle: Text(f['error']),
                          ),
                        if ((turn['deliverables'] ?? []).isEmpty)
                          Text(turn['error'] ?? t('本轮无文件交付')),
                        const Divider(),
                      ],
                    ],
                  )
                : body(preview!),
          ),
        ],
      ),
    );
  }

  Widget? ifZip(Json turn) => (turn['deliverables'] ?? []).isEmpty
      ? null
      : IconButton(
          tooltip: t('打包下载'),
          onPressed: () => command(turn, null, 'zip'),
          icon: const Icon(Icons.folder_zip_outlined),
        );
  Widget body(Json p) {
    if (p['pdf'] != null) return PdfPane(p['pdf'], key: ValueKey(p['pdf']));
    if (p['image'] != null)
      return p['original'] == null
          ? Image.file(File(p['image']))
          : ImageComparison(p['original'], p['image']);
    if (p['sheets'] != null) {
      final sheets = p['sheets'] as List;
      final rows = sheets[sheet]['rows'] as List;
      return Column(
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (final (i, s) in sheets.indexed)
                  ChoiceChip(
                    label: Text(s['name']),
                    selected: i == sheet,
                    onSelected: (_) => setState(() => sheet = i),
                  ),
              ],
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (_, c) => SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: SizedBox(
                  width: rows.isEmpty
                      ? c.maxWidth
                      : (rows.first.length * 150).toDouble(),
                  child: ListView.builder(
                    key: ValueKey(sheet),
                    itemCount: rows.length,
                    itemBuilder: (_, i) => ColoredBox(
                      color: i == 0
                          ? const Color(0xffdceee6)
                          : i.isOdd
                          ? Colors.white
                          : const Color(0xfff3f5f6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final cell in rows[i])
                            SizedBox(
                              width: 150,
                              child: Padding(
                                padding: const EdgeInsets.all(8),
                                child: SelectableText(
                                  cell,
                                  style: const TextStyle(fontSize: 12),
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }
    return SingleChildScrollView(
      padding: const EdgeInsets.all(16),
      child: SelectableText(p['text'] ?? ''),
    );
  }
}

class PdfPane extends StatefulWidget {
  const PdfPane(this.path, {super.key});
  final String path;
  @override
  State<PdfPane> createState() => _PdfState();
}

class _PdfState extends State<PdfPane> {
  final controller = WebviewController();
  bool ready = false;
  String? error;
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      await ensurePreviewEnvironment();
      if (!mounted) return;
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      await controller.setPopupWindowPolicy(WebviewPopupWindowPolicy.deny);
      await controller.loadUrl(Uri.file(widget.path).toString());
      if (mounted) setState(() => ready = true);
    } catch (e) {
      if (mounted) setState(() => error = '无法预览，请从文件菜单打开原件。 $e');
    }
  }

  @override
  void dispose() {
    if (controller.value.isInitialized) unawaited(controller.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ready
      ? Webview(
          controller,
          permissionRequested: (_, _, _) => WebviewPermissionDecision.deny,
        )
      : Center(
          child: error == null
              ? const CircularProgressIndicator()
              : Text(error!),
        );
}

class ImageComparison extends StatefulWidget {
  const ImageComparison(this.original, this.output, {super.key});
  final String original, output;
  @override
  State<ImageComparison> createState() => _Compare();
}

class _Compare extends State<ImageComparison> {
  double fraction = .5;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, c) {
      void change(Offset p) =>
          setState(() => fraction = (p.dx / c.maxWidth).clamp(0, 1));
      return GestureDetector(
        onHorizontalDragUpdate: (d) => change(d.localPosition),
        onTapDown: (d) => change(d.localPosition),
        child: Stack(
          fit: StackFit.expand,
          children: [
            Image.file(File(widget.output), fit: BoxFit.contain),
            ClipRect(
              child: Align(
                alignment: Alignment.centerLeft,
                child: SizedBox.expand(
                  child: ClipRect(
                    clipper: _Split(fraction),
                    child: ColoredBox(
                      color: Colors.white,
                      child: Image.file(
                        File(widget.original),
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              left: c.maxWidth * fraction - 1,
              top: 0,
              bottom: 0,
              child: Container(width: 2, color: Colors.teal),
            ),
            Align(
              alignment: Alignment(2 * fraction - 1, 0),
              child: const CircleAvatar(
                radius: 16,
                child: Icon(Icons.swap_horiz),
              ),
            ),
          ],
        ),
      );
    },
  );
}

class _Split extends CustomClipper<Rect> {
  _Split(this.fraction);
  final double fraction;
  @override
  Rect getClip(Size size) =>
      Rect.fromLTWH(0, 0, size.width * fraction, size.height);
  @override
  bool shouldReclip(_Split old) => old.fraction != fraction;
}
