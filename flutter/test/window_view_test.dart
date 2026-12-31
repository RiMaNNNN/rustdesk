import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/window_view.dart';
import 'package:flutter_test/flutter_test.dart';

/// A phone with its options and its view, and what it sends to the PC.
class _Phone {
  _Phone({Map<String, String>? options}) : options = options ?? {};

  final Map<String, String> options;
  final sent = <(String, String)>[];
  Size size = const Size(400, 800);
  int ended = 0;

  late final view = WindowView(
    send: (key, value) => sent.add((key, value)),
    getOption: (key) => options[key] ?? '',
    setOption: (key, value) => options[key] = value,
    viewSize: () => size,
    onEnded: () => ended++,
  );

  /// The PC tells where the window [id] is.
  bool rect(String id,
          {int display = 0,
          int x = 100,
          int y = 50,
          int width = 500,
          int height = 1000}) =>
      view.onRect({
        'name': 'window_rect',
        'id': id,
        'display': display,
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        'closed': false,
      });

  /// The PC ends the view of the window [id].
  bool closed(String id) => view.onRect({
        'name': 'window_rect',
        'id': id,
        'display': 0,
        'x': 0,
        'y': 0,
        'width': 0,
        'height': 0,
        'closed': true,
      });

  /// The PC answers with its open windows.
  void list([List<Map<String, dynamic>> windows = _windows]) =>
      view.onList({'name': 'window_list', 'windows': windows});
}

// The first id is above 2^53, where a number of JSON loses its last digit.
const _windows = [
  {
    'id': '9007199254740993',
    'title': 'Budget 2027',
    'app': 'excel',
    'minimized': false
  },
  {'id': '7', 'title': 'Holiday', 'app': 'mspaint', 'minimized': true},
];

void main() {
  group('the zoom onto a window', () {
    // Where the corners of the window land in the view.
    Rect shown(Rect window, Size view) {
      final canvas = canvasForWindow(window, view);
      return Rect.fromLTWH(
          canvas.x + window.left * canvas.scale,
          canvas.y + window.top * canvas.scale,
          window.width * canvas.scale,
          window.height * canvas.scale);
    }

    test('a window of the shape of the view fills it', () {
      const window = Rect.fromLTWH(100, 50, 500, 1000);
      expect(canvasForWindow(window, const Size(400, 800)),
          (x: -80.0, y: -40.0, scale: 0.8));
      expect(shown(window, const Size(400, 800)),
          const Rect.fromLTWH(0, 0, 400, 800));
    });

    test('a wider window fills the width, in the middle of the height', () {
      expect(
          shown(
              const Rect.fromLTWH(320, 200, 1000, 500), const Size(400, 800)),
          const Rect.fromLTWH(0, 300, 400, 200));
      expect(
          shown(
              const Rect.fromLTWH(320, 200, 1600, 400), const Size(800, 400)),
          const Rect.fromLTWH(0, 100, 800, 200));
    });

    test('a taller window fills the height, in the middle of the width', () {
      expect(
          shown(const Rect.fromLTWH(200, 100, 200, 1600), const Size(400, 800)),
          const Rect.fromLTWH(150, 0, 100, 800));
      expect(
          shown(const Rect.fromLTWH(200, 100, 500, 1000), const Size(800, 400)),
          const Rect.fromLTWH(300, 0, 200, 400));
    });
  });

  group('the part of a window on its display', () {
    const display = Rect.fromLTWH(-1920, 100, 1920, 1080);

    test('is counted from the corner of the display', () {
      expect(
          windowOnDisplay(const Rect.fromLTWH(-1000, 200, 500, 400), display),
          const Rect.fromLTWH(920, 100, 500, 400));
    });

    test('ends at the edges of the display', () {
      // A maximised window reaches some pixels past its display.
      expect(
          windowOnDisplay(const Rect.fromLTWH(-1928, 92, 1936, 1048), display),
          const Rect.fromLTWH(0, 0, 1920, 1040));
    });

    test('is null beside the display and for an empty window', () {
      expect(windowOnDisplay(const Rect.fromLTWH(10, 200, 500, 400), display),
          isNull);
      expect(windowOnDisplay(const Rect.fromLTWH(-1000, 200, 0, 0), display),
          isNull);
    });
  });

  test('the size asked for follows the view and the text size', () {
    const view = Size(411.4, 800.6);
    expect(wantedWindowSize(view, WindowTextSize.small),
        (width: 658, height: 1281));
    expect(wantedWindowSize(view, WindowTextSize.medium),
        (width: 514, height: 1001));
    expect(wantedWindowSize(view, WindowTextSize.large),
        (width: 411, height: 801));
  });

  test('a rotation is another shape, the bars of the phone are not', () {
    const portrait = Size(411, 800);
    expect(isOtherShape(portrait, const Size(800, 411)), isTrue);
    expect(isOtherShape(portrait, const Size(411, 400)), isTrue);
    expect(isOtherShape(portrait, const Size(700, 800)), isTrue);
    expect(isOtherShape(portrait, portrait), isFalse);
    expect(isOtherShape(portrait, const Size(411, 750)), isFalse);
    expect(isOtherShape(const Size(800, 411), const Size(710, 411)), isFalse);
  });

  group('the state', () {
    test('asks for a window in the size of the phone', () {
      final phone = _Phone()..view.focus('9007199254740993');
      expect(phone.sent, [('window-focus', '9007199254740993,500,1000')]);
    });

    test('asks for a window as it is without "Fit to phone"', () {
      final phone = _Phone(options: {'window-fit-to-phone': 'N'})
        ..view.focus('7');
      expect(phone.view.fitToPhone, isFalse);
      expect(phone.sent, [('window-focus', '7,0,0')]);
    });

    test('takes the text size from its option, else the medium one', () {
      for (final (stored, size, asked) in [
        ('', WindowTextSize.medium, '7,500,1000'),
        ('huge', WindowTextSize.medium, '7,500,1000'),
        ('small', WindowTextSize.small, '7,640,1280'),
        ('large', WindowTextSize.large, '7,400,800'),
      ]) {
        final phone = _Phone(options: {'window-fit-text-size': stored})
          ..view.focus('7');
        expect(phone.view.textSize, size);
        expect(phone.sent, [('window-focus', asked)]);
      }
    });

    test('keeps the windows of the PC in their order', () {
      final phone = _Phone();
      expect(phone.view.windows, isNull);
      phone.list();
      expect(phone.view.windows, [
        (
          id: '9007199254740993',
          title: 'Budget 2027',
          app: 'excel',
          minimized: false
        ),
        (id: '7', title: 'Holiday', app: 'mspaint', minimized: true),
      ]);
    });

    test('follows the window that was asked for, and no other', () {
      final phone = _Phone();
      expect(phone.rect('7'), isFalse);
      expect(phone.view.window, isNull);

      phone.view.focus('7');
      expect(phone.view.window, isNull);
      expect(phone.rect('8'), isFalse);
      expect(phone.view.window, isNull);

      expect(phone.rect('7', display: 1, x: -8, y: -1080), isTrue);
      expect(phone.view.window, '7');
      expect(phone.view.display, 1);
      expect(phone.view.rect, const Rect.fromLTWH(-8, -1080, 500, 1000));
      expect(phone.ended, 0);
    });

    test('shows the first window until the next one has a place', () {
      final phone = _Phone()..view.focus('7');
      phone.rect('7');
      phone.view.focus('8');
      expect(phone.rect('7', x: 900), isFalse);
      expect(phone.closed('7'), isFalse);
      expect(phone.view.window, '7');
      expect(phone.view.rect, const Rect.fromLTWH(100, 50, 500, 1000));

      phone.rect('8', x: 300);
      expect(phone.view.window, '8');
      expect(phone.view.rect, const Rect.fromLTWH(300, 50, 500, 1000));
      expect(phone.ended, 0);
    });

    test('ends the view when the PC closes the window', () {
      final phone = _Phone()..view.focus('7');
      phone.rect('7');
      expect(phone.closed('8'), isFalse);
      expect(phone.view.window, '7');

      expect(phone.closed('7'), isTrue);
      expect(phone.view.window, isNull);
      expect(phone.view.rect, isNull);
      expect(phone.ended, 1);
      // The PC has let go of the window already, and what follows is late.
      expect(phone.sent, [('window-focus', '7,500,1000')]);
      expect(phone.rect('7'), isFalse);
      expect(phone.view.window, isNull);
    });

    test('releases the window for the whole screen', () {
      final phone = _Phone()..view.focus('7');
      phone.rect('7');
      phone.sent.clear();
      phone.view.release();
      expect(phone.sent, [('window-release', '')]);
      expect(phone.view.window, isNull);
      expect(phone.view.rect, isNull);
      expect(phone.ended, 1);
    });

    test('ends a view once when the session starts again', () {
      final phone = _Phone();
      expect(phone.view.end(), isFalse);
      expect(phone.ended, 0);
      phone.view.focus('7');
      phone.rect('7');
      phone.sent.clear();
      expect(phone.view.end(), isTrue);
      expect(phone.view.window, isNull);
      expect(phone.ended, 1);
      expect(phone.view.end(), isFalse);
      expect(phone.ended, 1);
      expect(phone.sent, isEmpty);
    });

    test('asks again when the phone is turned', () {
      final phone = _Phone()..view.focus('7');
      phone.rect('7');
      phone.sent.clear();
      // A bar of the phone that comes with the soft keyboard.
      phone.size = const Size(400, 760);
      phone.view.onViewResized();
      expect(phone.sent, isEmpty);

      phone.size = const Size(800, 400);
      phone.view.onViewResized();
      phone.view.onViewResized();
      expect(phone.sent, [('window-focus', '7,1000,500')]);
    });

    test('does not ask when a turned phone has nothing to fit', () {
      final idle = _Phone()..size = const Size(800, 400);
      idle.view.onViewResized();
      expect(idle.sent, isEmpty);

      final phone = _Phone(options: {'window-fit-to-phone': 'N'})
        ..view.focus('7');
      phone.rect('7');
      phone.sent.clear();
      phone.size = const Size(800, 400);
      phone.view.onViewResized();
      expect(phone.sent, isEmpty);
    });

    test('applies a change of the fit to the window at once', () {
      final phone = _Phone();
      phone.view.fitToPhone = false;
      phone.view.fitToPhone = true;
      expect(phone.sent, isEmpty);

      phone.view.focus('7');
      phone.sent.clear();
      phone.view.textSize = WindowTextSize.large;
      expect(phone.options['window-fit-text-size'], 'large');
      phone.view.fitToPhone = false;
      expect(phone.options['window-fit-to-phone'], 'N');
      phone.view.fitToPhone = true;
      expect(phone.options['window-fit-to-phone'], 'Y');
      expect(phone.sent, [
        ('window-focus', '7,400,800'),
        ('window-focus', '7,0,0'),
        ('window-focus', '7,400,800'),
      ]);
    });

    test('tells its listeners about each change', () {
      final phone = _Phone();
      var told = 0;
      phone.view.addListener(() => told++);
      void tells(String what, void Function() change) {
        final before = told;
        change();
        expect(told, greaterThan(before), reason: what);
      }

      tells('list', phone.list);
      phone.view.focus('7');
      tells('rectangle', () => phone.rect('7'));
      tells('end', () => phone.closed('7'));
      tells('fit', () => phone.view.fitToPhone = false);
      tells('text size', () => phone.view.textSize = WindowTextSize.small);
    });
  });

  group('the sheet', () {
    Future<void> open(WidgetTester tester, _Phone phone,
        {double textScale = 1, bool mayChoose = true}) async {
      await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!),
        home: Builder(
            builder: (context) => TextButton(
                onPressed: () => showWindowViewSheet(
                    context, phone.view, (text) => text,
                    mayChoose: mayChoose),
                child: const Text('open'))),
      ));
      await tester.tap(find.text('open'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
    }

    Finder row(String title) => find.ancestor(
        of: find.text(title), matching: find.byType(ListTile));

    Finder mark(String title) => find.descendant(
        of: row(title), matching: find.byIcon(Icons.check));

    testWidgets('asks for the windows and waits for them, but not for ever',
        (tester) async {
      final phone = _Phone();
      await open(tester, phone);
      expect(phone.sent, [('window-list', '')]);
      expect(find.text('Whole screen'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('The PC did not answer. Please open this list again.'),
          findsOneWidget);

      phone.list();
      await tester.pump();
      expect(find.text('Budget 2027'), findsOneWidget);
      expect(find.text('The PC did not answer. Please open this list again.'),
          findsNothing);
    });

    testWidgets('shows the windows under the whole screen', (tester) async {
      final phone = _Phone();
      await open(tester, phone);
      phone.list();
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      final heights = [
        for (final text in ['Whole screen', 'Budget 2027', 'Holiday'])
          tester.getCenter(find.text(text)).dy
      ];
      expect(heights, [...heights]..sort());

      expect(
          find.descendant(of: row('Budget 2027'), matching: find.text('excel')),
          findsOneWidget);
      expect(
          find.descendant(
              of: row('Holiday'), matching: find.text('mspaint, minimized')),
          findsOneWidget);
      expect(mark('Whole screen'), findsOneWidget);
      expect(find.byIcon(Icons.check), findsOneWidget);
    });

    testWidgets('marks the window that is shown', (tester) async {
      final phone = _Phone()..view.focus('7');
      phone.rect('7');
      await open(tester, phone);
      phone.list();
      await tester.pump();
      expect(mark('Holiday'), findsOneWidget);
      expect(find.byIcon(Icons.check), findsOneWidget);
    });

    testWidgets('a tap on a window asks for it and closes the sheet',
        (tester) async {
      final phone = _Phone();
      await open(tester, phone);
      phone.list();
      await tester.pump();
      phone.sent.clear();
      await tester.tap(find.text('Budget 2027'));
      await tester.pumpAndSettle();
      expect(phone.sent, [('window-focus', '9007199254740993,500,1000')]);
      expect(find.text('Whole screen'), findsNothing);
    });

    testWidgets('the switch and the text size change the request',
        (tester) async {
      final phone = _Phone();
      await open(tester, phone);
      phone.list();
      await tester.pump();
      await tester.tap(find.text('Small'));
      await tester.pump();
      expect(phone.options, {'window-fit-text-size': 'small'});
      phone.sent.clear();
      await tester.tap(find.text('Holiday'));
      await tester.pumpAndSettle();
      expect(phone.sent, [('window-focus', '7,640,1280')]);

      // The windows of the PC may be others by now.
      await open(tester, phone);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      phone.list();
      await tester.pump();
      phone.sent.clear();
      await tester.tap(find.text('Fit to phone'));
      await tester.pump();
      expect(phone.options['window-fit-to-phone'], 'N');
      expect(phone.sent, [('window-focus', '7,0,0')]);
      // The text size belongs to the fit.
      await tester.tap(find.text('Large'));
      await tester.pump();
      expect(phone.options['window-fit-text-size'], 'small');
      await tester.tap(find.text('Budget 2027'));
      await tester.pumpAndSettle();
      expect(phone.sent.last, ('window-focus', '9007199254740993,0,0'));
    });

    testWidgets('a tap on the whole screen releases the window',
        (tester) async {
      final phone = _Phone()..view.focus('7');
      phone.rect('7');
      await open(tester, phone);
      phone.list();
      await tester.pump();
      phone.sent.clear();
      await tester.tap(find.text('Whole screen'));
      await tester.pumpAndSettle();
      expect(phone.sent, [('window-release', '')]);
      expect(phone.ended, 1);
      expect(find.text('Whole screen'), findsNothing);
    });

    testWidgets('an empty list says why', (tester) async {
      final phone = _Phone();
      await open(tester, phone);
      phone.list([]);
      await tester.pump();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      final note = find.text('No window to show. The PC may be locked.');
      expect(note, findsOneWidget);
      expect(tester.getCenter(note).dy,
          greaterThan(tester.getCenter(find.text('Whole screen')).dy));
    });

    testWidgets('a session that may not choose a window can still end the view',
        (tester) async {
      final phone = _Phone()..view.focus('7');
      phone.rect('7');
      phone.sent.clear();
      await open(tester, phone, mayChoose: false);
      expect(phone.sent, isEmpty);
      final note = find.text('This session may not use the mouse and keyboard '
          'of the PC, so it cannot choose a window.');
      expect(note, findsOneWidget);
      expect(tester.getCenter(note).dy,
          greaterThan(tester.getCenter(find.text('Whole screen')).dy));

      // A list that was asked for while the session could still choose.
      phone.list();
      await tester.pump();
      expect(note, findsOneWidget);
      expect(find.text('Budget 2027'), findsNothing);
      for (final text in ['Fit to phone', 'Text size', 'Medium']) {
        expect(find.text(text), findsOneWidget);
      }

      await tester.tap(find.text('Whole screen'));
      await tester.pumpAndSettle();
      expect(phone.sent, [('window-release', '')]);
      expect(phone.ended, 1);
    });

    testWidgets('a low view and large text leave everything in reach',
        (tester) async {
      tester.view.physicalSize = const Size(640, 340);
      tester.view.devicePixelRatio = 1;
      // The camera of a phone that lies on its side.
      tester.view.padding = const FakeViewPadding(left: 40);
      addTearDown(tester.view.reset);
      final phone = _Phone();
      await open(tester, phone, textScale: 2);
      phone.list();
      await tester.pump();
      await tester.scrollUntilVisible(find.text('Large'), 60,
          scrollable: find.byType(Scrollable).last);
      await tester.ensureVisible(find.text('Large'));
      await tester.pumpAndSettle();
      for (final text in ['Fit to phone', 'Text size', 'Small']) {
        expect(tester.getRect(find.text(text)).left, greaterThanOrEqualTo(40),
            reason: text);
      }
      await tester.tap(find.text('Large'));
      expect(phone.options, {'window-fit-text-size': 'large'});
    });
  });
}
