import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/preset_keys.dart';
import 'package:flutter_hbb/common/window_view.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/input_model.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

/// The input of a session without its core. It notes each key that is sent,
/// after the modifiers that are on at that moment.
class _Input extends Fake implements InputModel {
  @override
  bool ctrl = false;
  @override
  bool alt = false;
  @override
  bool shift = false;
  @override
  bool command = false;

  final sent = <String>[];

  /// The modifiers that are on.
  List<String> get on => [
        if (ctrl) 'ctrl',
        if (alt) 'alt',
        if (shift) 'shift',
        if (command) 'command',
      ];

  @override
  void inputKey(String name, {bool? down, bool? press}) =>
      sent.add([...on, name].join(' '));

  @override
  Future<void> moveMouse(double x, double y) async {}
}

/// A session without its core, the models of the view wired as in [FFI]. The PC
/// has one display.
class _FFI extends Fake implements FFI {
  _FFI() {
    ffiModel.pi.displays.value = [
      Display()
        ..width = 1920
        ..height = 1080
    ];
  }

  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  final _Input inputModel = _Input();
  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));
  @override
  late final CursorModel cursorModel = CursorModel(WeakReference(this));
  @override
  late final CanvasModel canvasModel = CanvasModel(WeakReference(this));
  @override
  late final WindowView windowView = WindowView(
      send: (key, value) {},
      // The title bar of a window is in view.
      getOption: (key) => key == kOptionWindowHideTitleBar ? 'N' : '',
      setOption: (key, value) {},
      getPeerOption: (key) async => '',
      setPeerOption: (key, value) {},
      viewSize: () => canvasModel.getSize(withKeyboard: false),
      onEnded: () {});

  /// Follows a window of the PC that lies at [rect].
  void showWindow(Rect rect) {
    windowView
      ..focus((id: '7', title: 'Holiday', app: 'mspaint', minimized: false))
      ..onRect({
        'id': '7',
        'display': 0,
        'x': rect.left.toInt(),
        'y': rect.top.toInt(),
        'width': rect.width.toInt(),
        'height': rect.height.toInt(),
        'closed': false,
        'title_bar': 0,
        'dpi': 96,
      });
    canvasModel.showWindow();
  }
}

const _newTab = Keystroke('VK_T', ctrl: true, shift: true);
const _desktop = Keystroke('VK_D', win: true);

void main() {
  test('the keys are those of the core that their labels name', () {
    expect(
        presetKeys.values.join(' '),
        'A B C D E F G H I J K L M N O P Q R S T U V W X Y Z '
        '0 1 2 3 4 5 6 7 8 9 F1 F2 F3 F4 F5 F6 F7 F8 F9 F10 F11 F12 '
        'Esc Tab Enter Space Backspace Delete Insert Home End Page Up Page Down '
        'Left Up Down Right Print Screen Plus Minus');

    // KEY_MAP: the name, then the character or the key that it stands for.
    final entry = RegExp(
        r'''\("(\w+)", Key::(?:Chr\('(.)' as _|ControlKey\(ControlKey::(\w+))\)\)''');
    final core = {
      for (final match
          in entry.allMatches(File('../src/client.rs').readAsStringSync()))
        match[1]: match[2]?.toUpperCase() ?? match[3]
    };
    const otherNames = {
      'Esc': 'Escape',
      'Enter': 'Return',
      'Left': 'LeftArrow',
      'Up': 'UpArrow',
      'Down': 'DownArrow',
      'Right': 'RightArrow',
      'Print Screen': 'Snapshot',
      'Plus': 'Add',
      'Minus': 'Subtract',
    };
    presetKeys.forEach((name, label) => expect(
        core[name], otherNames[label] ?? label.replaceAll(' ', ''),
        reason: name));
  });

  group('a keystroke', () {
    test('has its modifiers in one order, then its key', () {
      expect(_newTab.label, 'Ctrl+Shift+T');
      expect(
          const Keystroke('VK_DELETE',
                  win: true, shift: true, alt: true, ctrl: true)
              .label,
          'Ctrl+Alt+Shift+Win+Delete');
      expect(const Keystroke('VK_F5').label, 'F5');
      expect(const Keystroke('VK_ADD', ctrl: true).label, 'Ctrl+Plus');
    });

    test('goes out with its modifiers, which are as before then', () {
      final input = _Input();
      _newTab.send(input);
      expect(input.sent, ['ctrl shift VK_T']);
      expect(input.on, isEmpty);

      const Keystroke('VK_F4', alt: true).send(input);
      _desktop.send(input);
      const Keystroke('VK_ESCAPE').send(input);
      expect(input.sent.skip(1), ['alt VK_F4', 'command VK_D', 'VK_ESCAPE']);
      expect(input.on, isEmpty);
    });

    test('goes out with the modifiers that are on already, and they stay on',
        () {
      // As after a tap on Ctrl and on Win in the key tools.
      final input = _Input()
        ..ctrl = true
        ..command = true;
      _newTab.send(input);
      expect(input.on, ['ctrl', 'command']);

      input
        ..alt = true
        ..shift = true;
      const Keystroke('VK_F4').send(input);
      expect(input.on, ['ctrl', 'alt', 'shift', 'command']);
      expect(input.sent,
          ['ctrl shift command VK_T', 'ctrl alt shift command VK_F4']);
    });
  });

  test('the sheet always offers a larger and a smaller text', () {
    final input = _Input();
    for (final keystroke in fixedKeystrokes.values) {
      keystroke.send(input);
    }
    expect(fixedKeystrokes.keys, ['Ctrl +', 'Ctrl -']);
    expect(input.sent, ['ctrl VK_ADD', 'ctrl VK_SUBTRACT']);
  });

  group('the saved keystrokes', () {
    /// The labels that are read from the text [stored].
    List<String> read(String stored) => SavedKeystrokes(stored, (_) {})
        .all
        .map((keystroke) => keystroke.label)
        .toList();

    test('come back in the order in which they were saved', () {
      var stored = '';
      SavedKeystrokes('', (text) => stored = text)
        ..add(_newTab)
        ..add(const Keystroke('VK_F4', alt: true))
        ..add(_desktop);
      expect(read(stored), ['Ctrl+Shift+T', 'Alt+F4', 'Win+D']);

      SavedKeystrokes(stored, (text) => stored = text)
          .add(const Keystroke('VK_HOME'));
      expect(read(stored), ['Ctrl+Shift+T', 'Alt+F4', 'Win+D', 'Home']);
    });

    test('a text that cannot be read counts as empty', () {
      for (final stored in ['', '[', 'null', '7', '[7]', '{"key":"VK_A"}']) {
        expect(read(stored), isEmpty, reason: stored);
      }
    });

    test('one with a key that the list does not hold is left out', () {
      expect(
          read(jsonEncode([
            {'key': 'VK_SLEEP', 'ctrl': true},
            {'key': 'VK_D', 'win': true},
            {'win': true},
          ])),
          ['Win+D']);
    });

    test('one that is there already is not saved twice', () {
      final stored = <String>[];
      final saved = SavedKeystrokes('', stored.add)
        ..add(_newTab)
        ..add(const Keystroke('VK_T', shift: true, ctrl: true));
      expect(saved.all, hasLength(1));
      // Another modifier makes another keystroke.
      saved.add(const Keystroke('VK_T', ctrl: true));
      expect(saved.all, hasLength(2));
      // The sheet has this one as "Ctrl +".
      saved.add(const Keystroke('VK_ADD', ctrl: true));
      expect(saved.all, hasLength(2));
      expect(stored, hasLength(2));
    });

    test('a deleted one is gone, and the others stay', () {
      var stored = '';
      final saved = SavedKeystrokes('', (text) => stored = text)
        ..add(_newTab)
        ..add(_desktop)
        ..remove(const Keystroke('VK_T', ctrl: true, shift: true));
      expect(saved.all, [_desktop]);
      expect(read(stored), ['Win+D']);
    });
  });

  group('the sheet', () {
    late _Input input;
    // The option with the saved keystrokes.
    late String stored;
    var ctrlAltDel = 0;
    setUp(() {
      input = _Input();
      SavedKeystrokes('', (text) => stored = text)
        ..add(_newTab)
        ..add(_desktop);
      ctrlAltDel = 0;
    });

    Future<void> open(WidgetTester tester,
        {bool offersCtrlAltDel = true, double textScale = 1}) async {
      await tester.pumpWidget(MaterialApp(
        theme: MyTheme.lightTheme,
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!),
        home: Builder(
            builder: (context) => TextButton(
                onPressed: () => showPresetKeysSheet(
                    context,
                    input,
                    SavedKeystrokes(stored, (text) => stored = text),
                    (text) => text,
                    sendCtrlAltDel:
                        offersCtrlAltDel ? () => ctrlAltDel++ : null),
                child: const Text('open'))),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    /// The titles of the rows, from the top down.
    List<String?> rows(WidgetTester tester) => tester
        .widgetList<ListTile>(find.byType(ListTile))
        .map((row) => (row.title as Text).data)
        .toList();

    Future<void> tap(WidgetTester tester, String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.pumpAndSettle();
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    /// Taps the last row, which a low sheet does not show at first.
    Future<void> tapOther(WidgetTester tester) async {
      await tester.scrollUntilVisible(find.text('Other...'), 60,
          scrollable: find.byType(Scrollable).last);
      await tap(tester, 'Other...');
    }

    testWidgets('has the fixed keystrokes, the saved ones, then "Other..."',
        (tester) async {
      await open(tester);
      expect(rows(tester), [
        'Ctrl+Alt+Del',
        'Ctrl +',
        'Ctrl -',
        'Ctrl+Shift+T',
        'Win+D',
        'Other...'
      ]);
      expect(input.sent, isEmpty);
      expect(ctrlAltDel, 0);
    });

    testWidgets('a tap sends the keystroke and closes the sheet',
        (tester) async {
      for (final (row, sent) in [
        ('Ctrl -', 'ctrl VK_SUBTRACT'),
        ('Ctrl+Shift+T', 'ctrl shift VK_T'),
      ]) {
        await open(tester);
        await tap(tester, row);
        expect(input.sent.last, sent);
        expect(rows(tester), isEmpty);
      }
      expect(input.sent, hasLength(2));
      expect(ctrlAltDel, 0);
    });

    testWidgets('Ctrl+Alt+Del has a request of its own', (tester) async {
      await open(tester);
      await tap(tester, 'Ctrl+Alt+Del');
      expect(ctrlAltDel, 1);
      expect(input.sent, isEmpty);
      expect(rows(tester), isEmpty);

      await open(tester, offersCtrlAltDel: false);
      expect(rows(tester).first, 'Ctrl +');
    });

    testWidgets('the mark of a saved keystroke deletes it', (tester) async {
      await open(tester);
      final marks = find.byTooltip('Delete');
      expect(marks, findsNWidgets(2));
      await tester.tap(find.descendant(
          of: find.widgetWithText(ListTile, 'Ctrl+Shift+T'), matching: marks));
      await tester.pumpAndSettle();
      expect(rows(tester),
          ['Ctrl+Alt+Del', 'Ctrl +', 'Ctrl -', 'Win+D', 'Other...']);
      expect(SavedKeystrokes(stored, (_) {}).all, [_desktop]);
      expect(input.sent, isEmpty);
    });

    testWidgets('another keystroke is put together, sent and saved',
        (tester) async {
      await open(tester);
      await tap(tester, 'Other...');
      for (final text in ['Alt', 'Shift', 'F5', 'F4']) {
        await tap(tester, text);
      }
      // A second tap takes a modifier away again.
      await tap(tester, 'Shift');
      expect(find.text('Alt+F4'), findsOneWidget);
      expect(input.sent, isEmpty);

      await tap(tester, 'Send and save');
      expect(input.sent, ['alt VK_F4']);
      expect(input.on, isEmpty);
      expect(find.text('Send and save'), findsNothing);

      await open(tester);
      expect(rows(tester).skip(3),
          ['Ctrl+Shift+T', 'Win+D', 'Alt+F4', 'Other...']);
    });

    testWidgets('each modifier has its toggle', (tester) async {
      await open(tester);
      await tap(tester, 'Other...');
      await tap(tester, 'Page Down');
      for (final (modifier, label) in [
        ('Win', 'Win+Page Down'),
        ('Shift', 'Shift+Win+Page Down'),
        ('Alt', 'Alt+Shift+Win+Page Down'),
        ('Ctrl', 'Ctrl+Alt+Shift+Win+Page Down'),
      ]) {
        await tap(tester, modifier);
        expect(find.text(label), findsOneWidget);
      }
      await tap(tester, 'Send and save');
      expect(input.sent, ['ctrl alt shift command VK_NEXT']);
    });

    testWidgets('a modifier alone cannot be sent', (tester) async {
      await open(tester);
      await tap(tester, 'Other...');
      await tap(tester, 'Ctrl');
      await tap(tester, 'Send and save');
      expect(input.sent, isEmpty);
      expect(find.text('Send and save'), findsOneWidget);

      // The way back to the list.
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(rows(tester), hasLength(6));
      expect(SavedKeystrokes(stored, (_) {}).all, hasLength(2));
    });

    for (final textScale in [1.5, 3.0]) {
      testWidgets(
          'a low view and text of $textScale times its size leave everything '
          'in reach', (tester) async {
        tester.view.physicalSize = const Size(640, 340);
        tester.view.devicePixelRatio = 1;
        // The camera of a phone that lies on its side.
        tester.view.padding = const FakeViewPadding(left: 40);
        addTearDown(tester.view.reset);
        await open(tester, textScale: textScale);
        await tapOther(tester);

        // The button stays in view while the keys are scrolled.
        final button = tester.getRect(find.text('Send and save'));
        expect(button.bottom, lessThanOrEqualTo(340));
        for (final text in ['Win', 'A', 'Minus']) {
          await tap(tester, text);
          final key = tester.getRect(find.text(text));
          expect(key.left, greaterThanOrEqualTo(40), reason: text);
          expect(key.bottom, lessThanOrEqualTo(button.top), reason: text);
        }
        expect(tester.getRect(find.text('Send and save')), button);
        await tap(tester, 'Send and save');
        expect(input.sent, ['command VK_SUBTRACT']);
      });
    }

    testWidgets('a narrow view and very large text overlap nothing',
        (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester, textScale: 3);
      await tapOther(tester);
      for (final text in ['Ctrl', 'Shift', 'Print Screen']) {
        await tap(tester, text);
        final key = tester.getRect(find.text(text));
        expect(key.left, greaterThanOrEqualTo(0), reason: text);
        expect(key.right, lessThanOrEqualTo(320), reason: text);
      }
      await tap(tester, 'Send and save');
      expect(input.sent, ['ctrl shift VK_SNAPSHOT']);
    });
  });

  group('the keys row', () {
    final keys = [
      find.text('Esc'),
      find.text('Tab'),
      find.text('Enter'),
      find.byIcon(Icons.keyboard_arrow_left),
      find.byIcon(Icons.keyboard_arrow_up),
      find.byIcon(Icons.keyboard_arrow_down),
      find.byIcon(Icons.keyboard_arrow_right),
      find.text('Ctrl+C'),
    ];
    late _Input input;
    late List<double> heights;
    setUp(() {
      input = _Input();
      heights = [];
    });

    /// Shows the row at the bottom of a page that is [width] wide.
    Future<void> show(WidgetTester tester,
        {double width = 600, double textScale = 1}) async {
      tester.view.physicalSize = Size(width, 400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(MaterialApp(
        theme: MyTheme.lightTheme,
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!),
        home: Scaffold(
            bottomNavigationBar: KeysRow(input, onHeight: heights.add)),
      ));
    }

    testWidgets('has its eight keys in one line', (tester) async {
      await show(tester);
      final row = tester.getRect(find.byType(KeysRow));
      expect(row, const Rect.fromLTRB(0, 360, 600, 400));
      final centers = keys.map(tester.getCenter).toList();
      expect(centers.map((center) => center.dy), everyElement(380));
      final places = centers.map((center) => center.dx).toList();
      expect(places, [...places]..sort());
      // They take the whole width.
      final buttons = find.byType(TextButton);
      expect(buttons, findsNWidgets(8));
      expect(tester.getRect(buttons.first).left, 0);
      expect(tester.getRect(buttons.last).right, 600);
    });

    testWidgets('a tap sends the key', (tester) async {
      await show(tester);
      for (final key in keys) {
        await tester.tap(key);
      }
      expect(input.sent, [
        'VK_ESCAPE',
        'VK_TAB',
        'VK_ENTER',
        'VK_LEFT',
        'VK_UP',
        'VK_DOWN',
        'VK_RIGHT',
        'ctrl VK_C',
      ]);
      expect(input.on, isEmpty);
    });

    testWidgets('scrolls sideways where there is no room for all keys',
        (tester) async {
      for (final textScale in [1.0, 3.0]) {
        input.sent.clear();
        await tester.pumpWidget(const SizedBox());
        await show(tester, width: 240, textScale: textScale);
        expect(tester.getSize(find.byType(KeysRow)), const Size(240, 40));
        // The row is high enough for its text.
        expect(
            tester
                .renderObject<RenderBox>(keys.last)
                .getMinIntrinsicHeight(double.infinity),
            lessThan(40));

        expect(tester.getRect(keys.last).left, greaterThan(240));
        await tester.drag(find.byType(KeysRow), const Offset(-900, 0));
        await tester.pumpAndSettle();
        expect(tester.getRect(keys.last).right, lessThanOrEqualTo(240));
        expect(input.sent, isEmpty);
        await tester.tap(keys.last);
        expect(input.sent, ['ctrl VK_C']);
      }
    });

    testWidgets('tells how much of the height it takes', (tester) async {
      await show(tester);
      expect(heights, [40]);
      await tester.pumpWidget(const SizedBox());
      expect(heights, [40, 0]);
    });
  });

  group('the view of a phone', () {
    late _FFI ffi;
    late bool wasMobile;
    setUp(() {
      wasMobile = isMobile;
      isMobile = true;
      ffi = _FFI();
    });
    tearDown(() => isMobile = wasMobile);

    test('ends above the keys row', () {
      final canvas = ffi.canvasModel;
      final whole = canvas.getSize();
      canvas.keysRowHeight = 40;
      final above = Size(whole.width, whole.height - 40);
      expect(canvas.getSize(), above);
      expect(canvas.getSize(withKeyboard: false), above);

      // A desktop has no such row.
      isMobile = false;
      expect(canvas.getSize(), whole);
    });

    testWidgets('has no keys row while the soft keyboard is shown',
        (tester) async {
      final canvas = ffi.canvasModel;
      final whole = canvas.getSize();
      canvas.keysRowHeight = 40;
      ffi.cursorModel.keyHelpToolsVisibilityChanged(
          const Rect.fromLTWH(0, 0, 400, 50), true);
      expect(canvas.getSize(), Size(whole.width, whole.height - 50));
      // A window is fitted to the view without the keyboard.
      expect(canvas.getSize(withKeyboard: false),
          Size(whole.width, whole.height - 40));
      await tester.pump(const Duration(milliseconds: 100));
    });

    test('has a fitted window above the keys row', () {
      // 500 x 1000 pixels of the PC.
      const window = Rect.fromLTWH(100, 50, 500, 1000);
      ffi.showWindow(window);
      final canvas = ffi.canvasModel;
      final height = canvas.getSize().height;
      double bottom() => canvas.y + window.bottom * canvas.scale;
      expect(bottom(), height);

      canvas.keysRowHeight = 40;
      canvas.showWindow();
      expect(bottom(), closeTo(height - 40, 0.001));
      expect(canvas.y + window.top * canvas.scale, closeTo(0, 0.001));
    });
  });
}
