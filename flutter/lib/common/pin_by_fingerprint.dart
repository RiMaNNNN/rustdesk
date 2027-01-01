/// The PIN of Windows Hello of a PC behind the fingerprint of the phone.
///
/// The rules for asking for the finger and for typing the PIN when Windows on the PC
/// asks for it, and the dialog that stores the PIN, kept free of platform code so that
/// they can be unit-tested. The PIN itself lies in the vault of the phone, `PinVault.kt`.
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';

/// What Windows on the PC asks for: nothing, the sign-in at its lock screen, or a PIN in
/// its box "Windows Security".
enum WindowsPrompt { none, signIn, security }

/// Returns whether a PIN that is typed now goes into the prompt of this [kind].
///
/// [pinReady] is whether a field for a PIN has the keyboard focus in the box "Windows
/// Security". The PC does not know that of its lock screen, which takes a PIN at any
/// time.
bool takesPin(WindowsPrompt kind, bool pinReady) => switch (kind) {
      WindowsPrompt.none => false,
      WindowsPrompt.signIn => true,
      WindowsPrompt.security => pinReady,
    };

/// Returns what to tell the user when no PIN was stored or read for this [reason], or null
/// when the user stopped it.
String? vaultMessage(String reason) => switch (reason) {
      'cancelled' => null,
      'busy' => 'The phone is busy with a prompt of the PC. Try again.',
      'none_stored' => 'No PIN of this PC is stored. Please store it first under '
          '"PIN for fingerprint...".',
      'key_invalid' => 'The fingerprints of this phone have changed, so all '
          'stored PINs are deleted. Please store the PIN again.',
      _ => 'The fingerprint cannot be used now. Please try again later.',
    };

/// A prompt of the PC. The [number] grows with each prompt that ends, so that the next
/// one is never taken for it.
typedef _Prompt = ({int number, WindowsPrompt kind});

/// Types the PIN of Windows Hello of the PC of a session after the finger of the user.
///
/// The phone asks for the finger by itself, once for each prompt that the PC reports, or
/// when the user wants it. It types only right after the PC has told, on a request that
/// was sent after the finger, that the prompt is still there. The lock screen first gets a
/// click that wakes it, and the PC is asked once more when it is awake. In the box
/// "Windows Security" the PC is asked once more between the PIN and Enter: a box that has
/// taken the PIN at its last digit gets no Enter. A finger that is meant to store a PIN
/// types none: the phone does one of the two at a time. The PIN lives only in the call
/// that types it or stores it.
class PinByFingerprint {
  /// Creates the state from what it needs of its session and of the phone.
  ///
  /// [pcId] and [pcName] give the id and the name of the PC, and [mayType] whether the
  /// session may use its keyboard. [send] sends a request to the PC, as the key and the
  /// value of `sessionSetCommon`. [typeText] types a text there, [pressEnter] presses
  /// Enter, and [sendMouse] sends an event of the mouse, as the text that
  /// `sessionSendMouse` takes. The future of a text or of an event ends when it is on its
  /// way: what has to come after it waits for that. [isMouseSwapped] tells whether the
  /// session swaps the left and the right button of the events that it sends.
  ///
  /// [callPhone] calls a method of the Android side of the app. [getOption] and
  /// [setOption] read and store an option of this phone; an option that is not set reads
  /// as an empty text. [showMessage] shows the user a short text, and [translate] gives a
  /// text in the language of the app.
  PinByFingerprint({
    required String Function() pcId,
    required String Function() pcName,
    required bool Function() mayType,
    required void Function(String key, String value) send,
    required Future<void> Function(String text) typeText,
    required VoidCallback pressEnter,
    required Future<void> Function(String msg) sendMouse,
    required bool Function() isMouseSwapped,
    required Future<Object?> Function(String method, [dynamic arguments])
        callPhone,
    required String Function(String key) getOption,
    required void Function(String key, String value) setOption,
    required void Function(String text) showMessage,
    required String Function(String text) translate,
  })  : _pcId = pcId,
        _pcName = pcName,
        _mayType = mayType,
        _send = send,
        _typeText = typeText,
        _pressEnter = pressEnter,
        _sendMouse = sendMouse,
        _isMouseSwapped = isMouseSwapped,
        _callPhone = callPhone,
        _getOption = getOption,
        _setOption = setOption,
        _showMessage = showMessage,
        _translate = translate;

  final String Function() _pcId;
  final String Function() _pcName;
  final bool Function() _mayType;
  final void Function(String key, String value) _send;
  final Future<void> Function(String text) _typeText;
  final VoidCallback _pressEnter;
  final Future<void> Function(String msg) _sendMouse;
  final bool Function() _isMouseSwapped;
  final Future<Object?> Function(String method, [dynamic arguments]) _callPhone;
  final String Function(String key) _getOption;
  final void Function(String key, String value) _setOption;
  final void Function(String text) _showMessage;
  final String Function(String text) _translate;

  /// How long the phone waits for the answer to a request. Sensible: 4 to 15 seconds.
  /// The PC needs about 1.5 seconds to bring its box to the field for the PIN, and about
  /// 12 when Windows refuses it the keyboard focus. A longer limit waits for that too, and
  /// leaves the user without a word for as long.
  static const _answerLimit = Duration(seconds: 6);

  /// The pause between two steps of the mouse that wake the lock screen. Sensible: 20 to
  /// 100 milliseconds, so that the PC has taken one step before the next one comes. A
  /// longer pause delays the sign-in three times over.
  static const _mousePause = Duration(milliseconds: 50);

  /// The pause between the click that wakes the lock screen and the last look before the
  /// PIN. Sensible: 1000 to 2500 milliseconds. Windows needs that time to slide the
  /// picture of the lock screen away and to show the field: a shorter pause loses the
  /// first digits, a longer one delays the sign-in.
  static const _wakePause = Duration(milliseconds: 1200);

  /// The pause between the PIN and the last look at the box "Windows Security", which
  /// decides on Enter. Sensible: 600 to 2000 milliseconds. Windows can take a PIN of digits
  /// at its last digit, and the pause is the time it needs then to check the PIN and to
  /// close the box. After a shorter one the PC can find the box still open, and Enter would
  /// go to the window behind it. A longer one delays Enter for a PIN that waits for it.
  static const _enterPause = Duration(milliseconds: 800);

  // What the PC reported last.
  _Prompt _prompt = (number: 0, kind: WindowsPrompt.none);
  bool _pinReady = false;

  // The number of the last prompt that the phone began to ask the finger for.
  int? _askedFor;

  // The request that the PC has not answered yet.
  Completer<void>? _request;

  // Whether the phone is between its first look at a prompt and the last key for it, or is
  // storing a PIN. And whether the user waits for a PIN to be typed.
  bool _isBusy = false;
  bool _byHand = false;

  bool _isUsable = false;

  late bool _askByItself = _getOption(kOptionPinAskByItself) != 'N';

  /// The name of the PC.
  String get pcName => _pcName();

  /// Whether the phone asks for the finger as soon as the PC reports a prompt.
  bool get askByItself => _askByItself;

  set askByItself(bool on) {
    _askByItself = on;
    _setOption(kOptionPinAskByItself, on ? 'Y' : 'N');
  }

  /// Whether the vault of the phone can be used, as [checkPhone] found it last.
  bool get isUsable => _isUsable;

  /// Looks whether the vault can be used: on Android 11 or later, with a strong biometric
  /// enrolled.
  Future<void> checkPhone() async {
    try {
      _isUsable = await _callPhone('can_use_pin_vault') == true;
    } on PlatformException {
      // The menu of the session waits for this and has to open all the same.
      _isUsable = false;
    }
  }

  /// Returns whether the vault has a PIN of the PC.
  Future<bool> hasPin() async => await _callPhone('has_pin', _pcId()) == true;

  /// Stores [pin] for the PC after the finger, in the place of an older one. A prompt that
  /// the PC reports meanwhile waits for the end of it.
  ///
  /// Returns null when it is stored, otherwise the reason for [vaultMessage]. That is
  /// `busy`, without a question for the finger, while a prompt of the PC is under way.
  Future<String?> store(String pin) async {
    if (_isBusy) return 'busy';
    _isBusy = true;
    final before = _prompt;
    try {
      await _callPhone('store_pin',
          {..._question('Store the PIN of Windows Hello'), 'pin': pin});
      return null;
    } on PlatformException catch (e) {
      return e.code;
    } finally {
      _release(before);
    }
  }

  /// Deletes the PIN of the PC.
  Future<void> forget() => _callPhone('forget_pin', _pcId());

  /// Takes what the PC reports about the prompts of Windows from the event [evt] of the
  /// session, and asks for the finger when that shall happen by itself.
  void onReport(Map<String, dynamic> evt) {
    final kind = switch (evt['kind']) {
      'sign_in' => WindowsPrompt.signIn,
      'security' => WindowsPrompt.security,
      _ => WindowsPrompt.none,
    };
    if (kind == WindowsPrompt.none) return clear();
    _prompt = (number: _prompt.number, kind: kind);
    _pinReady = evt['pin_ready'];
    if (evt['answer']) _closeRequest();
    _offer();
  }

  /// Ends the prompt: it has gone from the PC, or the connection that told it has ended. A
  /// finger that comes later types nothing.
  void clear() {
    _prompt = (number: _prompt.number + 1, kind: WindowsPrompt.none);
    _pinReady = false;
    _closeRequest();
  }

  /// Asks for the finger and types the PIN when the PC shows a prompt, as the user wants.
  /// When nothing is typed, a message says why.
  Future<void> typePin() {
    _byHand = true;
    return _start();
  }

  void _offer() {
    if (_askByItself &&
        _prompt.kind != WindowsPrompt.none &&
        _prompt.number != _askedFor) {
      _start();
    }
  }

  Future<void> _start() async {
    if (_isBusy) return;
    _isBusy = true;
    final before = _prompt;
    try {
      final message = await _askAndType();
      if (message != null) _showMessage(_translate(message));
    } finally {
      _release(before);
    }
  }

  /// Ends what kept the phone busy, and takes up a prompt that has come in the meantime.
  /// [before] is the prompt at the time when it began.
  void _release(_Prompt before) {
    _isBusy = false;
    _byHand = false;
    if (_prompt != before) _offer();
  }

  /// Goes from the prompt of the PC to the typed PIN. Returns what to tell the user when
  /// it stops before, or null when there is nothing to tell. What stops it before the
  /// finger is told only to a user who waits for it.
  Future<String?> _askAndType() async {
    final isStored = await hasPin();
    final prompt = _prompt;
    if (prompt.kind == WindowsPrompt.none) {
      return _byHand ? 'The PC shows no sign-in prompt of Windows.' : null;
    }
    if (!isStored) return _byHand ? vaultMessage('none_stored') : null;
    if (!_mayType()) return null;

    _askedFor = prompt.number;
    if (!takesPin(prompt.kind, _pinReady)) {
      final hindrance = await _findHindrance(prompt);
      if (hindrance != null) return _byHand ? hindrance : null;
    }

    final String pin;
    try {
      pin = await _callPhone(
          'read_pin', _question('Type the PIN of Windows Hello')) as String;
    } on PlatformException catch (e) {
      return vaultMessage(e.code);
    }

    var hindrance = await _findHindrance(prompt);
    if (hindrance != null) return hindrance;
    if (prompt.kind == WindowsPrompt.signIn) {
      await _wake();
      await Future.delayed(_wakePause);
      // Someone at the PC can have unlocked it in the meantime.
      hindrance = await _findHindrance(prompt);
      if (hindrance != null) return hindrance;
      // Enter follows at once: Windows can take a PIN of digits at its last digit, and a
      // late Enter would go to the desktop, which comes about a second after that.
      await _typeText(pin);
      _pressEnter();
      return null;
    }
    await _typeText(pin);
    await Future.delayed(_enterPause);
    // A box that is gone now has most likely taken the PIN by itself, so nothing is told.
    // One without its field is left alone: the request would have the PC open the field
    // again, while Windows may still be checking the PIN.
    if (_pinReady && await _findHindrance(prompt) == null) _pressEnter();
    return null;
  }

  /// Wakes the lock screen with a left click in the corner of the screen, step by step as
  /// the app does before it types a password of the system (`activate_os` in
  /// `src/client.rs`).
  Future<void> _wake() async {
    // What the session swaps on the way has to arrive as the left button.
    final button = _isMouseSwapped() ? 'right' : 'left';
    final down = jsonEncode({'type': 'down', 'buttons': button});
    final up = jsonEncode({'type': 'up', 'buttons': button});
    // The button may still be held down from before.
    await _sendMouse(up);
    for (final place in ['0', '3']) {
      await Future.delayed(_mousePause);
      await _sendMouse(jsonEncode({'x': place, 'y': place}));
    }
    await Future.delayed(_mousePause);
    await _sendMouse(down);
    await _sendMouse(up);
  }

  /// Has the PC bring its box to the field for the PIN and report how it stands then.
  ///
  /// Returns null when the PIN can be typed into [prompt], otherwise the text that says
  /// why not.
  Future<String?> _findHindrance(_Prompt prompt) async {
    // The answers carry no number, so the one to an older request comes first.
    await _isAnswered();
    if (_prompt == prompt) {
      _request = Completer();
      _send('sign-in-pin', '');
      if (!await _isAnswered()) {
        return 'The PC did not answer. Nothing was typed.';
      }
    }
    if (_prompt != prompt) {
      return 'The prompt of Windows has gone. Nothing was typed.';
    }
    return takesPin(prompt.kind, _pinReady)
        ? null
        : 'The PC shows no field for the PIN. Nothing was typed.';
  }

  /// Waits for the answer to the open request. Returns false when it does not come in
  /// time; it can still come then.
  Future<bool> _isAnswered() async {
    final request = _request;
    return request == null ||
        await request.future
            .then((_) => true)
            .timeout(_answerLimit, onTimeout: () => false);
  }

  void _closeRequest() {
    _request?.complete();
    _request = null;
  }

  /// The texts of the fingerprint prompt with this [title], for the PIN of the PC.
  Map<String, String> _question(String title) => {
        'id': _pcId(),
        'title': _translate(title),
        'text': _pcName(),
        'cancel': _translate('Cancel'),
      };
}

/// Opens the dialog that stores the PIN of the PC or deletes it, and that has the switch
/// for asking by itself.
///
/// [dialogs] shows the dialog, [pin] is what it shows and changes, and [translate] gives a
/// text in the language of the app. [enableKeyboard] lets the soft keyboard of the phone
/// come up, which a session keeps away. Returns when the dialog is closed.
Future<void> showPinDialog(OverlayDialogManager dialogs, PinByFingerprint pin,
        String Function(String text) translate,
        {required VoidCallback enableKeyboard}) =>
    dialogs.show<void>(
        (setState, close, context) => CustomAlertDialog(
              title: Row(children: [
                const Icon(Icons.fingerprint, color: MyTheme.accent),
                const SizedBox(width: 10),
                Flexible(child: Text(translate('PIN for fingerprint'))),
              ]),
              content: _PinForm(pin, translate, enableKeyboard),
              actions: [
                TextButton(onPressed: close, child: Text(translate('Close')))
              ],
              onCancel: close,
            ),
        backDismiss: true);

class _PinForm extends StatefulWidget {
  const _PinForm(this.pin, this.translate, this.enableKeyboard);

  final PinByFingerprint pin;
  final String Function(String text) translate;
  final VoidCallback enableKeyboard;

  @override
  State<_PinForm> createState() => _PinFormState();
}

class _PinFormState extends State<_PinForm> {
  final _typed = TextEditingController();
  bool _isHidden = true;

  // Whether a PIN is stored, null until the vault has said so, and what came of the last
  // try to store one.
  bool? _isStored;
  String? _outcome;

  @override
  void initState() {
    super.initState();
    _show(null);
  }

  @override
  void dispose() {
    _typed.dispose();
    super.dispose();
  }

  Future<void> _show(String? outcome) async {
    final isStored = await widget.pin.hasPin();
    if (!mounted) return;
    setState(() {
      _isStored = isStored;
      _outcome = outcome;
    });
  }

  Future<void> _store() async {
    final reason = await widget.pin.store(_typed.text);
    if (!mounted) return;
    if (reason == null) _typed.clear();
    await _show(reason == null ? 'The PIN is stored.' : vaultMessage(reason));
  }

  Future<void> _forget() async {
    await widget.pin.forget();
    await _show(null);
  }

  @override
  Widget build(BuildContext context) {
    final translate = widget.translate;
    final state = switch (_isStored) {
      null => '',
      true => 'A PIN of this PC is stored.',
      false => 'No PIN of this PC is stored.',
    };
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(widget.pin.pcName,
            style: const TextStyle(fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Text([
          translate('The PIN is stored on this phone, encrypted, and only your '
              'fingerprint opens it.'),
          translate('Store only the PIN of Windows Hello here, never the '
              'password of an account.'),
        ].join(' ')),
        const SizedBox(height: 16),
        Text(translate(_outcome ?? state),
            style: const TextStyle(color: MyTheme.accent)),
        const SizedBox(height: 16),
        Listener(
          onPointerDown: (_) => widget.enableKeyboard(),
          child: TextField(
            controller: _typed,
            obscureText: _isHidden,
            // The keyboard must not learn the PIN, nor the password manager keep it.
            enableIMEPersonalizedLearning: false,
            enableSuggestions: false,
            autocorrect: false,
            autofillHints: null,
            decoration: InputDecoration(
              labelText: translate('PIN'),
              suffixIcon: IconButton(
                icon: Icon(_isHidden ? Icons.visibility_off : Icons.visibility),
                tooltip: translate(_isHidden ? 'Show the PIN' : 'Hide the PIN'),
                onPressed: () => setState(() => _isHidden = !_isHidden),
              ),
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (typed) => typed.isEmpty ? null : _store(),
          ),
        ),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          ElevatedButton(
              onPressed: _typed.text.isEmpty ? null : _store,
              child: Text(translate('Store'))),
          if (_isStored == true)
            TextButton(onPressed: _forget, child: Text(translate('Forget'))),
        ]),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(translate('Ask by itself when the PC asks')),
          value: widget.pin.askByItself,
          onChanged: (on) => setState(() => widget.pin.askByItself = on),
        ),
      ],
    );
  }
}
