import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/common/voice_call_mic.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:flutter_test/flutter_test.dart';

const _speakers = 'Lautsprecher (Gerät "1")';
const _cable = 'CABLE Input (VB-Audio Virtual Cable)';

const _accept = 'Accept the voice call of a session by itself';
const _keepSound = "The phone keeps hearing the PC's sound during a voice call";
const _reminder = [
  "Use headphones on the phone. Without them the phone's microphone picks up the PC's sound and sends it back to the PC.",
  'Choose the cable above as well: on the default device the phone would also hear its own voice.',
];

/// Shows the settings of a PC with the playback devices [outputs]. Its [options] take
/// each change. The card has the [width] and the [textScale].
Future<void> _show(WidgetTester tester, Map<String, String> options,
    {List<String> outputs = const [_speakers, _cable],
    double width = 525,
    double textScale = 1}) async {
  await tester.pumpWidget(MaterialApp(
    theme: MyTheme.lightTheme,
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context)
          .copyWith(textScaler: TextScaler.linear(textScale)),
      child: child!,
    ),
    home: Material(
      child: SingleChildScrollView(
        child: Center(
          child: SizedBox(
            width: width,
            child: VoiceCallMicSettings(
              outputs: jsonEncode(outputs),
              getOption: (key) => options[key] ?? '',
              setOption: (key, value) async => options[key] = value,
              translate: (text) => text,
            ),
          ),
        ),
      ),
    ),
  ));
}

/// The entries of the list of devices.
List<String?> _entries(WidgetTester tester) => tester
    .widget<DropdownButton<String>>(find.byType(DropdownButton<String>))
    .items!
    .map((item) => item.value)
    .toList();

/// Opens the list of devices, in which [shown] is chosen, and takes [entry].
Future<void> _choose(WidgetTester tester, String shown, String entry) async {
  await tester.tap(find.text(shown));
  await tester.pumpAndSettle();
  await tester.tap(find.text(entry).last);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a voice call plays on the device that is chosen',
      (tester) async {
    final options = <String, String>{};
    await _show(tester, options);
    expect(_entries(tester), ['Default device', _speakers, _cable]);
    expect(find.text('Default device'), findsOneWidget);

    await _choose(tester, 'Default device', _cable);
    expect(options, {kOptionVoiceCallOutput: _cable});
    expect(find.text(_cable), findsOneWidget);

    await _choose(tester, _cable, 'Default device');
    expect(options, {kOptionVoiceCallOutput: ''});
    expect(find.text('Default device'), findsOneWidget);
  });

  testWidgets('a chosen device that is gone says so until it is back',
      (tester) async {
    final options = {kOptionVoiceCallOutput: _cable};
    await _show(tester, options, outputs: [_speakers]);
    expect(
        _entries(tester), ['Default device', _speakers, 'Not found: $_cable']);
    expect(find.text('Not found: $_cable'), findsOneWidget);

    await _show(tester, options);
    expect(_entries(tester), ['Default device', _speakers, _cable]);
    expect(find.text(_cable), findsOneWidget);
    expect(options, {kOptionVoiceCallOutput: _cable});
  });

  for (final (option, text) in [
    (kOptionVoiceCallAutoAccept, _accept),
    (kOptionVoiceCallKeepSound, _keepSound),
  ]) {
    testWidgets(
        'a switch stores Y when it is on, and an empty text when off: $option',
        (tester) async {
      final options = <String, String>{};
      await _show(tester, options);
      final box = find.descendant(
          of: find.widgetWithText(Row, text), matching: find.byType(Checkbox));
      bool isOn() => tester.widget<Checkbox>(box).value!;
      expect(isOn(), isFalse);

      await tester.tap(box);
      await tester.pumpAndSettle();
      expect(options, {option: 'Y'});
      expect(isOn(), isTrue);

      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
      expect(options, {option: ''});
      expect(isOn(), isFalse);
    });
  }

  testWidgets('the reminder stands below its switch while that is on',
      (tester) async {
    final options = {
      kOptionVoiceCallAutoAccept: 'Y',
      kOptionVoiceCallKeepSound: 'N'
    };
    await _show(tester, options);
    for (final text in _reminder) {
      expect(find.textContaining(text), findsNothing);
    }

    await tester.tap(find.text(_keepSound));
    await tester.pumpAndSettle();
    final switchBottom = tester.getRect(find.text(_keepSound)).bottom;
    final helpTop = tester.getRect(find.textContaining('recording end')).top;
    for (final text in _reminder) {
      expect(find.textContaining(text), findsOneWidget);
      final box = tester.getRect(find.textContaining(text));
      expect(box.top, greaterThanOrEqualTo(switchBottom));
      expect(box.bottom, lessThanOrEqualTo(helpTop));
    }

    await tester.tap(find.text(_keepSound));
    await tester.pumpAndSettle();
    for (final text in _reminder) {
      expect(find.textContaining(text), findsNothing);
    }
  });

  testWidgets('the settings fit a narrow card with large text', (tester) async {
    for (final textScale in [1.0, 1.5, 3.0]) {
      // The longest entry there is, and the reminder.
      await _show(tester,
          {kOptionVoiceCallOutput: _cable, kOptionVoiceCallKeepSound: 'Y'},
          outputs: [], width: 300, textScale: textScale);
      for (final text in [
        'Play voice calls on',
        _keepSound,
        ..._reminder,
        'recording end'
      ]) {
        final box = tester.getRect(find.textContaining(text));
        expect(box.width, lessThanOrEqualTo(300), reason: '$text, $textScale');
      }
    }
  });
}
