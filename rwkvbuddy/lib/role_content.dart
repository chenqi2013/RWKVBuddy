import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;

/// Each role follows its own output, independently of the conversation scroll.
class LiveRoleScroll extends StatefulWidget {
  const LiveRoleScroll({
    super.key,
    required this.id,
    required this.live,
    required this.maxHeight,
    required this.child,
  });
  final String id;
  final bool live;
  final double maxHeight;
  final Widget child;

  @override
  State<LiveRoleScroll> createState() => _LiveRoleScrollState();
}

class _LiveRoleScrollState extends State<LiveRoleScroll> {
  final _scroll = ScrollController();
  bool _following = true;
  bool _queued = false;
  bool _finalUpdate = false;

  @override
  void initState() {
    super.initState();
    _following = widget.live;
    _follow();
  }

  @override
  void didUpdateWidget(covariant LiveRoleScroll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!oldWidget.live && widget.live) _following = true;
    if (oldWidget.live && !widget.live) _finalUpdate = true;
    _follow();
  }

  void _follow() {
    if (_queued || !_following || !(widget.live || _finalUpdate)) return;
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      if (!mounted ||
          !_scroll.hasClients ||
          !_following ||
          !(widget.live || _finalUpdate)) {
        return;
      }
      _finalUpdate = false;
      if (_scroll.position.extentAfter > .5) {
        unawaited(
          _scroll.animateTo(
            _scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 180),
            curve: Curves.easeOut,
          ),
        );
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _onScroll(ScrollNotification notification) {
    if (notification.depth != 0 || !_scroll.hasClients) return false;
    final direction = notification is UserScrollNotification
        ? notification.direction
        : notification is ScrollUpdateNotification
        ? _scroll.position.userScrollDirection
        : null;
    if (direction == ScrollDirection.forward) {
      _following = false;
    } else if (direction == ScrollDirection.reverse) {
      _following = _scroll.position.extentAfter <= 24;
      if (_following) _follow();
    }
    return false;
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: widget.maxHeight),
    child: NotificationListener<ScrollMetricsNotification>(
      onNotification: (notification) {
        if (notification.depth == 0) _follow();
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: _onScroll,
        child: SingleChildScrollView(
          key: ValueKey(widget.id),
          controller: _scroll,
          primary: false,
          child: widget.child,
        ),
      ),
    ),
  );
}

class RoleProcessPanel extends StatefulWidget {
  const RoleProcessPanel({
    super.key,
    required this.live,
    required this.latestStep,
    required this.steps,
    required this.scrollId,
    required this.child,
  });
  final bool live;
  final String latestStep;
  final int steps;
  final String scrollId;
  final Widget child;

  @override
  State<RoleProcessPanel> createState() => _RoleProcessPanelState();
}

class _RoleProcessPanelState extends State<RoleProcessPanel> {
  final _expansion = ExpansibleController();

  @override
  void didUpdateWidget(covariant RoleProcessPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.live != widget.live) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (widget.live) {
          _expansion.expand();
        } else {
          _expansion.collapse();
        }
      });
    }
  }

  @override
  void dispose() {
    _expansion.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ExpansionTile(
    controller: _expansion,
    tilePadding: EdgeInsets.zero,
    dense: true,
    minTileHeight: 36,
    visualDensity: VisualDensity.compact,
    initiallyExpanded: widget.live,
    title: Text(
      '执行过程 · ${widget.steps} 步',
      style: const TextStyle(fontSize: 12),
    ),
    children: [
      LiveRoleScroll(
        id: widget.scrollId,
        live: widget.live,
        maxHeight: 120,
        child: widget.child,
      ),
    ],
  );
}
