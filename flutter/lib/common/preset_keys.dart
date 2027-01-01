/// Keystrokes that the phone sends to the PC with one tap: the sheet with the preset
/// keystrokes, and the row with some keys at the bottom of the session.
///
/// The input of the session and the texts of the options come from outside, so that
/// it can be unit-tested without the core.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/models/input_model.dart';

/// The keys that a user can choose: the name of each in `KEY_MAP` of the core, and
/// its label.
///
/// Plus and minus are those of the numeric pad, which are the same keys in every
/// keyboard layout of the PC.
final Map<String, String> presetKeys = {
  for (final key in 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789'.split(''))
    'VK_$key': key,
  for (var i = 1; i <= 12; i++) 'VK_F$i': 'F$i',
  'VK_ESCAPE': 'Esc',
  'VK_TAB': 'Tab',
  'VK_ENTER': 'Enter',
  'VK_SPACE': 'Space',
  'VK_BACK': 'Backspace',
  'VK_DELETE': 'Delete',
  'VK_INSERT': 'Insert',
  'VK_HOME': 'Home',
  'VK_END': 'End',
  'VK_PRIOR': 'Page Up',
  'VK_NEXT': 'Page Down',
  'VK_LEFT': 'Left',
  'VK_UP': 'Up',
  'VK_DOWN': 'Down',
  'VK_RIGHT': 'Right',
  'VK_SNAPSHOT': 'Print Screen',
  'VK_ADD': 'Plus',
  'VK_SUBTRACT': 'Minus',
};

/// One key of the PC, with the modifiers that are held while it is pressed.
class Keystroke {
  /// Creates the keystroke of the key that [presetKeys] has under the name [key],
  /// with the modifiers that are true of [ctrl], [alt], [shift] and [win].
  const Keystroke(this.key,
      {this.ctrl = false,
      this.alt = false,
      this.shift = false,
      this.win = false});

  /// The name of the key in [presetKeys].
  final String key;

  /// Whether the modifier of that name is held.
  final bool ctrl, alt, shift, win;

  /// The modifiers and the key in the words of a keyboard, as in "Ctrl+Shift+T".
  String get label => [
        if (ctrl) 'Ctrl',
        if (alt) 'Alt',
        if (shift) 'Shift',
        if (win) 'Win',
        presetKeys[key]
      ].join('+');

  /// Sends the keystroke to the PC through [input], the input of the session.
  ///
  /// A modifier that the user has switched on in the key tools goes out with it, and
  /// stays on.
  void send(InputModel input) {
    final before = (
      ctrl: input.ctrl,
      alt: input.alt,
      shift: input.shift,
      command: input.command
    );
    input
      ..ctrl |= ctrl
      ..alt |= alt
      ..shift |= shift
      ..command |= win
      ..inputKey(key)
      ..ctrl = before.ctrl
      ..alt = before.alt
      ..shift = before.shift
      ..command = before.command;
  }

  @override
  bool operator ==(Object other) => other is Keystroke && other.label == label;

  @override
  int get hashCode => label.hashCode;
}

/// The keystrokes that the sheet always offers, by their labels there. Most programs
/// take them for a larger and a smaller text.
const Map<String, Keystroke> fixedKeystrokes = {
  'Ctrl +': Keystroke('VK_ADD', ctrl: true),
  'Ctrl -': Keystroke('VK_SUBTRACT', ctrl: true),
};

/// The keystrokes that the user saved.
class SavedKeystrokes {
  /// Reads the keystrokes from [stored], the text of their option, and gives [store]
  /// the new text at each change.
  ///
  /// A text that cannot be read counts as empty, and a keystroke with a key that
  /// [presetKeys] does not hold is left out.
  SavedKeystrokes(String stored, void Function(String text) store)
      : _all = _read(stored),
        _store = store;

  final List<Keystroke> _all;
  final void Function(String text) _store;

  /// The keystrokes in the order in which they were saved.
  Iterable<Keystroke> get all => _all;

  /// Saves [keystroke], unless the sheet has it already.
  void add(Keystroke keystroke) {
    if (_all.contains(keystroke) || fixedKeystrokes.containsValue(keystroke)) {
      return;
    }
    _all.add(keystroke);
    _write();
  }

  /// Deletes the saved [keystroke].
  void remove(Keystroke keystroke) {
    _all.remove(keystroke);
    _write();
  }

  static List<Keystroke> _read(String stored) {
    try {
      return [
        for (final saved in jsonDecode(stored))
          if (presetKeys.containsKey(saved['key']))
            Keystroke(saved['key'],
                ctrl: saved['ctrl'] == true,
                alt: saved['alt'] == true,
                shift: saved['shift'] == true,
                win: saved['win'] == true)
      ];
    } catch (_) {
      return [];
    }
  }

  void _write() => _store(jsonEncode([
        for (final keystroke in _all)
          {
            'key': keystroke.key,
            'ctrl': keystroke.ctrl,
            'alt': keystroke.alt,
            'shift': keystroke.shift,
            'win': keystroke.win,
          }
      ]));
}

/// Opens the sheet that sends a keystroke to the PC: a fixed one, a saved one, or
/// another one, which is saved then.
///
/// [context] is the page of the session, [input] its input, [saved] the keystrokes
/// that the user saved, and [translate] gives a text in the language of the app.
/// [sendCtrlAltDel] sends Ctrl+Alt+Del, which Windows does not take from a keyboard
/// that is simulated; it is null when the PC does not offer it. Returns when the
/// sheet is closed.
Future<void> showPresetKeysSheet(BuildContext context, InputModel input,
        SavedKeystrokes saved, String Function(String text) translate,
        {VoidCallback? sendCtrlAltDel}) =>
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Theme.of(context).dialogBackgroundColor,
      shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
      builder: (context) => ConstrainedBox(
          // The session stays in sight above the sheet; a tap there closes it.
          constraints: BoxConstraints(
              maxHeight: MediaQuery.sizeOf(context).height * 0.85),
          child: SafeArea(
              child:
                  _PresetKeysSheet(input, saved, translate, sendCtrlAltDel))),
    );

class _PresetKeysSheet extends StatefulWidget {
  const _PresetKeysSheet(
      this.input, this.saved, this.translate, this.sendCtrlAltDel);

  final InputModel input;
  final SavedKeystrokes saved;
  final String Function(String text) translate;
  final VoidCallback? sendCtrlAltDel;

  @override
  State<_PresetKeysSheet> createState() => _PresetKeysSheetState();
}

class _PresetKeysSheetState extends State<_PresetKeysSheet> {
  // Whether the user puts another keystroke together, and its parts so far.
  var _isOther = false;
  var _ctrl = false;
  var _alt = false;
  var _shift = false;
  var _win = false;
  String? _key;

  @override
  Widget build(BuildContext context) => _isOther ? _otherKeystroke() : _rows();

  Widget _rows() {
    Widget row(String label, VoidCallback send, {VoidCallback? delete}) =>
        ListTile(
          leading: const Icon(Icons.keyboard),
          title: Text(label),
          trailing: delete == null
              ? null
              : IconButton(
                  icon: const Icon(Icons.delete_outline_rounded),
                  tooltip: widget.translate('Delete'),
                  onPressed: delete),
          onTap: () {
            Navigator.pop(context);
            send();
          },
        );

    final sendCtrlAltDel = widget.sendCtrlAltDel;
    return ListView(shrinkWrap: true, children: [
      if (sendCtrlAltDel != null) row('Ctrl+Alt+Del', sendCtrlAltDel),
      for (final MapEntry(key: label, value: keystroke)
          in fixedKeystrokes.entries)
        row(label, () => keystroke.send(widget.input)),
      for (final keystroke in widget.saved.all)
        row(keystroke.label, () => keystroke.send(widget.input),
            delete: () => setState(() => widget.saved.remove(keystroke))),
      const Divider(),
      ListTile(
        leading: const Icon(Icons.add),
        title: Text(widget.translate('Other...')),
        onTap: () => setState(() => _isOther = true),
      ),
    ]);
  }

  Widget _otherKeystroke() {
    // Half transparent: the text of a chip is readable on it in both themes.
    final chosen = Theme.of(context).colorScheme.secondary.withOpacity(0.5);
    Widget modifier(String label, bool isOn, void Function(bool on) set) =>
        FilterChip(
            label: Text(label),
            selected: isOn,
            selectedColor: chosen,
            onSelected: (on) => setState(() => set(on)));

    final key = _key;
    final keystroke = key == null
        ? null
        : Keystroke(key, ctrl: _ctrl, alt: _alt, shift: _shift, win: _win);
    return Column(mainAxisSize: MainAxisSize.min, children: [
      ListTile(
        leading: BackButton(onPressed: () => setState(() => _isOther = false)),
        // One line, so that large text leaves room for the keys.
        title: FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(keystroke?.label ?? widget.translate('Other...'))),
      ),
      Flexible(
        child: SingleChildScrollView(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(children: [
            Wrap(spacing: 8, children: [
              modifier('Ctrl', _ctrl, (on) => _ctrl = on),
              modifier('Alt', _alt, (on) => _alt = on),
              modifier('Shift', _shift, (on) => _shift = on),
              modifier('Win', _win, (on) => _win = on),
            ]),
            const Divider(),
            Wrap(spacing: 8, children: [
              for (final MapEntry(key: name, value: label)
                  in presetKeys.entries)
                ChoiceChip(
                    label: Text(label),
                    selected: name == key,
                    selectedColor: chosen,
                    onSelected: (_) => setState(() => _key = name)),
            ]),
          ]),
        ),
      ),
      Padding(
        padding: const EdgeInsets.all(16),
        child: ElevatedButton(
          onPressed: keystroke == null
              ? null
              : () {
                  Navigator.pop(context);
                  keystroke.send(widget.input);
                  widget.saved.add(keystroke);
                },
          child: Text(widget.translate('Send and save')),
        ),
      ),
    ]);
  }
}

/// Some keys of the PC in one line, for the bottom of a session, in the look of the
/// key tools.
class KeysRow extends StatefulWidget {
  /// Creates the row, whose keys go to the PC through [input]. [onHeight] is told the
  /// height that the row takes from the picture.
  const KeysRow(this.input, {super.key, required this.onHeight});

  /// The input of the session.
  final InputModel input;

  /// Gets [height] when the row comes, and 0 when it goes.
  final void Function(double height) onHeight;

  /// The height of the row, in logical pixels. Sensible: 34 to 48. The keys of a
  /// higher row are easier to hit, and the picture of the PC gets smaller.
  static const height = 40.0;

  @override
  State<KeysRow> createState() => _KeysRowState();
}

class _KeysRowState extends State<KeysRow> {
  static const _keys = [
    (Keystroke('VK_ESCAPE'), null),
    (Keystroke('VK_TAB'), null),
    (Keystroke('VK_ENTER'), null),
    (Keystroke('VK_LEFT'), Icons.keyboard_arrow_left),
    (Keystroke('VK_UP'), Icons.keyboard_arrow_up),
    (Keystroke('VK_DOWN'), Icons.keyboard_arrow_down),
    (Keystroke('VK_RIGHT'), Icons.keyboard_arrow_right),
    (Keystroke('VK_C', ctrl: true), null),
  ];

  @override
  void initState() {
    super.initState();
    widget.onHeight(KeysRow.height);
  }

  @override
  void dispose() {
    widget.onHeight(0);
    super.dispose();
  }

  Widget _button(Keystroke keystroke, IconData? icon) => TextButton(
        style: TextButton.styleFrom(
          minimumSize: const Size.square(KeysRow.height),
          padding: const EdgeInsets.symmetric(horizontal: 9.75),
          tapTargetSize: MaterialTapTargetSize.shrinkWrap,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
        ),
        onPressed: () => keystroke.send(widget.input),
        child: icon == null
            ? Text(keystroke.label,
                style: const TextStyle(color: Colors.white, fontSize: 11))
            : Icon(icon,
                size: 14, color: Colors.white, semanticLabel: keystroke.label),
      );

  @override
  Widget build(BuildContext context) => Container(
        height: KeysRow.height,
        color: Colors.black87,
        child: SafeArea(
          top: false,
          bottom: false,
          child: LayoutBuilder(
            builder: (context, constraints) => SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: ConstrainedBox(
                constraints: BoxConstraints(minWidth: constraints.maxWidth),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    for (final (keystroke, icon) in _keys)
                      _button(keystroke, icon)
                  ],
                ),
              ),
            ),
          ),
        ),
      );
}
