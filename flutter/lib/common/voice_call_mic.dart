/// The settings that let the programs of this PC take the microphone of a phone as
/// theirs: the PC plays the voice call of the phone into a virtual audio cable, and
/// the programs record from the other end of it.
///
/// The devices and the options come from outside, so that it can be unit-tested
/// without the core.
library;

import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/common.dart';
import 'package:flutter_hbb/consts.dart';
import 'package:get/get.dart';

// The left margins of the settings page: for content, for a check box, and for what
// belongs to a check box and stands below its text.
const double _contentMargin = 15;
const double _checkBoxMargin = 10;
const double _subMargin = _contentMargin + 33;

/// The settings for the voice call of a session that controls this PC: the device
/// that plays it, whether it is accepted without a click, and whether the session
/// goes on hearing the sound of this PC during the call.
class VoiceCallMicSettings extends StatefulWidget {
  /// Creates the settings with the [outputs], the names of the playback devices of
  /// this PC as a JSON list.
  ///
  /// [getOption] returns the text of an option of this PC, which is empty when the
  /// option is not set; [setOption] stores one. [translate] returns an English text
  /// in the language of the user.
  const VoiceCallMicSettings(
      {super.key,
      required this.outputs,
      required this.getOption,
      required this.setOption,
      required this.translate});

  /// The names of the playback devices of this PC, as a JSON list.
  final String outputs;

  /// Returns the text of the option with the name `key`.
  final String Function(String key) getOption;

  /// Stores `value` as the text of the option with the name `key`.
  final Future<void> Function(String key, String value) setOption;

  /// Returns `text` in the language of the user.
  final String Function(String text) translate;

  @override
  State<VoiceCallMicSettings> createState() => _VoiceCallMicSettingsState();
}

class _VoiceCallMicSettingsState extends State<VoiceCallMicSettings> {
  Future<void> _store(String key, String value) async {
    await widget.setOption(key, value);
    if (mounted) setState(() {});
  }

  /// Returns whether the option with the name [key] is on, which is when its text is `Y`.
  bool _isOn(String key) => widget.getOption(key) == 'Y';

  /// Returns the check box that switches the option with the name [key], with [text]
  /// beside it.
  Widget _checkBox(String key, String text) {
    final isOn = _isOn(key);
    void toggle() => _store(key, isOn ? '' : 'Y');
    return GestureDetector(
      onTap: toggle,
      child: Row(
        children: [
          Checkbox(value: isOn, onChanged: (_) => toggle())
              .marginOnly(right: 5),
          Expanded(child: Text(widget.translate(text))),
        ],
      ).marginOnly(left: _checkBoxMargin, top: 4),
    );
  }

  @override
  Widget build(BuildContext context) {
    final translate = widget.translate;
    final theme = Theme.of(context);
    final output = widget.getOption(kOptionVoiceCallOutput);
    // What the option stores for each entry of the list, and the words of the entry.
    final entries = {
      '': translate('Default device'),
      for (final name in List<String>.from(jsonDecode(widget.outputs)))
        name: name,
    }..putIfAbsent(output, () => '${translate('Not found')}: $output');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(translate('Play voice calls on'))
            .marginOnly(left: _contentMargin, bottom: 4),
        ComboBox(
          keys: entries.keys.toList(),
          values: entries.values.toList(),
          initialKey: output,
          onChanged: (name) => _store(kOptionVoiceCallOutput, name),
        ).marginOnly(left: _contentMargin),
        _checkBox(kOptionVoiceCallAutoAccept,
            'Accept the voice call of a session by itself'),
        _checkBox(kOptionVoiceCallKeepSound,
            "The phone keeps hearing the PC's sound during a voice call"),
        if (_isOn(kOptionVoiceCallKeepSound))
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.headphones, size: 16, color: theme.colorScheme.primary)
                  .marginOnly(right: 6),
              Expanded(
                child: Text(
                  translate(
                      "Use headphones on the phone. Without them the phone's microphone picks up the PC's sound and sends it back to the PC.\n"
                      'Choose the cable above as well: on the default device the phone would also hear its own voice.'),
                  style: theme.textTheme.bodySmall,
                ),
              ),
            ],
          ).marginOnly(left: _subMargin, bottom: 4),
        Text(
          translate(
              'A virtual audio cable is a driver with a playback end and a recording end: choose its playback end here, and the voice from the phone goes into the cable instead of the speakers. '
              'In the program on this PC, choose the recording end of the same cable as the microphone.'),
          style: theme.textTheme.bodySmall,
        ).marginOnly(left: _contentMargin, top: 4),
      ],
    );
  }
}
