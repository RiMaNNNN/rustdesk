import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/window_view.dart';
import 'package:flutter_test/flutter_test.dart';

// An id above 2^53, where a number of JSON loses its last digit.
const PeerWindow _budget = (
  id: '9007199254740993',
  title: 'Budget 2027',
  app: 'excel',
  minimized: false
);
const PeerWindow _holiday =
    (id: '7', title: 'Holiday', app: 'mspaint', minimized: true);
const PeerWindow _letter =
    (id: '8', title: 'Letter', app: 'winword', minimized: false);

/// A phone with its options and its view, and what it sends to the PC.
class _Phone {
  _Phone({Map<String, String>? options, Map<String, String>? peerOptions})
      : options = options ?? {},
        peerOptions = peerOptions ?? {};

  final Map<String, String> options;

  /// What the phone stores for this PC.
  final Map<String, String> peerOptions;
  final sent = <(String, String)>[];
  Size size = const Size(400, 800);
  int ended = 0;

  late final view = WindowView(
    send: (key, value) => sent.add((key, value)),
    getOption: (key) => options[key] ?? '',
    setOption: (key, value) => options[key] = value,
    getPeerOption: (key) async => peerOptions[key] ?? '',
    setPeerOption: (key, value) => peerOptions[key] = value,
    viewSize: () => size,
    onEnded: () => ended++,
  );

  /// The PC tells where the window [id] is. Its program draws its own title bar
  /// unless there is a [titleBar].
  bool rect(String id,
          {int display = 0,
          int x = 100,
          int y = 50,
          int width = 500,
          int height = 1000,
          int titleBar = 0,
          int dpi = 96}) =>
      view.onRect({
        'name': 'window_rect',
        'id': id,
        'display': display,
        'x': x,
        'y': y,
        'width': width,
        'height': height,
        'closed': false,
        'title_bar': titleBar,
        'dpi': dpi,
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
        'title_bar': 0,
        'dpi': 0,
      });

  /// The PC answers with its open [windows].
  void list([List<PeerWindow> windows = const [_budget, _holiday]]) =>
      view.onList({
        'name': 'window_list',
        'windows': [
          for (final w in windows)
            {
              'id': w.id,
              'title': w.title,
              'app': w.app,
              'minimized': w.minimized
            }
        ],
      });
}

void main() {
  group('the zoom onto a window', () {
    // Where the corners of the window land in the view.
    Rect shown(Rect window, Size view, {bool atTop = false}) {
      final canvas = canvasForWindow(window, view, atTop: atTop);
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

    test('a window at the top has the height that is left below it', () {
      expect(
          shown(const Rect.fromLTWH(320, 200, 1000, 500), const Size(400, 800),
              atTop: true),
          const Rect.fromLTWH(0, 0, 400, 200));
      expect(
          shown(const Rect.fromLTWH(200, 100, 200, 1600), const Size(400, 800),
              atTop: true),
          const Rect.fromLTWH(150, 0, 100, 800));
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

  test('the height to hide is the one set, else the title bar, else 40', () {
    for (final (own, titleBar, dpi, height) in const [
      (null, 31, 96, 31),
      (null, 45, 144, 30),
      (null, 58, 192, 29),
      (null, 0, 192, 40),
      (64, 31, 96, 64),
      (64, 0, 192, 64),
      (0, 31, 96, 0),
      // A PC that does not tell them.
      (null, 0, 0, 40),
    ]) {
      expect(heightToHide(own, titleBar, dpi), height,
          reason: '$own, $titleBar at $dpi');
    }
  });

  group('the part of a window to zoom onto', () {
    const display = Rect.fromLTWH(-1920, 100, 1920, 1080);
    const window = Rect.fromLTWH(-1000, 200, 500, 400);

    test('leaves out the strip at the top', () {
      expect(contentOnDisplay(window, display, 60),
          const Rect.fromLTWH(920, 160, 500, 340));
      expect(contentOnDisplay(window, display, 0),
          windowOnDisplay(window, display));
    });

    test('counts the strip from the top of the window, not of the display', () {
      // 8 pixels of the title bar lie above the display already.
      expect(
          contentOnDisplay(
              const Rect.fromLTWH(-1928, 92, 1936, 1048), display, 31),
          const Rect.fromLTRB(0, 23, 1920, 1040));
      expect(
          contentOnDisplay(
              const Rect.fromLTWH(-1000, 50, 500, 400), display, 31),
          const Rect.fromLTRB(920, 0, 1420, 350));
    });

    test('is all of a window that fills its display', () {
      // The lock screen, a consent prompt, or a program in full screen.
      const whole = Rect.fromLTWH(0, 0, 1920, 1080);
      expect(contentOnDisplay(display, display, 40), whole);
      expect(contentOnDisplay(display.inflate(8), display, 40), whole);
    });

    test('is all of a window of which the strip takes the half', () {
      const low = Rect.fromLTWH(-1000, 200, 500, 80);
      expect(contentOnDisplay(low, display, 40),
          const Rect.fromLTWH(920, 100, 500, 80));
      expect(contentOnDisplay(low, display, 39),
          const Rect.fromLTWH(920, 139, 500, 41));
      expect(contentOnDisplay(low, display, 200),
          const Rect.fromLTWH(920, 100, 500, 80));
    });

    test('is null beside the display', () {
      expect(
          contentOnDisplay(
              const Rect.fromLTWH(10, 200, 500, 400), display, 40),
          isNull);
    });
  });

  test('the size asked for follows the view, the text size and the hidden top',
      () {
    const view = Size(411.4, 800.6);
    expect(wantedWindowSize(view, WindowTextSize.small, 0),
        (width: 658, height: 1281));
    expect(wantedWindowSize(view, WindowTextSize.medium, 0),
        (width: 514, height: 1001));
    expect(wantedWindowSize(view, WindowTextSize.large, 0),
        (width: 411, height: 801));
    // The inner part of the window keeps the shape of the view.
    expect(wantedWindowSize(view, WindowTextSize.medium, 40),
        (width: 514, height: 1041));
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
      final phone = _Phone()..view.focus(_budget);
      expect(phone.sent, [('window-focus', '9007199254740993,500,1040')]);
    });

    test('asks for a window as it is without "Fit to phone"', () {
      final phone = _Phone(options: {'window-fit-to-phone': 'N'})
        ..view.focus(_holiday);
      expect(phone.view.fitToPhone, isFalse);
      expect(phone.sent, [('window-focus', '7,0,0')]);
    });

    test('takes the text size from its option, else the medium one', () {
      for (final (stored, size, asked) in [
        ('', WindowTextSize.medium, '7,500,1040'),
        ('huge', WindowTextSize.medium, '7,500,1040'),
        ('small', WindowTextSize.small, '7,640,1320'),
        ('large', WindowTextSize.large, '7,400,840'),
      ]) {
        final phone = _Phone(options: {'window-fit-text-size': stored})
          ..view.focus(_holiday);
        expect(phone.view.textSize, size);
        expect(phone.sent, [('window-focus', asked)]);
      }
    });

    test('keeps the windows of the PC in their order', () {
      final phone = _Phone();
      expect(phone.view.windows, isNull);
      phone.list();
      expect(phone.view.windows, [_budget, _holiday]);
    });

    test('follows the window that was asked for, and no other', () {
      final phone = _Phone();
      expect(phone.rect('7'), isFalse);
      expect(phone.view.window, isNull);

      phone.view.focus(_holiday);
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
      final phone = _Phone()..view.focus(_holiday);
      phone.rect('7');
      phone.view.focus(_letter);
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
      final phone = _Phone()..view.focus(_holiday);
      phone.rect('7');
      expect(phone.closed('8'), isFalse);
      expect(phone.view.window, '7');

      expect(phone.closed('7'), isTrue);
      expect(phone.view.window, isNull);
      expect(phone.view.rect, isNull);
      expect(phone.ended, 1);
      // The PC has let go of the window already, and what follows is late.
      expect(phone.sent, [('window-focus', '7,500,1040')]);
      expect(phone.rect('7'), isFalse);
      expect(phone.view.window, isNull);
    });

    test('releases the window for the whole screen', () {
      final phone = _Phone()..view.focus(_holiday);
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
      phone.view.focus(_holiday);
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
      final phone = _Phone()..view.focus(_holiday);
      phone.rect('7');
      phone.sent.clear();
      // A bar of the phone that comes with the soft keyboard.
      phone.size = const Size(400, 760);
      phone.view.onViewResized();
      expect(phone.sent, isEmpty);

      phone.size = const Size(800, 400);
      phone.view.onViewResized();
      phone.view.onViewResized();
      expect(phone.sent, [('window-focus', '7,1000,540')]);
    });

    test('does not ask when a turned phone has nothing to fit', () {
      final idle = _Phone()..size = const Size(800, 400);
      idle.view.onViewResized();
      expect(idle.sent, isEmpty);

      final phone = _Phone(options: {'window-fit-to-phone': 'N'})
        ..view.focus(_holiday);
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

      phone.view.focus(_holiday);
      phone.sent.clear();
      phone.view.textSize = WindowTextSize.large;
      expect(phone.options['window-fit-text-size'], 'large');
      phone.view.fitToPhone = false;
      expect(phone.options['window-fit-to-phone'], 'N');
      phone.view.fitToPhone = true;
      expect(phone.options['window-fit-to-phone'], 'Y');
      expect(phone.sent, [
        ('window-focus', '7,400,840'),
        ('window-focus', '7,0,0'),
        ('window-focus', '7,400,840'),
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
      phone.view.focus(_holiday);
      tells('rectangle', () => phone.rect('7'));
      tells('hidden height', () => phone.view.hiddenTop = 60);
      tells('end', () => phone.closed('7'));
      tells('fit', () => phone.view.fitToPhone = false);
      tells('text size', () => phone.view.textSize = WindowTextSize.small);
      tells('title bar', () => phone.view.hideTitleBar = false);
    });
  });

  group('the hidden title bar', () {
    test('is added to the height that the PC is asked for', () {
      for (final (stored, hides, asked) in [
        ('', true, '7,500,1040'),
        ('Y', true, '7,500,1040'),
        ('N', false, '7,500,1000'),
      ]) {
        final phone = _Phone(options: {'window-hide-title-bar': stored})
          ..view.focus(_holiday);
        expect(phone.view.hideTitleBar, hides);
        expect(phone.sent, [('window-focus', asked)]);
      }
    });

    test('is asked for once more when the PC has told its height', () {
      final phone = _Phone()..view.focus(_holiday);
      expect(phone.view.hiddenTop, 40);
      for (var i = 0; i < 2; i++) {
        phone.rect('7', titleBar: 45, dpi: 144);
        expect(phone.view.hiddenTop, 30);
        expect(phone.view.hiddenStrip, 45);
        expect(phone.sent, [
          ('window-focus', '7,500,1040'),
          ('window-focus', '7,500,1030'),
        ]);
      }
    });

    test('is not asked for when the window changes by itself', () {
      final phone = _Phone()..view.focus(_holiday);
      phone.rect('7', titleBar: 31);
      phone.rect('7', titleBar: 31);
      phone.sent.clear();
      // Maximized, and in full screen. A request would undo both.
      for (final (titleBar, strip) in [(23, 23.0), (0, 40.0)]) {
        phone.rect('7', titleBar: titleBar);
        expect(phone.view.hiddenStrip, strip);
      }
      expect(phone.sent, isEmpty);

      // The answer to the next request counts again.
      phone.size = const Size(800, 400);
      phone.view.onViewResized();
      phone.rect('7', titleBar: 31);
      expect(phone.sent, [
        ('window-focus', '7,1000,540'),
        ('window-focus', '7,1000,531'),
      ]);
    });

    test('is not known for a window that was not shown yet', () {
      final phone = _Phone()..view.focus(_holiday);
      phone.rect('7', titleBar: 31);
      phone.sent.clear();
      phone.view.focus(_holiday);
      phone.view.focus(_letter);
      expect(phone.sent, [
        ('window-focus', '7,500,1031'),
        ('window-focus', '8,500,1040'),
      ]);
    });

    test('has the height that is set for the program of the window', () {
      final phone = _Phone()..view.focus(_holiday);
      phone.rect('7', titleBar: 31);
      phone.sent.clear();
      phone.view.hiddenTop = 64;
      expect(phone.options, {'window-hidden-top': '{"mspaint":64}'});
      phone.rect('7', titleBar: 62, dpi: 192);
      expect(phone.view.hiddenTop, 64);
      expect(phone.view.hiddenStrip, 128);

      phone.view.focus(_letter);
      expect(phone.view.hiddenTop, 40);
      phone.view.hiddenTop = 0;
      expect(phone.sent, [
        ('window-focus', '7,500,1064'),
        ('window-focus', '8,500,1040'),
        ('window-focus', '8,500,1000'),
      ]);

      // The app is started again.
      final next = _Phone(options: phone.options)
        ..view.focus(_letter)
        ..view.focus(_holiday);
      expect(next.sent, [
        ('window-focus', '8,500,1000'),
        ('window-focus', '7,500,1064'),
      ]);
    });

    test('has a height from 0 to 200', () {
      for (final (set, height) in [(-4, 0), (0, 0), (200, 200), (204, 200)]) {
        final phone = _Phone()
          ..view.focus(_holiday)
          ..view.hiddenTop = set;
        expect(phone.view.hiddenTop, height);
        expect(jsonDecode(phone.options['window-hidden-top']!),
            {'mspaint': height});
      }
    });

    test('has no height of its own when the option cannot be read', () {
      for (final stored in [
        '',
        'x',
        '{"mspaint":64',
        'null',
        '[64]',
        '64',
        '{"mspaint":"64"}',
      ]) {
        final phone = _Phone(options: {'window-hidden-top': stored})
          ..view.focus(_holiday);
        expect(phone.view.hiddenTop, 40, reason: stored);
        phone.view.hiddenTop = 44;
        expect(phone.options['window-hidden-top'], '{"mspaint":44}');
      }
    });

    test('comes into view without "Hide title bar"', () {
      final phone = _Phone()..view.focus(_holiday);
      phone.rect('7', titleBar: 31);
      phone.sent.clear();
      phone.view.hideTitleBar = false;
      expect(phone.options, {'window-hide-title-bar': 'N'});
      phone.rect('7', titleBar: 31);
      expect(phone.view.hiddenStrip, 0);
      phone.view.hideTitleBar = true;
      expect(phone.options, {'window-hide-title-bar': 'Y'});
      phone.rect('7', titleBar: 31);
      expect(phone.view.hiddenStrip, 31);
      expect(phone.sent, [
        ('window-focus', '7,500,1000'),
        ('window-focus', '7,500,1031'),
      ]);
    });

    test('is hidden in a window that is not fitted to the phone', () {
      final phone = _Phone(options: {'window-fit-to-phone': 'N'})
        ..view.focus(_holiday);
      phone.rect('7', titleBar: 45, dpi: 144);
      expect(phone.view.hiddenStrip, 45);
      expect(phone.sent, [('window-focus', '7,0,0')]);
    });

    test('stays in view when the PC does not tell the density', () {
      final phone = _Phone()..view.focus(_holiday);
      phone.rect('7', dpi: 0);
      expect(phone.view.hiddenStrip, 0);
    });
  });

  group('the window after a reconnect', () {
    const stored = '{"id":"7","app":"mspaint","title":"Holiday"}';

    PeerWindow window(String id, String app, String title) =>
        (id: id, title: title, app: app, minimized: false);

    test('is the same one, else the one of its program that fits', () {
      for (final (what, windows, id) in [
        (
          'the same, with another title now',
          [window('5', 'mspaint', 'Holiday'), window('7', 'mspaint', 'Work')],
          '7'
        ),
        (
          'its id belongs to another program now',
          [window('7', 'excel', 'Budget'), window('9', 'mspaint', 'Holiday')],
          '9'
        ),
        (
          'the first of its title',
          [
            window('5', 'mspaint', 'Work'),
            window('9', 'mspaint', 'Holiday'),
            window('10', 'mspaint', 'Holiday')
          ],
          '9'
        ),
        (
          'the only one of its program',
          [window('9', 'excel', 'Holiday'), window('5', 'mspaint', 'Work')],
          '5'
        ),
        (
          'two of its program, none of its title',
          [window('5', 'mspaint', 'Work'), window('6', 'mspaint', 'Home')],
          null
        ),
        ('none of its program', [window('6', 'excel', 'Holiday')], null),
        ('no window at all', <PeerWindow>[], null),
      ]) {
        expect(findWindow(_holiday, windows)?.id, id, reason: what);
      }
    });

    test('is remembered for the PC as soon as it is shown', () {
      final phone = _Phone()..view.focus(_holiday);
      expect(phone.peerOptions, isEmpty);
      phone.rect('7');
      expect(phone.peerOptions, {'window-last': stored});
      // Once is enough, however often it is moved.
      phone.peerOptions.clear();
      phone.rect('7', x: 200);
      expect(phone.peerOptions, isEmpty);

      phone.view.focus(_letter);
      phone.rect('8');
      expect(jsonDecode(phone.peerOptions['window-last']!),
          {'id': '8', 'app': 'winword', 'title': 'Letter'});
    });

    test('is forgotten with the view, but not with the session', () {
      for (final (what, end, isKept) in <(String, void Function(_Phone), bool)>[
        ('a new start of the session', (phone) => phone.view.end(), true),
        ('the end of the session', (phone) => phone.view.clear(), true),
        ('"Whole screen"', (phone) => phone.view.release(), false),
        ('closed on the PC', (phone) => phone.closed('7'), false),
      ]) {
        final phone = _Phone()..view.focus(_holiday);
        phone.rect('7');
        end(phone);
        expect(phone.view.window, isNull);
        expect(phone.peerOptions['window-last'], isKept ? stored : '',
            reason: what);
      }
    });

    test('is asked for when the PC lists it', () async {
      for (final (what, windows, asked) in [
        ('the same', [_budget, _holiday], '7,500,1040'),
        (
          'one of its title',
          [window('5', 'mspaint', 'Work'), window('9', 'mspaint', 'Holiday')],
          '9,500,1040'
        ),
        (
          'the only one of its program',
          [_budget, window('5', 'mspaint', 'Work')],
          '5,500,1040'
        ),
        ('none that fits', [_budget], null),
      ]) {
        final phone = _Phone(peerOptions: {'window-last': stored});
        expect(await phone.view.reopen(), isTrue);
        expect(phone.sent, [('window-list', '')]);
        phone.list(windows);
        expect(phone.sent, [
          ('window-list', ''),
          if (asked != null) ('window-focus', asked),
        ], reason: what);
        expect(phone.peerOptions, {'window-last': stored});

        // A later list is there for the sheet alone.
        phone.sent.clear();
        phone.list();
        expect(phone.sent, isEmpty, reason: what);
      }
    });

    test('is not looked for when none is remembered', () async {
      for (final text in ['', 'x', 'null', '{}', '["7"]', '{"id":7}']) {
        final phone = _Phone(peerOptions: {'window-last': text});
        expect(await phone.view.reopen(), isFalse, reason: text);
        expect(phone.sent, isEmpty);
      }
      expect(await _Phone().view.reopen(), isFalse);
    });

    testWidgets('is not asked for when the list comes too late',
        (tester) async {
      final phone = _Phone(peerOptions: {'window-last': stored});
      await phone.view.reopen();
      await tester.pump(const Duration(seconds: 5));
      phone.list();
      expect(phone.sent, [('window-list', '')]);
      expect(phone.peerOptions, {'window-last': stored});
    });

    testWidgets('is not asked for when the view or the session ends before',
        (tester) async {
      for (final end in <void Function(WindowView)>[
        (view) => view.release(),
        (view) => view.clear(),
      ]) {
        final phone = _Phone(peerOptions: {'window-last': stored});
        await phone.view.reopen();
        phone.sent.clear();
        end(phone.view);
        phone.list();
        expect(phone.sent.where((request) => request.$1 == 'window-focus'),
            isEmpty);
      }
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
      final phone = _Phone()..view.focus(_holiday);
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
      expect(phone.sent, [('window-focus', '9007199254740993,500,1040')]);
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
      expect(phone.sent, [('window-focus', '7,640,1320')]);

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

    testWidgets('the height of the hidden title bar is set for the program',
        (tester) async {
      final phone = _Phone()..view.focus(_holiday);
      phone.rect('7', titleBar: 31);
      phone.rect('7', titleBar: 31);
      await open(tester, phone);
      phone.list();
      await tester.pump();
      phone.sent.clear();

      final height = row('Hidden height');
      Finder button(IconData icon) =>
          find.descendant(of: height, matching: find.byIcon(icon));
      for (final text in ['mspaint', '31']) {
        expect(find.descendant(of: height, matching: find.text(text)),
            findsOneWidget);
      }
      await tester.tap(button(Icons.add));
      await tester.pump();
      expect(phone.options['window-hidden-top'], '{"mspaint":35}');
      await tester.tap(button(Icons.remove));
      await tester.tap(button(Icons.remove));
      await tester.pump();
      expect(phone.options['window-hidden-top'], '{"mspaint":27}');
      expect(find.descendant(of: height, matching: find.text('27')),
          findsOneWidget);
      expect(phone.sent, [
        ('window-focus', '7,500,1035'),
        ('window-focus', '7,500,1031'),
        ('window-focus', '7,500,1027'),
      ]);

      await tester.tap(find.text('Hide title bar'));
      await tester.pump();
      expect(phone.options['window-hide-title-bar'], 'N');
      expect(phone.sent.last, ('window-focus', '7,500,1000'));
      expect(height, findsNothing);
      await tester.tap(find.text('Hide title bar'));
      await tester.pump();
      expect(phone.options['window-hide-title-bar'], 'Y');
      expect(height, findsOneWidget);

      // Without a window there is no program to set it for.
      phone.closed('7');
      await tester.pump();
      expect(height, findsNothing);
      expect(find.text('Hide title bar'), findsOneWidget);
    });

    testWidgets('the hidden height stops at its limits', (tester) async {
      for (final (height, off, on) in [
        (0, Icons.remove, Icons.add),
        (200, Icons.add, Icons.remove),
      ]) {
        final phone = _Phone(options: {
          'window-hidden-top': jsonEncode({'mspaint': height})
        })
          ..view.focus(_holiday);
        await open(tester, phone);
        phone.list();
        await tester.pump();
        VoidCallback? action(IconData icon) => tester
            .widget<IconButton>(find.widgetWithIcon(IconButton, icon))
            .onPressed;
        expect(action(off), isNull, reason: '$height');
        expect(action(on), isNotNull, reason: '$height');
        await tester.tap(find.text('Whole screen'));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('a tap on the whole screen releases the window',
        (tester) async {
      final phone = _Phone()..view.focus(_holiday);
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
      final phone = _Phone()..view.focus(_holiday);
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
      final phone = _Phone()..view.focus(_holiday);
      await open(tester, phone, textScale: 2);
      phone.list();
      await tester.pump();
      Future<void> reach(Finder target) async {
        await tester.scrollUntilVisible(target, 60,
            scrollable: find.byType(Scrollable).last);
        await tester.ensureVisible(target);
        await tester.pumpAndSettle();
      }

      for (final text in [
        'Fit to phone',
        'Text size',
        'Small',
        'Large',
        'Hide title bar',
        'Hidden height',
      ]) {
        await reach(find.text(text));
        expect(tester.getRect(find.text(text)).left, greaterThanOrEqualTo(40),
            reason: text);
        if (text == 'Large') await tester.tap(find.text(text));
      }
      expect(phone.options, {'window-fit-text-size': 'large'});
      await tester.tap(find.byIcon(Icons.add));
      expect(phone.options['window-hidden-top'], '{"mspaint":44}');
    });

    testWidgets('a narrow view and very large text overlap nothing',
        (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final phone = _Phone(options: {'window-hidden-top': '{"mspaint":200}'})
        ..view.focus(_holiday);
      await open(tester, phone, textScale: 3);
      phone.list();
      await tester.pump();
      await tester.scrollUntilVisible(find.byIcon(Icons.add), 60,
          scrollable: find.byType(Scrollable).last);
      final parts = [
        find.text('Hidden height'),
        find.byIcon(Icons.remove),
        find.text('200'),
        find.byIcon(Icons.add),
      ].map(tester.getRect).toList();
      for (var i = 1; i < parts.length; i++) {
        expect(parts[i].left, greaterThanOrEqualTo(parts[i - 1].right));
      }
      expect(parts.first.left, greaterThanOrEqualTo(0));
      expect(parts.last.right, lessThanOrEqualTo(320));
    });
  });
}
