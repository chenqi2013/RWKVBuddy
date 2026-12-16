import 'package:flutter/material.dart';
import 'agent_controller.dart';
import 'live_html_preview.dart';

class HtmlPreviewPane extends StatelessWidget {
  const HtmlPreviewPane({
    super.key,
    required this.document,
    required this.pages,
    required this.onSelect,
    required this.onClose,
    required this.onRetry,
    required this.onExpand,
    required this.expanded,
    this.onDownload,
  });

  final Json document;
  final List<Json> pages;
  final ValueChanged<Json> onSelect;
  final VoidCallback onClose, onRetry, onExpand;
  final VoidCallback? onDownload;
  final bool expanded;

  @override
  Widget build(BuildContext context) => Material(
    key: const ValueKey('html-preview-pane'),
    color: Colors.white,
    child: Column(
      children: [
        SizedBox(
          height: 52,
          child: Row(
            children: [
              const SizedBox(width: 12),
              const Icon(Icons.web_outlined, size: 19),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  document['name'] as String? ?? '网页预览',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                  ),
                ),
              ),
              IconButton(
                tooltip: '下载网页',
                onPressed: onDownload,
                icon: const Icon(Icons.download_outlined, size: 19),
              ),
              IconButton(
                tooltip: expanded ? '恢复分栏' : '展开预览',
                onPressed: onExpand,
                icon: Icon(
                  expanded ? Icons.close_fullscreen : Icons.open_in_full,
                  size: 18,
                ),
              ),
              IconButton(
                tooltip: '关闭网页预览',
                onPressed: onClose,
                icon: const Icon(Icons.close, size: 19),
              ),
            ],
          ),
        ),
        const Divider(height: 1),
        if (pages.length > 1)
          SizedBox(
            height: 48,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              itemCount: pages.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final page = pages[index];
                final selected = document['fileId'] != null
                    ? page['fileId'] == document['fileId']
                    : page['pageIndex'] == document['pageIndex'];
                return ChoiceChip(
                  label: Text(page['name'] as String),
                  selected: selected,
                  onSelected: page['canOpen'] == false
                      ? null
                      : (_) => onSelect(page),
                );
              },
            ),
          ),
        Expanded(
          child: document['loading'] == true
              ? const Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      CircularProgressIndicator(),
                      SizedBox(height: 16),
                      Text('正在读取网页…'),
                    ],
                  ),
                )
              : document['error'] != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(24),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.error_outline,
                          color: Colors.deepOrange,
                        ),
                        const SizedBox(height: 12),
                        Text(
                          document['error'] as String,
                          textAlign: TextAlign.center,
                        ),
                        const SizedBox(height: 12),
                        TextButton.icon(
                          onPressed: onRetry,
                          icon: const Icon(Icons.refresh),
                          label: const Text('重试读取网页'),
                        ),
                      ],
                    ),
                  ),
                )
              : Padding(
                  padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
                  child: LiveHtmlPreview(
                    key: ValueKey(
                      '${document['runId']}-${document['fileId'] ?? document['pageIndex']}-${document['isolated']}',
                    ),
                    isolated: document['isolated'] != false,
                    html: document['html'] as String? ?? '',
                    verified: document['verified'] == true,
                    status: document['status'] as String? ?? 'running',
                    sourceBound: document['contentMode'] == 'source-bound',
                    freeGeneration: document['contentMode'] != 'source-bound',
                    fillAvailableSpace: true,
                  ),
                ),
        ),
      ],
    ),
  );
}
