import 'dart:io';
import 'package:flutter/material.dart';

class PhotoRegionDialog extends StatefulWidget {
  const PhotoRegionDialog({super.key, required this.path, required this.tr});
  final String path;
  final String Function(String) tr;
  @override
  State<PhotoRegionDialog> createState() => _PhotoRegionDialogState();
}

class _PhotoRegionDialogState extends State<PhotoRegionDialog> {
  Offset? start;
  Rect? rect;
  final photo = GlobalKey();
  Offset relative(Offset pos) {
    final size = photo.currentContext!.size!;
    return Offset(
      (pos.dx / size.width).clamp(0, 1).toDouble(),
      (pos.dy / size.height).clamp(0, 1).toDouble(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = widget.tr;
    final box = rect;
    return AlertDialog(
      title: Text(t('框选修改范围')),
      content: SizedBox(
        width: 800,
        height: 540,
        child: Column(
          children: [
            Text(t('拖动鼠标框选要修改的部分，框外保留原图。重新拖动可重选。')),
            const SizedBox(height: 12),
            Expanded(
              child: Center(
                child: MouseRegion(
                  cursor: SystemMouseCursors.precise,
                  child: GestureDetector(
                    key: photo,
                    behavior: HitTestBehavior.opaque,
                    onPanDown: (d) {
                      start = relative(d.localPosition);
                    },
                    onPanUpdate: (d) {
                      if (start != null) {
                        setState(
                          () => rect = Rect.fromPoints(
                            start!,
                            relative(d.localPosition),
                          ),
                        );
                      }
                    },
                    child: Stack(
                      children: [
                        Image.file(
                          File(widget.path),
                          fit: BoxFit.contain,
                          errorBuilder: (_, _, _) => Text(t('图片预览失败，请重新选择素材')),
                        ),
                        if (box != null)
                          Positioned.fill(
                            child: IgnorePointer(
                              child: CustomPaint(painter: _Selection(box)),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(t('取消')),
        ),
        FilledButton(
          onPressed: box == null || box.width < .005 || box.height < .005
              ? null
              : () => Navigator.pop(context, [
                  box.left,
                  box.top,
                  box.right,
                  box.bottom,
                ]),
          child: Text(t('使用选区')),
        ),
      ],
    );
  }
}

class _Selection extends CustomPainter {
  const _Selection(this.rect);
  final Rect rect;
  @override
  void paint(Canvas canvas, Size size) {
    final r = Rect.fromLTRB(
      rect.left * size.width,
      rect.top * size.height,
      rect.right * size.width,
      rect.bottom * size.height,
    );
    canvas.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(Offset.zero & size)
        ..addRect(r),
      Paint()..color = const Color(0x77000000),
    );
    canvas.drawRect(
      r,
      Paint()
        ..color = const Color(0xff2ce3ba)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
  }

  @override
  bool shouldRepaint(_Selection old) => old.rect != rect;
}
