import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/window_view.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/mobile/pages/remote_page.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_hbb/utils/image.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:uuid/uuid.dart';

/// The canvas of a phone whose view has the size [view], all but the part that
/// the soft keyboard covers.
class _Canvas extends CanvasModel {
  _Canvas(FFI ffi) : super(WeakReference(ffi));
  Size view = const Size(400, 800);
  double keyboard = 0;
  int styled = 0;

  @override
  Size getSize({bool withKeyboard = true}) =>
      Size(view.width, view.height - (withKeyboard ? keyboard : 0));

  // Stands in for the view style of the core: the whole screen fills the width.
  @override
  updateViewStyle({refreshMousePos = true, notify = true}) async {
    styled++;
    updateSize();
    update(0, 0, size.width / getDisplayWidth());
  }

  (double, double, double) get place => (x, y, scale);
}

class _Session extends FfiModel {
  _Session(FFI ffi) : super(WeakReference(ffi));
  @override
  Rect? get rect => displaysRect();
  @override
  bool touchMode = true;
  @override
  bool viewOnly = false;
}

class _Input extends Fake implements InputModel {
  final moves = <Offset>[];
  @override
  Future<void> moveMouse(double x, double y) async => moves.add(Offset(x, y));
}

class _Image extends ChangeNotifier implements ImageModel {
  @override
  ui.Image? image;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const PeerWindow _holiday =
    (id: '7', title: 'Holiday', app: 'mspaint', minimized: false);

/// A session of a phone without its core, the models wired as in [FFI].
class _FFI extends Fake implements FFI {
  final sent = <(String, String)>[];

  /// The options of the phone. The title bar of a window is in view.
  final options = {kOptionWindowHideTitleBar: 'N'};
  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  final _Image imageModel = _Image();
  @override
  final _Input inputModel = _Input();
  @override
  late final _Session ffiModel = _Session(this);
  @override
  late final CursorModel cursorModel = CursorModel(WeakReference(this));
  @override
  late final _Canvas canvasModel = _Canvas(this);
  @override
  late final WindowView windowView = WindowView(
      send: (key, value) => sent.add((key, value)),
      getOption: (key) => options[key] ?? '',
      setOption: (key, value) {},
      getPeerOption: (key) async => '',
      setPeerOption: (key, value) {},
      viewSize: () => canvasModel.getSize(withKeyboard: false),
      onEnded: canvasModel.showWholeScreen);

  /// Shows the display [current] of a PC with two displays side by side.
  void displays(int current) {
    ffiModel.pi.displays.value = [
      Display()
        ..x = 0
        ..y = 0
        ..width = 1920
        ..height = 1080,
      Display()
        ..x = -1280
        ..y = 100
        ..width = 1280
        ..height = 720,
    ];
    ffiModel.pi.platform = kPeerPlatformWindows;
    ffiModel.pi.currentDisplay = current;
    final shown = ffiModel.rect!;
    cursorModel.updateDisplayOrigin(shown.left, shown.top,
        updateCursorPos: false);
  }

  /// The PC tells where the window [id] is. Its program draws its own title bar
  /// unless there is a [titleBar].
  Future<void> rect(Rect rect,
          {String id = '7', int display = 0, int titleBar = 0, int dpi = 96}) =>
      ffiModel.startEventListener(sessionId, 'peer')({
        'name': 'window_rect',
        'id': id,
        'display': display,
        'x': rect.left.toInt(),
        'y': rect.top.toInt(),
        'width': rect.width.toInt(),
        'height': rect.height.toInt(),
        'closed': false,
        'title_bar': titleBar,
        'dpi': dpi,
      });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _FFI ffi;
  late bool wasMobile;
  setUp(() {
    wasMobile = isMobile;
    isMobile = true;
    ffi = _FFI()..displays(0);
  });
  tearDown(() => isMobile = wasMobile);

  // 500 x 1000 pixels of the PC in a view of 400 x 800: a scale of 0.8.
  const window = Rect.fromLTWH(100, 50, 500, 1000);
  const onWindow = (-80.0, -40.0, 0.8);

  test('the windows are offered to a session that the PC answers', () async {
    final session = ffi.ffiModel;
    expect(session.offersWindows, isFalse);
    session.pi.platformAdditions['supports_window_view'] = true;
    expect(session.offersWindows, isTrue);

    session.permissions['keyboard'] = false;
    expect(session.offersWindows, isFalse);
    session.permissions['keyboard'] = true;
    session.viewOnly = true;
    expect(session.offersWindows, isFalse);

    // The way back to the whole screen stays.
    ffi.windowView.focus(_holiday);
    await ffi.rect(window);
    expect(session.offersWindows, isTrue);
  });

  test('the list of the PC reaches the sheet', () async {
    await ffi.ffiModel.startEventListener(ffi.sessionId, 'peer')({
      'name': 'window_list',
      'windows': [
        {'id': '7', 'title': 'Holiday', 'app': 'mspaint', 'minimized': false}
      ],
    });
    expect(ffi.windowView.windows!.single.title, 'Holiday');
  });

  group('the canvas', () {
    test('zooms onto the window that was asked for, wherever it goes',
        () async {
      final before = ffi.canvasModel.place;
      await ffi.rect(window);
      expect(ffi.canvasModel.place, before);

      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      expect(ffi.canvasModel.place, onWindow);
      expect(ffi.ffiModel.windowRect, window);

      // It has moved and got another shape.
      await ffi.rect(const Rect.fromLTWH(0, 0, 1000, 500));
      expect(ffi.canvasModel.place, (0.0, 300.0, 0.4));
    });

    test('counts from the corner of the display and ends at its edges',
        () async {
      ffi.displays(1);
      ffi.windowView.focus(_holiday);
      await ffi.rect(const Rect.fromLTWH(-1288, 92, 1296, 736), display: 1);
      expect(ffi.ffiModel.windowRect, const Rect.fromLTWH(0, 0, 1280, 720));
      expect(ffi.canvasModel.place, (0.0, 287.5, 0.3125));
    });

    test('shows a display as usual while the window is on another one', () {
      ffi.windowView.focus(_holiday);
      ffi.windowView.onRect({
        'id': '7',
        'display': 1,
        'x': -1000,
        'y': 200,
        'width': 500,
        'height': 400,
        'closed': false,
        'title_bar': 0,
        'dpi': 96,
      });
      final before = ffi.canvasModel.place;
      ffi.canvasModel.resetOffset();
      expect(ffi.canvasModel.place, before);
      expect(ffi.ffiModel.windowRect, isNull);
    });

    test('comes back to the window after a reset, and not before', () async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      ffi.canvasModel.panX(30);
      expect(ffi.canvasModel.x, -50);
      ffi.canvasModel.update(0, 0, 2);
      expect(ffi.canvasModel.place, (0.0, 0.0, 2.0));
      ffi.canvasModel.resetOffset();
      expect(ffi.canvasModel.place, onWindow);
    });

    testWidgets('zooms into what the soft keyboard leaves free',
        (tester) async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      ffi.sent.clear();

      ffi.canvasModel.keyboard = 400;
      ffi.cursorModel.keyHelpToolsVisibilityChanged(null, true);
      await tester.pump(const Duration(milliseconds: 100));
      expect(ffi.canvasModel.place, (60.0, -20.0, 0.4));

      // The window gets wider while the keyboard is shown.
      await ffi.rect(const Rect.fromLTWH(100, 50, 1000, 1000));
      expect(ffi.canvasModel.place, (-40.0, -20.0, 0.4));

      ffi.canvasModel.keyboard = 0;
      ffi.cursorModel.keyHelpToolsVisibilityChanged(null, false);
      await tester.pump(const Duration(milliseconds: 100));
      expect(ffi.canvasModel.place, (-40.0, 180.0, 0.4));
      expect(ffi.sent, isEmpty);
    });

    testWidgets('knows its size without the keyboard and its key tools',
        (tester) async {
      final canvas = CanvasModel(WeakReference(ffi));
      final whole = canvas.getSize();
      ffi.cursorModel.keyHelpToolsVisibilityChanged(
          const Rect.fromLTWH(0, 0, 400, 50), true);
      expect(canvas.getSize(), Size(whole.width, whole.height - 50));
      expect(canvas.getSize(withKeyboard: false), whole);
      await tester.pump(const Duration(milliseconds: 100));
    });

    testWidgets('keeps its zoom while the keyboard leaves nothing free',
        (tester) async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      ffi.canvasModel.keyboard = 800;
      ffi.cursorModel.keyHelpToolsVisibilityChanged(null, true);
      await tester.pump(const Duration(milliseconds: 100));
      expect(ffi.canvasModel.scale, 0.8);
    });

    testWidgets('asks for the window again when the phone is turned',
        (tester) async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      expect(ffi.sent, [('window-focus', '7,500,1000')]);
      ffi.sent.clear();

      ffi.canvasModel.view = const Size(800, 400);
      ffi.canvasModel.mobileFocusCanvasCursor();
      await tester.pump(const Duration(milliseconds: 100));
      expect(ffi.canvasModel.place, (260.0, -20.0, 0.4));
      expect(ffi.sent, [('window-focus', '7,1000,500')]);
    });

    test('shows the whole screen again at the end of the view', () async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      ffi.windowView.release();
      expect(ffi.canvasModel.styled, 1);
      expect(ffi.ffiModel.windowRect, isNull);
      expect(ffi.canvasModel.place, (0.0, 0.0, 400 / 1920));
    });

    testWidgets('forgets the zoom of a window that ended under the keyboard',
        (tester) async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      ffi.canvasModel.keyboard = 400;
      ffi.cursorModel.keyHelpToolsVisibilityChanged(null, true);
      await tester.pump(const Duration(milliseconds: 100));

      ffi.windowView.end();
      ffi.canvasModel.keyboard = 0;
      ffi.cursorModel.keyHelpToolsVisibilityChanged(null, false);
      await tester.pump(const Duration(milliseconds: 100));
      expect(ffi.canvasModel.place, (0.0, 0.0, 400 / 1920));
      expect(ffi.canvasModel.size, const Size(400, 800));
    });

    test('gives up the monitor that was to come back for the window', () async {
      // As after a reconnect, until the first image is there.
      ffi.ffiModel.pendingMonitorRestore = 1;
      ffi.windowView.focus(_holiday);
      await ffi.rect(window, id: '8');
      expect(ffi.ffiModel.pendingMonitorRestore, 1);
      await ffi.rect(window);
      expect(ffi.ffiModel.pendingMonitorRestore, isNull);
    });
  });

  group('the canvas with the title bar hidden', () {
    setUp(() => ffi.options.clear());

    // The title bar has 60 of the 1060 pixels, which are 40 at 96 DPI.
    const taller = Rect.fromLTWH(100, 0, 500, 1060);
    const belowTitleBar = (-80.0, -48.0, 0.8);

    test('zooms onto the window below it', () async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(taller, titleBar: 60, dpi: 144);
      expect(ffi.canvasModel.place, belowTitleBar);
      expect(ffi.sent, [('window-focus', '7,500,1040')]);
    });

    test('has it above the view of a window that is too low for it', () async {
      // The display of the PC may not be as high as the phone asks for.
      ffi.windowView.focus(_holiday);
      await ffi.rect(const Rect.fromLTWH(100, 0, 500, 860),
          titleBar: 60, dpi: 144);
      expect(ffi.canvasModel.place, belowTitleBar);
    });

    test('has it just above the view, where a touch reaches it', () async {
      ffi.imageModel.image = await createTestImage(width: 4, height: 4);
      ffi.windowView.focus(_holiday);
      await ffi.rect(taller, titleBar: 60, dpi: 144);
      expect(ffi.ffiModel.windowRect, taller);

      // Three fingers move the picture down by the 48 pixels that the bar takes.
      ffi.canvasModel.panY(48);
      ffi.inputModel.moves.clear();
      expect(await ffi.cursorModel.move(200, 24), isTrue);
      expect(ffi.inputModel.moves, [const Offset(350, 30)]);
      ffi.canvasModel.panY(1);
      expect(await ffi.cursorModel.move(200, 0), isFalse);
    });

    test('shows a desktop that is covered as it is', () async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(const Rect.fromLTWH(0, 0, 1920, 1080), dpi: 144);
      expect(ffi.canvasModel.place, (0.0, 287.5, 400 / 1920));
    });

    testWidgets('zooms below it into what the soft keyboard leaves free',
        (tester) async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(taller, titleBar: 60, dpi: 144);
      ffi.canvasModel.keyboard = 400;
      ffi.cursorModel.keyHelpToolsVisibilityChanged(null, true);
      await tester.pump(const Duration(milliseconds: 100));
      expect(ffi.canvasModel.place, (60.0, -24.0, 0.4));

      ffi.canvasModel.keyboard = 0;
      ffi.cursorModel.keyHelpToolsVisibilityChanged(null, false);
      await tester.pump(const Duration(milliseconds: 100));
      expect(ffi.canvasModel.place, belowTitleBar);
    });
  });

  group('a touch', () {
    // The window is 400 of the 800 pixels wide that the view has.
    setUp(() async {
      ffi.canvasModel.view = const Size(800, 800);
      ffi.imageModel.image = await createTestImage(width: 4, height: 4);
    });

    test('outside the window does not reach the PC', () async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      ffi.inputModel.moves.clear();
      for (final x in [100.0, 199.0, 601.0, 700.0]) {
        expect(await ffi.cursorModel.move(x, 400), isFalse, reason: '$x');
        expect(ffi.cursorModel.isInRemoteRect(Offset(x, 400)), isFalse);
      }
      expect(ffi.inputModel.moves, isEmpty);
      expect(await ffi.cursorModel.move(400, 400), isTrue);
      expect(ffi.inputModel.moves, [const Offset(350, 550)]);
    });

    test('is counted from the corner of the display that the window is on',
        () async {
      ffi.displays(1);
      ffi.windowView.focus(_holiday);
      await ffi.rect(const Rect.fromLTWH(-1000, 200, 200, 400), display: 1);
      ffi.inputModel.moves.clear();
      expect(await ffi.cursorModel.move(199, 400), isFalse);
      expect(await ffi.cursorModel.move(400, 400), isTrue);
      expect(ffi.inputModel.moves, [const Offset(-900, 400)]);
    });

    test('reaches the PC again after the view', () async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      ffi.windowView.release();
      expect(await ffi.cursorModel.move(100, 100), isTrue);
    });

    test('that drags something stops at the edge of the window', () async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      await ffi.cursorModel.move(560, 400);
      ffi.inputModel.moves.clear();
      await ffi.cursorModel
          .updatePan(const Offset(120, 0), const Offset(680, 400), true);
      expect(ffi.inputModel.moves, [const Offset(600, 550)]);
    });
  });

  group('the pointer of the mouse mode', () {
    setUp(() async {
      ffi.ffiModel.touchMode = false;
      ffi.imageModel.image = await createTestImage(width: 4, height: 4);
    });

    Future<void> drag(double dx, double dy, {int times = 1}) async {
      for (var i = 0; i < times; i++) {
        await ffi.cursorModel
            .updatePan(Offset(dx, dy), const Offset(200, 400), false);
      }
    }

    /// The PC tells where its pointer is.
    Future<void> pointer(double x, double y) async => await ffi.cursorModel
        .updateCursorPosition({'x': '$x', 'y': '$y'}, 'peer');

    test('comes into a window that is shown beside it', () async {
      ffi.windowView.focus(_holiday);
      for (final (from, to) in const [
        (Offset(20, 10), Offset(100, 50)),
        (Offset(700, 400), Offset(600, 400)),
        (Offset(300, 1070), Offset(300, 1050)),
        (Offset(700, 1070), Offset(600, 1050)),
      ]) {
        await pointer(from.dx, from.dy);
        ffi.inputModel.moves.clear();
        await ffi.rect(window);
        expect(ffi.cursorModel.offset, to);
        expect(ffi.inputModel.moves, [to]);
      }
    });

    test('comes in below a title bar that is hidden', () async {
      ffi.options.clear();
      ffi.windowView.focus(_holiday);
      await pointer(20, 10);
      ffi.inputModel.moves.clear();
      await ffi.rect(const Rect.fromLTWH(100, 0, 500, 1060),
          titleBar: 60, dpi: 144);
      expect(ffi.cursorModel.offset, const Offset(100, 60));
      expect(ffi.inputModel.moves, [const Offset(100, 60)]);

      // One that is on the title bar already stays there.
      await pointer(300, 10);
      await ffi.rect(const Rect.fromLTWH(100, 0, 500, 1050),
          titleBar: 60, dpi: 144);
      expect(ffi.cursorModel.offset, const Offset(300, 10));
    });

    test('comes in below it on a display that does not start at the corner',
        () async {
      ffi.options.clear();
      ffi.displays(1);
      ffi.windowView.focus(_holiday);
      await pointer(-1200, 110);
      await ffi.rect(const Rect.fromLTWH(-1000, 200, 500, 400),
          display: 1, titleBar: 60, dpi: 144);
      expect(ffi.cursorModel.offset, const Offset(-1000, 260));
    });

    test('stays where it is on a window that is shown', () async {
      ffi.windowView.focus(_holiday);
      await pointer(300, 400);
      await ffi.rect(window);
      expect(ffi.cursorModel.offset, const Offset(300, 400));
      expect(ffi.inputModel.moves, isEmpty);
    });

    test('stays on an edge that follows it while the window is sized', () async {
      ffi.windowView.focus(_holiday);
      for (final (at, sized) in const [
        (Offset(640, 400), Rect.fromLTRB(100, 50, 640, 1050)),
        (Offset(300, 900), Rect.fromLTRB(100, 50, 600, 900)),
      ]) {
        await pointer(at.dx, at.dy);
        await ffi.rect(sized);
        expect(ffi.cursorModel.offset, at);
        expect(ffi.inputModel.moves, isEmpty);
      }
    });

    test('comes along to a window on another display', () async {
      ffi.windowView.focus(_holiday);
      await pointer(500, 500);
      // The switch itself needs the core.
      ffi.displays(1);
      await ffi.rect(const Rect.fromLTWH(-1000, 200, 500, 400), display: 1);
      expect(ffi.cursorModel.offset, const Offset(-500, 500));
      expect(ffi.inputModel.moves, [const Offset(-500, 500)]);
    });

    test('comes back from the corner where the first image puts it', () async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      await pointer(300, 400);
      ffi.inputModel.moves.clear();
      ffi.cursorModel.updateDisplayOrigin(0, 0);
      expect(ffi.cursorModel.offset, const Offset(100, 50));
      expect(ffi.inputModel.moves, const [Offset.zero, Offset(100, 50)]);

      // The PC would not move it for a session that may only watch.
      ffi.ffiModel.viewOnly = true;
      ffi.cursorModel.updateDisplayOrigin(0, 0);
      expect(ffi.cursorModel.offset, const Offset(1, 1));
    });

    test('stays while the window is on a display that is not known', () async {
      ffi.windowView.focus(_holiday);
      await pointer(-500, 300);
      await ffi.rect(const Rect.fromLTWH(2000, 100, 500, 400), display: 2);
      expect(ffi.ffiModel.windowRect, isNull);
      expect(ffi.cursorModel.offset, const Offset(-500, 300));
      expect(ffi.inputModel.moves, isEmpty);
    });

    test('stays with the PC in a session that may only watch', () async {
      ffi.windowView.focus(_holiday);
      await pointer(20, 10);
      ffi.ffiModel.viewOnly = true;
      await ffi.rect(window);
      ffi.ffiModel.viewOnly = false;
      ffi.ffiModel.permissions['keyboard'] = false;
      await ffi.rect(const Rect.fromLTWH(100, 50, 400, 300));
      expect(ffi.cursorModel.offset, const Offset(20, 10));
      expect(ffi.inputModel.moves, isEmpty);
    });

    test('stays on the window, and the window stays in the view', () async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      await ffi.cursorModel.move(200, 400);
      await drag(40, 0, times: 10);
      expect(ffi.cursorModel.offset, const Offset(600, 550));
      await drag(0, 40, times: 20);
      expect(ffi.cursorModel.offset, const Offset(600, 1050));
      await drag(-40, 0, times: 20);
      await drag(0, -40, times: 40);
      expect(ffi.cursorModel.offset, const Offset(100, 50));
      expect(ffi.canvasModel.place, onWindow);
    });

    test('comes into the window from wherever it is', () async {
      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      // Zoomed out: the view shows the PC from (-150, -450) to (850, 1550).
      ffi.canvasModel.update(60, 180, 0.4);
      for (final (x, y) in [(380.0, 780.0), (380.0, 400.0), (200.0, 780.0)]) {
        ffi.cursorModel.moveLocal(x, y);
        expect(window.contains(ffi.cursorModel.offset), isFalse);
        ffi.inputModel.moves.clear();
        await drag(-4, -4);
        final pointer = ffi.inputModel.moves.single;
        expect(isPointInRect(pointer, window), isTrue, reason: '$pointer');
      }
    });

    test('moves a picture that is larger than the view, up to its edge',
        () async {
      // The window at twice the zoom that fits it.
      ffi.windowView.focus(_holiday);
      await ffi.rect(window);
      ffi.canvasModel.update(-160, -80, 1.6);
      await ffi.cursorModel.move(200, 400);
      await drag(40, 0, times: 40);
      expect(ffi.cursorModel.offset.dx, 600);
      expect(ffi.canvasModel.x, 400 - 600 * 1.6);
      await drag(0, 40, times: 80);
      expect(ffi.cursorModel.offset.dy, 1050);
      expect(ffi.canvasModel.y, closeTo(800 - 1050 * 1.6, 0.01));

      // The whole display, without a window.
      ffi.windowView.release();
      ffi.canvasModel.update(0, 0, 1);
      await ffi.cursorModel.move(200, 400);
      await drag(40, 0, times: 80);
      expect(ffi.cursorModel.offset.dx, 1920);
      expect(ffi.canvasModel.x, 400 - 1920);
      await drag(-40, 0, times: 80);
      expect(ffi.cursorModel.offset.dx, 0);
      expect(ffi.canvasModel.x, 0);
    });
  });

  testWidgets('the phone paints the window and nothing around it',
      (tester) async {
    ffi.imageModel.image =
        await tester.runAsync(() => createTestImage(width: 4, height: 4));
    Future<ImagePainter> painter() async {
      await tester.pumpWidget(MultiProvider(
        providers: [
          ChangeNotifierProvider<ImageModel>.value(value: ffi.imageModel),
          ChangeNotifierProvider<CanvasModel>.value(value: ffi.canvasModel),
        ],
        child: ImagePaint(ffiModel: ffi.ffiModel),
      ));
      return tester.widget<CustomPaint>(find.byType(CustomPaint)).painter
          as ImagePainter;
    }

    expect((await painter()).clip, isNull);
    expect(find.byType(CustomPaint), isNot(paints..clipRect()));

    ffi.windowView.focus(_holiday);
    await ffi.rect(window);
    expect((await painter()).clip, window);
    // The picture starts at (-100, -50) of the scaled canvas.
    expect(
        find.byType(CustomPaint),
        paints
          ..clipRect(rect: const Rect.fromLTWH(0, 0, 500, 1000))
          ..something((method, arguments) =>
              method == #drawImage && arguments[1] == const Offset(-100, -50)));

    // A hidden title bar is painted too, above the view.
    ffi.windowView.hideTitleBar = true;
    const taller = Rect.fromLTWH(100, 0, 500, 1060);
    await ffi.rect(taller, titleBar: 60, dpi: 144);
    expect((await painter()).clip, taller);
    expect(find.byType(CustomPaint),
        paints..clipRect(rect: const Rect.fromLTWH(0, -60, 500, 1060)));
  });
}
