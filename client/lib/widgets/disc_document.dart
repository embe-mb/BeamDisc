import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

import '../api.dart';
import 'disc_files.dart';

/// Shows a PDF from a disc. On a phone it's scrolled and pinched, and can be
/// saved. On a TV, a remote or a gamepad goes through it a page at a time.
class DiscDocumentPage extends StatefulWidget {
  const DiscDocumentPage({super.key, required this.api, required this.file, required this.tv});
  final BeamDiscApi api;
  final DiscExtra file;
  final bool tv;

  @override
  State<DiscDocumentPage> createState() => _DiscDocumentPageState();
}

class _DiscDocumentPageState extends State<DiscDocumentPage> {
  PdfDocument? _doc;
  bool _failed = false;
  final _page = ValueNotifier<int>(1);

  @override
  void initState() {
    super.initState();
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      await pdfrxFlutterInitialize();
      final doc = await PdfDocument.openData(await widget.api.extra(widget.file), sourceName: widget.file.url);
      if (!mounted) return unawaited(doc.dispose());
      setState(() => doc.pages.isEmpty ? _failed = true : _doc = doc);
    } on Object {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  void dispose() {
    _page.dispose();
    final doc = _doc;
    // (Once what shows it is gone.)
    if (doc != null) scheduleMicrotask(doc.dispose);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final doc = _doc;
    final Widget body = _failed
        ? const Center(child: Text("This document can't be shown"))
        : doc == null
            ? const Center(child: CircularProgressIndicator())
            : widget.tv
                ? PagedDocument(
                    pages: [for (final p in doc.pages) Size(p.width, p.height)],
                    onPage: (n) => _page.value = n,
                    builder: (n) => PdfPageView(document: doc, pageNumber: n, decoration: const BoxDecoration(color: Colors.white)),
                  )
                : PdfViewer(
                    PdfDocumentRefDirect(doc, autoDispose: false),
                    params: PdfViewerParams(
                      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                      onPageChanged: (n) => WidgetsBinding.instance.addPostFrameCallback((_) {
                        if (mounted && n != null) _page.value = n;
                      }),
                    ),
                  );
    return Scaffold(
      appBar: AppBar(
        title: Text(fileLabel(widget.file)),
        actions: [
          if (doc != null && doc.pages.length > 1)
            ValueListenableBuilder(
              valueListenable: _page,
              builder: (_, n, __) =>
                  Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Text('$n / ${doc.pages.length}')),
            ),
          if (!widget.tv)
            IconButton(
              tooltip: 'Save',
              icon: const Icon(Icons.download_outlined),
              onPressed: () => saveDiscFile(context, widget.api, widget.file),
            ),
          const SizedBox(width: 8),
        ],
      ),
      body: SafeArea(top: false, child: body),
    );
  }
}

/// One page at a time, for a remote: the arrows turn pages, or move around a
/// page that's zoomed in, and OK zooms.
class PagedDocument extends StatefulWidget {
  const PagedDocument({super.key, required this.pages, required this.builder, this.onPage});

  /// The shape of each page.
  final List<Size> pages;
  final Widget Function(int number) builder;
  final ValueChanged<int>? onPage;

  @override
  State<PagedDocument> createState() => _PagedDocumentState();
}

class _PagedDocumentState extends State<PagedDocument> {
  static const _zooms = [1.0, 1.75, 2.5];
  int _n = 1, _zoom = 0;

  /// How far the page is moved from its middle.
  Offset _at = Offset.zero;
  Size _view = Size.zero;

  /// Moving is animated; zooming isn't, as each size is drawn anew.
  bool _moving = false;

  Size _sizeAt(double zoom) => applyBoxFit(BoxFit.contain, widget.pages[_n - 1], _view).destination * zoom;

  /// How far it can be moved each way.
  Offset get _room {
    final s = _sizeAt(_zooms[_zoom]);
    return Offset(max(0, (s.width - _view.width) / 2), max(0, (s.height - _view.height) / 2));
  }

  void _turn(int by, {bool repeat = false}) {
    final to = _n + by;
    // Held down, an arrow stops at the edge.
    if (repeat || to < 1 || to > widget.pages.length) return;
    setState(() {
      _n = to;
      _at = Offset(0, by > 0 ? _room.dy : -_room.dy);
    });
    widget.onPage?.call(_n);
  }

  void _move(Offset way, {required bool repeat}) {
    final room = _room;
    final next = _at - Offset(way.dx * _view.width, way.dy * _view.height) * 0.25;
    final to = Offset(next.dx.clamp(-room.dx, room.dx), next.dy.clamp(-room.dy, room.dy));
    if ((to - _at).distance > 0.5) {
      setState(() {
        _at = to;
        _moving = true;
      });
    } else {
      _turn(way.dx + way.dy > 0 ? 1 : -1, repeat: repeat);
    }
  }

  void _nextZoom() => setState(() {
        _moving = false;
        _zoom = (_zoom + 1) % _zooms.length;
        final room = _room;
        // First in, from the top, where reading starts.
        _at = _zoom == 1 ? Offset(0, room.dy) : Offset(_at.dx.clamp(-room.dx, room.dx), _at.dy.clamp(-room.dy, room.dy));
      });

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    final way = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowLeft => const Offset(-1, 0),
      LogicalKeyboardKey.arrowRight => const Offset(1, 0),
      LogicalKeyboardKey.arrowUp => const Offset(0, -1),
      LogicalKeyboardKey.arrowDown => const Offset(0, 1),
      _ => null,
    };
    final turn = switch (e.logicalKey) {
      LogicalKeyboardKey.pageDown || LogicalKeyboardKey.channelDown => 1,
      LogicalKeyboardKey.pageUp || LogicalKeyboardKey.channelUp => -1,
      _ => 0,
    };
    final ok = {
      LogicalKeyboardKey.select,
      LogicalKeyboardKey.enter,
      LogicalKeyboardKey.numpadEnter,
      LogicalKeyboardKey.space,
      LogicalKeyboardKey.gameButtonA,
    }.contains(e.logicalKey);
    if (way == null && turn == 0 && !ok) return KeyEventResult.ignored;
    if (e is KeyUpEvent) return KeyEventResult.handled;
    if (way != null) {
      _move(way, repeat: e is KeyRepeatEvent);
    } else if (turn != 0) {
      _turn(turn);
    } else if (e is KeyDownEvent) {
      _nextZoom();
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) => Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: Column(children: [
          Expanded(
            child: LayoutBuilder(builder: (context, box) {
              _view = box.biggest;
              final size = _sizeAt(_zooms[_zoom]), room = _room;
              final at = Offset(_at.dx.clamp(-room.dx, room.dx), _at.dy.clamp(-room.dy, room.dy));
              return ClipRect(
                child: GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: _nextZoom,
                  onPanUpdate: (d) => setState(() {
                    _moving = false;
                    _at = at + d.delta;
                  }),
                  child: Stack(children: [
                    AnimatedPositioned(
                      // (A new page comes at once.)
                      key: ValueKey(_n),
                      duration: Duration(milliseconds: _moving ? 120 : 0),
                      left: (_view.width - size.width) / 2 + at.dx,
                      top: (_view.height - size.height) / 2 + at.dy,
                      width: size.width,
                      height: size.height,
                      child: widget.builder(_n),
                    ),
                  ]),
                ),
              );
            }),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              [if (widget.pages.length > 1 || _zoom > 0) _zoom == 0 ? 'Arrows: turn the page' : 'Arrows: move around', 'OK: zoom'].join('   ·   '),
              style: const TextStyle(color: Colors.white60),
            ),
          ),
        ]),
      );
}
