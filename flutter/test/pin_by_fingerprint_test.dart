import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/pin_by_fingerprint.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_hbb/models/model.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:uuid/uuid.dart';

/// A phone with its vault and its user, and the PC "Office" at the other end.
class _Phone {
  /// What the phone did, in this order: a request to the PC, a question for the
  /// finger, something typed or a message.
  final log = <String>[];

  /// The stored PINs by the id of their PC.
  final pins = {'123': '4711'};
  final options = <String, String>{};
  bool mayType = true;

  /// Whether the session swaps the left and the right button of the mouse.
  bool isMouseSwapped = false;

  /// Whether a finger can be asked for, null when the phone cannot say.
  bool? hasSensor = true;

  /// What every call to the phone throws, null while they work.
  Object? fault;

  /// The finger that the phone waits for, and the texts that it asks with.
  late Completer<void> finger;
  late Map<String, String> asked;

  late final PinByFingerprint pin = PinByFingerprint(
      pcId: () => '123',
      pcName: () => 'Office',
      mayType: () => mayType,
      send: (key, value) => log.add('request $key$value'),
      typeText: (text) => _send('text $text'),
      pressEnter: () => log.add('enter'),
      sendMouse: (msg) => _send('mouse $msg'),
      isMouseSwapped: () => isMouseSwapped,
      callPhone: _vault,
      getOption: (key) => options[key] ?? '',
      setOption: (key, value) => options[key] = value,
      showMessage: log.add,
      translate: (text) => text);

  /// How long it takes to send something, null for no time at all.
  Duration? sendTime;
  bool _isSending = false;

  /// Sends [what] to the PC. The app carries such calls out side by side, so it is
  /// on its way only at the end of the call, and the next one has to wait for that.
  Future<void> _send(String what) async {
    if (_isSending) log.add('too soon');
    _isSending = true;
    final time = sendTime;
    await (time == null ? null : Future.delayed(time));
    log.add(what);
    _isSending = false;
  }

  Future<Object?> _vault(String method, [dynamic arguments]) async {
    if (fault != null) throw fault!;
    switch (method) {
      case 'can_use_pin_vault':
        return hasSensor ?? (throw PlatformException(code: 'error'));
      case 'has_pin':
        return pins.containsKey(arguments);
      case 'forget_pin':
        pins.remove(arguments);
        return true;
    }
    log.add('finger');
    asked = arguments;
    finger = Completer<void>();
    await finger.future;
    if (method == 'store_pin') pins[asked['id']!] = asked['pin']!;
    return method == 'store_pin' ? true : pins[asked['id']];
  }

  /// The vault ends the question for the finger with this [reason].
  void refuse(String reason) =>
      finger.completeError(PlatformException(code: reason));

  /// The PC reports a prompt of this [kind].
  void report(String kind, {bool ready = false, bool answer = false}) =>
      pin.onReport({
        'name': 'sign_in_prompt',
        'kind': kind,
        'pin_ready': ready,
        'answer': answer
      });
}

const _request = 'request sign-in-pin';
const _noPrompt = 'The PC shows no sign-in prompt of Windows.';
const _noAnswer = 'The PC did not answer. Nothing was typed.';
const _noField = 'The PC shows no field for the PIN. Nothing was typed.';
const _gone = 'The prompt of Windows has gone. Nothing was typed.';
const _nonePinned =
    'No PIN of this PC is stored. Please store it first under "PIN for '
    'fingerprint...".';
const _keyInvalid =
    'The fingerprints of this phone have changed, so all stored PINs are '
    'deleted. Please store the PIN again.';
const _notNow = 'The fingerprint cannot be used now. Please try again later.';
const _busy = 'The phone is busy with a prompt of the PC. Try again.';

/// What wakes the sign-in screen: the left button up, the pointer to the corner
/// and a little beside it, then a left click.
const _wake = [
  'mouse {"type":"up","buttons":"left"}',
  'mouse {"x":"0","y":"0"}',
  'mouse {"x":"3","y":"3"}',
  'mouse {"type":"down","buttons":"left"}',
  'mouse {"type":"up","buttons":"left"}',
];

const _justInTime = Duration(milliseconds: 5900);
const _tooLate = Duration(milliseconds: 200);

void main() {
  late _Phone phone;
  setUp(() => phone = _Phone());

  /// What the phone did since the last look.
  List<String> news() {
    final news = [...phone.log];
    phone.log.clear();
    return news;
  }

  /// The box has its field at the look after the finger. It gets the PIN, and the
  /// phone asks the PC again after a pause.
  Future<void> typeIntoBox(WidgetTester tester) async {
    phone.report('security', ready: true, answer: true);
    await tester.pump(const Duration(seconds: 1));
    expect(news(), ['text 4711', _request]);
  }

  test('a PIN reaches the sign-in screen, and the box only with its field', () {
    expect(takesPin(WindowsPrompt.none, false), isFalse);
    expect(takesPin(WindowsPrompt.signIn, false), isTrue);
    expect(takesPin(WindowsPrompt.security, false), isFalse);
    expect(takesPin(WindowsPrompt.security, true), isTrue);
  });

  test('there is a text for each reason but a cancel', () {
    expect(vaultMessage('cancelled'), isNull);
    expect(vaultMessage('none_stored'), _nonePinned);
    expect(vaultMessage('key_invalid'), _keyInvalid);
    expect(vaultMessage('not_available'), _notNow);
    expect(vaultMessage('busy'), _busy);
  });

  group('by itself the phone', () {
    testWidgets('asks for the finger at once at the sign-in screen',
        (tester) async {
      phone.report('sign_in');
      await tester.pump();
      expect(news(), ['finger']);
      expect(phone.asked, {
        'id': '123',
        'title': 'Type the PIN of Windows Hello',
        'text': 'Office',
        'cancel': 'Cancel',
      });
    });

    testWidgets('asks at once when the box has its field for the PIN',
        (tester) async {
      phone.report('security', ready: true);
      await tester.pump();
      expect(news(), ['finger']);
    });

    testWidgets('has the box brought to its field first', (tester) async {
      phone.report('security');
      await tester.pump();
      expect(news(), [_request]);

      // Only the answer counts.
      phone.report('security', ready: true);
      await tester.pump();
      expect(news(), isEmpty);
      phone.report('security', ready: true, answer: true);
      await tester.pump();
      expect(news(), ['finger']);
    });

    testWidgets('stays quiet about a box without a field for a PIN',
        (tester) async {
      phone.report('security');
      await tester.pump();
      phone.report('security', answer: true);
      await tester.pump();
      expect(news(), [_request]);
    });

    testWidgets('waits 6 seconds for the answer, and not longer',
        (tester) async {
      phone.report('security');
      await tester.pump(_justInTime);
      phone.report('security', ready: true, answer: true);
      await tester.pump();
      expect(news(), [_request, 'finger']);
      phone.refuse('cancelled');
      phone.report('none');

      phone.report('security');
      await tester.pump(_justInTime);
      await tester.pump(_tooLate);
      phone.report('security', ready: true, answer: true);
      await tester.pump();
      expect(news(), [_request]);
    });

    testWidgets('asks once for each prompt', (tester) async {
      for (final end in <VoidCallback>[
        () => phone.refuse('cancelled'),
        () => phone.refuse('not_available'),
        () => phone.finger.complete(),
      ]) {
        phone.report('sign_in');
        await tester.pump();
        expect(news(), ['finger']);
        end();
        // After a finger the phone looks twice, with the wake in between.
        for (var look = 0; look < 2; look++) {
          await tester.pump(const Duration(seconds: 2));
          phone.report('sign_in', answer: true);
        }
        await tester.pump();
        news();

        phone.report('sign_in');
        phone.report('security', ready: true);
        phone.report('security');
        await tester.pump();
        expect(news(), isEmpty);
        phone.report('none');
      }

      // A box that did not come to its field.
      phone.report('security');
      await tester.pump();
      phone.report('security', answer: true);
      await tester.pump();
      expect(news(), [_request]);
      phone.report('security', ready: true);
      await tester.pump();
      expect(news(), isEmpty);
    });

    testWidgets('asks for a prompt that came during the last question',
        (tester) async {
      phone.report('sign_in');
      await tester.pump();
      phone.report('none');
      phone.report('security', ready: true);
      await tester.pump();
      expect(news(), ['finger']);
      phone.refuse('cancelled');
      await tester.pump();
      expect(news(), ['finger']);
    });

    testWidgets('takes up another box that opened during its request',
        (tester) async {
      phone.report('security');
      await tester.pump();
      expect(news(), [_request]);

      // The PC tells the end of the first box, then the other one, then it answers.
      phone.report('none');
      phone.report('security');
      phone.report('security', answer: true);
      await tester.pump();
      expect(news(), [_request]);
      phone.report('security', ready: true);
      phone.report('security', ready: true, answer: true);
      await tester.pump();
      expect(news(), ['finger']);
    });

    testWidgets('does nothing without a PIN of the PC', (tester) async {
      phone.pins.clear();
      phone.pins['456'] = '4711';
      phone.report('security');
      await tester.pump();
      expect(news(), isEmpty);

      // It is stored while the PC still shows the prompt.
      phone.pins['123'] = '4711';
      phone.report('security', ready: true);
      await tester.pump();
      expect(news(), ['finger']);
    });

    testWidgets('does nothing when the option is off', (tester) async {
      phone.options[kOptionPinAskByItself] = 'N';
      expect(phone.pin.askByItself, isFalse);
      phone.report('sign_in');
      await tester.pump();
      expect(news(), isEmpty);

      phone.pin.askByItself = true;
      expect(phone.pin.askByItself, isTrue);
      expect(phone.options, {'pin-ask-by-itself': 'Y'});
      phone.report('sign_in');
      await tester.pump();
      expect(news(), ['finger']);

      phone.pin.askByItself = false;
      expect(phone.options, {'pin-ask-by-itself': 'N'});
    });

    testWidgets('does nothing in a session that may not use the keyboard',
        (tester) async {
      phone.mayType = false;
      phone.report('sign_in');
      phone.report('security');
      await tester.pump();
      expect(news(), isEmpty);
    });
  });

  group('after the finger', () {
    /// The PC shows this prompt, and the user gives the finger for it.
    Future<void> giveFinger(WidgetTester tester, String kind,
        {bool ready = false}) async {
      phone.report(kind, ready: ready);
      await tester.pump();
      phone.finger.complete();
      await tester.pump();
      expect(news(), ['finger', _request]);
    }

    testWidgets('the box gets the PIN, and Enter after a pause and another look',
        (tester) async {
      await giveFinger(tester, 'security', ready: true);

      // A report that is no answer may be older than the request.
      phone.report('security', ready: true);
      await tester.pump();
      expect(news(), isEmpty);
      phone.report('security', ready: true, answer: true);
      await tester.pump(const Duration(milliseconds: 700));
      expect(news(), ['text 4711']);
      await tester.pump(const Duration(milliseconds: 200));
      expect(news(), [_request]);

      // The same goes for the request after the PIN.
      phone.report('security', ready: true);
      await tester.pump(const Duration(seconds: 2));
      expect(news(), isEmpty);
      phone.report('security', ready: true, answer: true);
      await tester.pump();
      expect(news(), ['enter']);
    });

    testWidgets('the PC is asked again only when the PIN is on its way',
        (tester) async {
      phone.sendTime = const Duration(seconds: 1);
      await giveFinger(tester, 'security', ready: true);
      phone.report('security', ready: true, answer: true);
      await tester.pump(const Duration(milliseconds: 1700));
      expect(news(), ['text 4711']);
      await tester.pump(const Duration(milliseconds: 200));
      expect(news(), [_request]);
      phone.report('security', ready: true, answer: true);
      await tester.pump();
      expect(news(), ['enter']);
    });

    for (final (what, answer) in <(String, void Function(_Phone))>[
      ('has gone', (phone) => phone.report('none', answer: true)),
      ('has no field', (phone) => phone.report('security', answer: true)),
      (
        'is another one',
        (phone) => phone
          ..report('none')
          ..report('security', ready: true)
          ..report('security', ready: true, answer: true)
      ),
      (
        'is that of the sign-in screen',
        (phone) => phone.report('sign_in', answer: true)
      ),
      ('is not told', (phone) {}),
    ]) {
      testWidgets(
          'Enter stays out, without a word, when the prompt at that look $what',
          (tester) async {
        phone.pin.askByItself = false;
        phone.report('security', ready: true);
        phone.pin.typePin();
        await tester.pump();
        phone.finger.complete();
        await tester.pump();
        expect(news(), ['finger', _request]);
        await typeIntoBox(tester);
        answer(phone);
        await tester.pump(const Duration(seconds: 7));
        expect(news(), isEmpty);

        // What the PC tells later changes nothing.
        phone.report('security', ready: true, answer: true);
        await tester.pump(const Duration(seconds: 2));
        expect(news(), isEmpty);
      });
    }

    /// The PC shows its sign-in screen at the look after the finger. The phone
    /// wakes the screen, and looks again after a pause.
    Future<void> wakeScreen(WidgetTester tester) async {
      phone.report('sign_in', answer: true);
      await tester.pump(const Duration(milliseconds: 1400));
      expect(news(), [..._wake, _request]);
    }

    testWidgets(
        'the sign-in screen wakes up first, and gets the PIN and Enter at once '
        'after another look', (tester) async {
      await giveFinger(tester, 'sign_in');
      phone.report('sign_in', answer: true);
      await tester.pump();
      expect(news(), [_wake[0]]);
      for (final events in [
        [_wake[1]],
        [_wake[2]],
        [_wake[3], _wake[4]],
      ]) {
        await tester.pump(const Duration(milliseconds: 40));
        expect(news(), isEmpty);
        await tester.pump(const Duration(milliseconds: 10));
        expect(news(), events);
      }

      // The pause begins with the click.
      await tester.pump(const Duration(milliseconds: 1100));
      expect(news(), isEmpty);
      await tester.pump(const Duration(milliseconds: 200));
      expect(news(), [_request]);

      // A report that is no answer may be older than the request.
      phone.report('sign_in');
      await tester.pump(const Duration(seconds: 2));
      expect(news(), isEmpty);
      phone.report('sign_in', answer: true);
      await tester.pump();
      expect(news(), ['text 4711', 'enter']);
    });

    testWidgets(
        'each event that wakes it waits for the one before, and the pause for '
        'the last one', (tester) async {
      phone.sendTime = const Duration(milliseconds: 200);
      await giveFinger(tester, 'sign_in');
      phone.report('sign_in', answer: true);
      await tester.pump(const Duration(milliseconds: 1200));
      expect(news(), _wake);

      // The last one has ended 50 milliseconds ago.
      await tester.pump(const Duration(milliseconds: 1100));
      expect(news(), isEmpty);
      await tester.pump(const Duration(milliseconds: 100));
      expect(news(), [_request]);
      phone.report('none', answer: true);
      await tester.pump(const Duration(seconds: 2));
      expect(news(), [_gone]);
    });

    testWidgets('a session that swaps the buttons wakes it with a left click too',
        (tester) async {
      phone.isMouseSwapped = true;
      await giveFinger(tester, 'sign_in');
      phone.report('sign_in', answer: true);
      await tester.pump(const Duration(milliseconds: 200));
      // The session turns these into the left button on the way.
      expect(news(), [for (final e in _wake) e.replaceFirst('left', 'right')]);
      phone.report('none');
      await tester.pump(const Duration(seconds: 2));
      expect(news(), [_gone]);
    });

    testWidgets('a sign-in screen that has gone is not woken', (tester) async {
      // It has gone while the phone asked for the finger.
      phone.report('sign_in');
      await tester.pump();
      phone.report('none');
      phone.finger.complete();
      await tester.pump(const Duration(seconds: 2));
      expect(news(), ['finger', _gone]);

      // It has gone at the look after the finger.
      await giveFinger(tester, 'sign_in');
      phone.report('none', answer: true);
      await tester.pump(const Duration(seconds: 2));
      expect(news(), [_gone]);
    });

    testWidgets('the box gets the PIN and Enter, and nothing of the mouse',
        (tester) async {
      await giveFinger(tester, 'security', ready: true);
      await typeIntoBox(tester);
      phone.report('security', ready: true, answer: true);
      await tester.pump(const Duration(seconds: 2));
      expect(news(), ['enter']);
    });

    for (final (what, change, messages)
        in <(String, void Function(_Phone), List<String>)>[
      ('goes', (phone) => phone.report('none'), [_gone]),
      (
        'gives way to another one',
        (phone) => phone
          ..report('none')
          ..report('sign_in'),
        // The other one has its own question.
        [_gone, 'finger']
      ),
    ]) {
      testWidgets(
          'nothing is typed when the sign-in screen $what while it wakes up',
          (tester) async {
        await giveFinger(tester, 'sign_in');
        phone.report('sign_in', answer: true);
        await tester.pump(const Duration(milliseconds: 1100));
        expect(news(), _wake);
        change(phone);
        await tester.pump(const Duration(seconds: 2));
        expect(news(), messages);
      });
    }

    testWidgets('nothing is typed when the sign-in screen has gone at that look',
        (tester) async {
      await giveFinger(tester, 'sign_in');
      await wakeScreen(tester);
      phone.report('none', answer: true);
      await tester.pump(const Duration(seconds: 2));
      expect(news(), [_gone]);
    });

    for (final (what, change) in <(String, void Function(_Phone))>[
      ('has gone', (phone) => phone.report('none')),
      ('has lost its field', (phone) => phone.report('security')),
      (
        'is another one',
        (phone) => phone
          ..report('none')
          ..report('security', ready: true)
      ),
      ('is that of the sign-in screen', (phone) => phone.report('sign_in')),
    ]) {
      testWidgets('Enter stays out when the prompt $what', (tester) async {
        phone.pin.askByItself = false;
        phone.report('security', ready: true);
        phone.pin.typePin();
        await tester.pump();
        phone.finger.complete();
        await tester.pump();
        phone.report('security', ready: true, answer: true);
        await tester.pump();
        expect(news(), ['finger', _request, 'text 4711']);
        change(phone);
        await tester.pump(const Duration(seconds: 2));
        expect(news(), isEmpty);
      });
    }

    testWidgets('nothing is typed when the fresh report shows no such prompt',
        (tester) async {
      for (final (kind, ready, message) in [
        ('none', false, _gone),
        ('sign_in', false, _gone),
        ('security', false, _noField),
      ]) {
        await giveFinger(tester, 'security', ready: true);
        phone.report(kind, ready: ready, answer: true);
        await tester.pump(const Duration(seconds: 2));
        expect(news(), [message], reason: kind);
        phone.report('none');
      }

      await giveFinger(tester, 'sign_in');
      phone.report('security', ready: true, answer: true);
      await tester.pump(const Duration(seconds: 2));
      expect(news(), [_gone]);
    });

    testWidgets('a prompt that came in the place of the first gets nothing',
        (tester) async {
      phone.report('security', ready: true);
      await tester.pump();
      phone.report('none');
      phone.report('security', ready: true);
      await tester.pump();
      expect(news(), ['finger']);

      // The finger was for the prompt that has gone. The new one has its own
      // question.
      phone.finger.complete();
      await tester.pump();
      expect(news(), [_gone, 'finger']);
    });

    testWidgets('nothing is typed without an answer', (tester) async {
      await giveFinger(tester, 'sign_in');
      await tester.pump(_justInTime);
      expect(news(), isEmpty);
      await tester.pump(_tooLate);
      expect(news(), [_noAnswer]);

      phone.report('sign_in', answer: true);
      await tester.pump(const Duration(seconds: 2));
      expect(news(), isEmpty);
    });

    testWidgets('nothing is typed without an answer after the wake',
        (tester) async {
      await giveFinger(tester, 'sign_in');
      await wakeScreen(tester);
      await tester.pump(const Duration(seconds: 7));
      expect(news(), [_noAnswer]);

      phone.report('sign_in', answer: true);
      await tester.pump(const Duration(seconds: 2));
      expect(news(), isEmpty);
    });

    testWidgets('a late answer does not count for the next request',
        (tester) async {
      await giveFinger(tester, 'security', ready: true);
      await tester.pump(const Duration(seconds: 7));
      expect(news(), [_noAnswer]);

      // The user starts again, and the answer to the first request is still to
      // come. What it says may be old.
      phone.pin.typePin();
      await tester.pump();
      phone.finger.complete();
      await tester.pump();
      expect(news(), ['finger']);
      phone.report('security', ready: true, answer: true);
      await tester.pump();
      expect(news(), [_request]);
      await typeIntoBox(tester);
      phone.report('security', ready: true, answer: true);
      await tester.pump();
      expect(news(), ['enter']);
    });

    testWidgets('an answer that never comes does not stop the next try',
        (tester) async {
      await giveFinger(tester, 'sign_in');
      await tester.pump(const Duration(seconds: 7));
      expect(news(), [_noAnswer]);

      phone.pin.typePin();
      await tester.pump();
      phone.finger.complete();
      await tester.pump(const Duration(seconds: 7));
      expect(news(), ['finger', _request]);
      await wakeScreen(tester);
      phone.report('sign_in', answer: true);
      await tester.pump();
      expect(news(), ['text 4711', 'enter']);
    });

    testWidgets('a finger that did not come ends it, with a word why',
        (tester) async {
      for (final (reason, messages) in [
        ('cancelled', <String>[]),
        ('key_invalid', [_keyInvalid]),
        ('not_available', [_notNow]),
      ]) {
        phone.report('security', ready: true);
        await tester.pump();
        phone.refuse(reason);
        await tester.pump(const Duration(seconds: 7));
        expect(news(), ['finger', ...messages], reason: reason);
        phone.report('none');
      }
    });

    testWidgets('the end of the session stops everything', (tester) async {
      // While the phone asks for the finger.
      phone.report('sign_in');
      await tester.pump();
      phone.pin.clear();
      phone.finger.complete();
      await tester.pump(const Duration(seconds: 7));
      expect(news(), ['finger', _gone]);

      // While it waits for the PC.
      await giveFinger(tester, 'sign_in');
      phone.pin.clear();
      await tester.pump();
      expect(news(), [_gone]);

      // While the sign-in screen wakes up.
      await giveFinger(tester, 'sign_in');
      phone.report('sign_in', answer: true);
      await tester.pump();
      phone.pin.clear();
      await tester.pump(const Duration(seconds: 2));
      expect(news(), [..._wake, _gone]);

      // Before Enter.
      await giveFinger(tester, 'security', ready: true);
      phone.report('security', ready: true, answer: true);
      await tester.pump();
      phone.pin.clear();
      await tester.pump(const Duration(seconds: 2));
      expect(news(), ['text 4711']);

      // While it waits for the PC before Enter.
      await giveFinger(tester, 'security', ready: true);
      await typeIntoBox(tester);
      phone.pin.clear();
      await tester.pump(const Duration(seconds: 2));
      expect(news(), isEmpty);

      // The next session starts afresh.
      phone.report('security', ready: true);
      await tester.pump();
      expect(news(), ['finger']);
    });
  });

  group('by hand the phone', () {
    setUp(() => phone.pin.askByItself = false);

    testWidgets('asks for no finger when the PC shows no prompt',
        (tester) async {
      // As with a PC that reports nothing.
      phone.pin.typePin();
      await tester.pump();
      expect(news(), [_noPrompt]);

      phone.report('sign_in');
      phone.report('none');
      phone.pin.typePin();
      await tester.pump();
      expect(news(), [_noPrompt]);
    });

    testWidgets('does the same as by itself, as often as the user wants',
        (tester) async {
      phone.report('security');
      for (var time = 0; time < 2; time++) {
        phone.pin.typePin();
        await tester.pump();
        expect(news(), [_request]);
        phone.report('security', ready: true, answer: true);
        await tester.pump();
        expect(news(), ['finger']);
        phone.finger.complete();
        await tester.pump();
        expect(news(), [_request]);
        await typeIntoBox(tester);
        phone.report('security', ready: true, answer: true);
        await tester.pump();
        expect(news(), ['enter']);
        phone.report('security');
      }
    });

    testWidgets('does not ask again by itself for a prompt it was used on',
        (tester) async {
      phone.report('sign_in');
      phone.pin.typePin();
      await tester.pump();
      phone.refuse('cancelled');
      phone.pin.askByItself = true;
      phone.report('sign_in');
      await tester.pump();
      expect(news(), ['finger']);
    });

    testWidgets('says that no PIN is stored', (tester) async {
      phone.pins.clear();
      phone.report('security');
      phone.pin.typePin();
      await tester.pump();
      expect(news(), [_nonePinned]);
    });

    testWidgets('says what the PC lacks', (tester) async {
      phone.report('security');
      phone.pin.typePin();
      await tester.pump();
      phone.report('security', answer: true);
      await tester.pump();
      expect(news(), [_request, _noField]);

      phone.pin.typePin();
      await tester.pump();
      phone.report('none', answer: true);
      await tester.pump();
      expect(news(), [_request, _gone]);

      phone.report('security');
      phone.pin.typePin();
      await tester.pump(const Duration(seconds: 7));
      expect(news(), [_request, _noAnswer]);
    });

    testWidgets('joins a question that is under way', (tester) async {
      phone.pin.askByItself = true;
      phone.report('security');
      await tester.pump();
      phone.pin.typePin();
      await tester.pump();
      expect(news(), [_request]);
      phone.report('security', answer: true);
      await tester.pump();
      expect(news(), [_noField]);

      // By itself it is quiet again.
      phone.report('none');
      phone.report('security');
      await tester.pump();
      phone.report('security', answer: true);
      await tester.pump();
      expect(news(), [_request]);
    });
  });

  group('the phone asks for one finger at a time', () {
    /// What came of the last try to store a PIN: null when it is stored.
    String? outcome;

    Future<void> store(WidgetTester tester) async {
      outcome = 'nothing yet';
      unawaited(phone.pin.store('0000').then((reason) => outcome = reason));
      await tester.pump();
    }

    testWidgets('a prompt waits for the end of the finger that stores a PIN',
        (tester) async {
      for (final (end, reason) in <(VoidCallback, String?)>[
        (() => phone.finger.complete(), null),
        (() => phone.refuse('cancelled'), 'cancelled'),
      ]) {
        await store(tester);
        expect(news(), ['finger']);
        phone.report('sign_in');
        await tester.pump();
        expect(news(), isEmpty, reason: '$reason');
        expect(phone.asked['title'], 'Store the PIN of Windows Hello');

        end();
        await tester.pump();
        expect(outcome, reason);
        expect(news(), ['finger'], reason: '$reason');
        expect(phone.asked['title'], 'Type the PIN of Windows Hello');
        phone.refuse('cancelled');
        await tester.pump();
        phone.report('none');
      }
      expect(phone.pins, {'123': '0000'});
    });

    testWidgets('only a prompt that came in the meantime is taken up then',
        (tester) async {
      phone.pins.clear();
      phone.report('security', ready: true);
      await tester.pump();
      await store(tester);
      phone.finger.complete();
      await tester.pump();
      expect(news(), ['finger'], reason: 'it was there before');

      await store(tester);
      phone.report('none');
      phone.report('sign_in');
      phone.report('none');
      phone.finger.complete();
      await tester.pump();
      expect(news(), ['finger'], reason: 'it has gone again');

      phone.report('sign_in');
      await tester.pump();
      phone.refuse('cancelled');
      await tester.pump();
      await store(tester);
      phone.report('none');
      phone.report('security', ready: true);
      phone.finger.complete();
      await tester.pump();
      expect(news(), ['finger', 'finger', 'finger'],
          reason: 'the one before, the one to store, another prompt');
    });

    testWidgets('no PIN is stored while a prompt is under way',
        (tester) async {
      Future<void> expectBusy() async {
        await store(tester);
        expect(outcome, 'busy');
        expect(news(), isEmpty);
      }

      phone.report('security', ready: true);
      await tester.pump();
      expect(news(), ['finger']);
      await expectBusy();
      phone.finger.complete();
      await tester.pump();
      expect(news(), [_request]);
      await expectBusy();
      phone.report('security', ready: true, answer: true);
      await tester.pump();
      expect(news(), ['text 4711']);
      await expectBusy();
      await tester.pump(const Duration(seconds: 1));
      expect(news(), [_request]);
      await expectBusy();
      phone.report('security', ready: true, answer: true);
      await tester.pump();
      expect(news(), ['enter']);

      await store(tester);
      expect(news(), ['finger']);
      phone.finger.complete();
      await tester.pump();
      expect(outcome, isNull);
      expect(phone.pins, {'123': '0000'});
    });

    testWidgets('a call to the phone that fails does not keep it busy',
        (tester) async {
      phone.pin.askByItself = false;
      phone.report('sign_in');
      final error = StateError('broken');
      Object? thrown;

      /// Lets the phone begin with [asking], and takes what that throws.
      Future<void> begin(Future<void> asking) async {
        thrown = null;
        unawaited(asking.then<void>((_) {}, onError: (Object e) => thrown = e));
        await tester.pump();
      }

      phone.fault = error;
      await begin(phone.pin.typePin());
      expect(thrown, error);
      phone.fault = null;

      // Each question shows that the failure before it has left the phone free.
      for (final ask in <Future<void> Function()>[
        phone.pin.typePin,
        () => phone.pin.store('0000'),
        phone.pin.typePin,
      ]) {
        await begin(ask());
        expect(news(), ['finger']);
        phone.finger.completeError(error);
        await tester.pump();
        expect(thrown, error);
      }

      // A prompt that came in the meantime is asked for all the same.
      await begin(phone.pin.typePin());
      phone.pin.askByItself = true;
      phone.report('none');
      phone.report('security', ready: true);
      phone.finger.completeError(error);
      await tester.pump();
      expect(news(), ['finger', 'finger']);
    });
  });

  testWidgets('the phone can be asked whether its vault is usable',
      (tester) async {
    expect(phone.pin.isUsable, isFalse);
    await phone.pin.checkPhone();
    expect(phone.pin.isUsable, isTrue);
    phone.hasSensor = false;
    await phone.pin.checkPhone();
    expect(phone.pin.isUsable, isFalse);

    phone.hasSensor = true;
    await phone.pin.checkPhone();
    phone.hasSensor = null;
    await phone.pin.checkPhone();
    expect(phone.pin.isUsable, isFalse);
  });

  testWidgets('the report of the PC arrives as an event of the session',
      (tester) async {
    final ffi = _FFI(phone.pin);
    await ffi.ffiModel.startEventListener(ffi.sessionId, '123')({
      'name': 'sign_in_prompt',
      'kind': 'sign_in',
      'pin_ready': false,
      'answer': false,
    });
    await tester.pump();
    expect(news(), ['finger']);
  });

  group('the dialog', () {
    late OverlayDialogManager dialogs;
    var keyboard = 0;
    setUp(() {
      dialogs = OverlayDialogManager();
      keyboard = 0;
    });

    Future<void> open(WidgetTester tester, {double textScale = 1}) async {
      await tester.pumpWidget(MaterialApp(
        navigatorKey: globalKey,
        theme: MyTheme.lightTheme,
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!),
        home: const SizedBox(),
      ));
      unawaited(showPinDialog(dialogs, phone.pin, (text) => text,
          enableKeyboard: () => keyboard++));
      await tester.pumpAndSettle();
    }

    final field = find.byType(TextField);
    bool isHidden(WidgetTester tester) =>
        tester.widget<TextField>(field).obscureText;
    Future<void> type(WidgetTester tester, String text) async {
      await tester.enterText(field, text);
      await tester.pumpAndSettle();
    }

    Future<void> tap(WidgetTester tester, String text) async {
      await tester.ensureVisible(find.text(text));
      await tester.pumpAndSettle();
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    testWidgets('says what is stored where, and for what', (tester) async {
      await open(tester);
      expect(find.text('PIN for fingerprint'), findsOneWidget);
      expect(find.text('Office'), findsOneWidget);
      expect(
          find.text('The PIN is stored on this phone, encrypted, and only your '
              'fingerprint opens it. Store only the PIN of Windows Hello here, '
              'never the password of an account.'),
          findsOneWidget);
      expect(find.text('A PIN of this PC is stored.'), findsOneWidget);
    });

    testWidgets('stores a PIN after the finger', (tester) async {
      phone.pins.clear();
      await open(tester);
      expect(find.text('No PIN of this PC is stored.'), findsOneWidget);
      expect(find.text('Forget'), findsNothing);
      // There is nothing to store yet.
      await tap(tester, 'Store');
      expect(news(), isEmpty);

      await type(tester, '4711x');
      expect(isHidden(tester), isTrue);
      await tap(tester, 'Store');
      expect(news(), ['finger']);
      expect(phone.asked, {
        'id': '123',
        'pin': '4711x',
        'title': 'Store the PIN of Windows Hello',
        'text': 'Office',
        'cancel': 'Cancel',
      });
      expect(phone.pins, isEmpty);

      phone.finger.complete();
      await tester.pumpAndSettle();
      expect(phone.pins, {'123': '4711x'});
      expect(find.text('The PIN is stored.'), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, isEmpty);
      expect(find.text('Forget'), findsOneWidget);
      expect(news(), isEmpty);
    });

    testWidgets('stores it also at the key that ends the typing',
        (tester) async {
      phone.pins.clear();
      await open(tester);
      await tester.showKeyboard(field);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(news(), isEmpty);

      await type(tester, '4711');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();
      expect(news(), ['finger']);
      phone.finger.complete();
      await tester.pumpAndSettle();
      expect(phone.pins, {'123': '4711'});
    });

    testWidgets('keeps the typed PIN when none was stored', (tester) async {
      phone.pins.clear();
      await open(tester);
      await type(tester, '4711');
      for (final (reason, text) in [
        ('cancelled', 'No PIN of this PC is stored.'),
        ('key_invalid', _keyInvalid),
        ('not_available', _notNow),
      ]) {
        await tap(tester, 'Store');
        phone.refuse(reason);
        await tester.pumpAndSettle();
        expect(find.text(text), findsOneWidget, reason: reason);
        expect(tester.widget<TextField>(field).controller!.text, '4711');
      }
      expect(phone.pins, isEmpty);
    });

    testWidgets('says when the phone is busy, and keeps the typed PIN',
        (tester) async {
      await open(tester);
      await type(tester, '0000');
      phone.report('sign_in');
      await tester.pumpAndSettle();
      expect(news(), ['finger']);
      await tap(tester, 'Store');
      expect(news(), isEmpty);
      expect(find.text(_busy), findsOneWidget);
      expect(tester.widget<TextField>(field).controller!.text, '0000');

      phone.refuse('cancelled');
      await tester.pumpAndSettle();
      await tap(tester, 'Store');
      expect(news(), ['finger']);
      phone.finger.complete();
      await tester.pumpAndSettle();
      expect(find.text('The PIN is stored.'), findsOneWidget);
      expect(phone.pins, {'123': '0000'});
    });

    testWidgets('shows the typed PIN at the touch of a button',
        (tester) async {
      await open(tester);
      await type(tester, '4711');
      await tester.tap(find.byTooltip('Show the PIN'));
      await tester.pumpAndSettle();
      expect(isHidden(tester), isFalse);
      await tester.tap(find.byTooltip('Hide the PIN'));
      await tester.pumpAndSettle();
      expect(isHidden(tester), isTrue);
      expect(tester.widget<TextField>(field).controller!.text, '4711');
    });

    testWidgets('keeps the PIN from the keyboard and the password manager',
        (tester) async {
      await open(tester);
      final text = tester.widget<TextField>(field);
      expect(text.enableIMEPersonalizedLearning, isFalse);
      expect(text.enableSuggestions, isFalse);
      expect(text.autocorrect, isFalse);
      expect(text.autofillHints, isNull);
    });

    testWidgets('forgets the stored PIN', (tester) async {
      phone.pins['456'] = '0000';
      await open(tester);
      await tap(tester, 'Forget');
      expect(phone.pins, {'456': '0000'});
      expect(find.text('No PIN of this PC is stored.'), findsOneWidget);
      expect(find.text('Forget'), findsNothing);
      // That needs no finger.
      expect(news(), isEmpty);
    });

    testWidgets('has the switch for asking by itself', (tester) async {
      await open(tester);
      bool isOn() =>
          tester.widget<SwitchListTile>(find.byType(SwitchListTile)).value;
      expect(isOn(), isTrue);
      await tap(tester, 'Ask by itself when the PC asks');
      expect(isOn(), isFalse);
      expect(phone.options, {'pin-ask-by-itself': 'N'});
      await tap(tester, 'Ask by itself when the PC asks');
      expect(isOn(), isTrue);
      expect(phone.options, {'pin-ask-by-itself': 'Y'});
    });

    testWidgets('lets the soft keyboard come up at each touch of its field',
        (tester) async {
      await open(tester);
      expect(keyboard, 0);
      await tester.tap(field);
      await tester.tap(field);
      expect(keyboard, 2);
    });

    testWidgets('closes with its button', (tester) async {
      await open(tester);
      await tap(tester, 'Close');
      expect(field, findsNothing);
      expect(phone.pins, {'123': '4711'});
    });

    for (final isStored in [false, true]) {
      testWidgets(
          'fits a narrow phone with a large text, '
          '${isStored ? 'with' : 'without'} a stored PIN', (tester) async {
        tester.view.physicalSize = const Size(360, 640);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        if (!isStored) phone.pins.clear();
        await open(tester, textScale: 1.5);
        await type(tester, '4711');
        await tap(tester, 'Store');
        phone.refuse('key_invalid');
        await tester.pumpAndSettle();
        expect(find.text(_keyInvalid), findsOneWidget);
        await tap(tester, 'Ask by itself when the PC asks');
        await tap(tester, 'Close');
        expect(field, findsNothing);
      });
    }
  });
}

/// A session of a phone without its core, whose reports reach [pinByFingerprint].
class _FFI extends Fake implements FFI {
  _FFI(this.pinByFingerprint);

  @override
  final PinByFingerprint pinByFingerprint;
  @override
  final SessionID sessionId = const Uuid().v4obj();
  @override
  late final FfiModel ffiModel = FfiModel(WeakReference(this));
}
