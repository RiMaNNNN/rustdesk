/// The fingers on a phone that controls a PC: whether there are several, what
/// tells a scroll of two from a pinch, and how fast a scroll turns the mouse
/// wheel of the PC.
///
/// Kept free of platform code so that it can be unit-tested.
library;

import 'package:flutter/gestures.dart';

/// How fast two fingers scroll the PC.
enum ScrollSpeed {
  slow('Slow', 32),
  medium('Medium', 16),
  fast('Fast', 8);

  const ScrollSpeed(this.label, this.travelPerStep);

  /// The name of the speed in the options of the session.
  final String label;

  /// The way of the fingers that turns the wheel by one step, in logical
  /// pixels.
  ///
  /// Sensible: 4 to 64; a shorter way scrolls faster. One step is 120 wheel
  /// units on the PC, which Windows turns into its own number of lines (2 on
  /// the owner's PC) and a terminal program into its own. At 16 a text that
  /// scrolls by one line a step follows the fingers at about their own speed.
  final double travelPerStep;

  /// Returns the speed that the option text [stored] names. An empty or unknown
  /// text stands for [medium].
  static ScrollSpeed fromOption(String stored) =>
      values.asNameMap()[stored] ?? medium;
}

/// What a gesture of two fingers does.
enum TwoFingerMeaning { undecided, scroll, pinch }

/// Tells what two fingers do, one gesture after the other, and how far a scroll
/// turns the wheel.
class TwoFingers {
  /// Creates the rules for two fingers. [readSpeed] gives the scroll speed that
  /// is set; it is asked at the start of each gesture.
  TwoFingers(ScrollSpeed Function() readSpeed) : _readSpeed = readSpeed;

  final ScrollSpeed Function() _readSpeed;

  /// The way up or down that makes a gesture a scroll, in logical pixels.
  /// Sensible: 8 to 24. A shorter way scrolls sooner and takes a pinch for a
  /// scroll more often.
  static const _scrollLimit = 12.0;

  /// The change of the scale, as a part of it, that makes a gesture a pinch.
  /// Sensible: 0.05 to 0.2. A smaller one zooms sooner and takes a scroll for a
  /// pinch more often.
  static const _pinchLimit = 0.08;

  var _meaning = TwoFingerMeaning.undecided;
  late ScrollSpeed _speed;

  // The time of the last event; null when the next one starts a gesture.
  Duration? _moment;

  // The scale of the last event, and the one that the gesture started with.
  double _scale = 1;
  double? _startScale;

  // The way up or down that has not turned the wheel yet.
  double _travel = 0;

  /// What the gesture does that is under way or, after its end, what it did.
  TwoFingerMeaning get meaning => _meaning;

  /// Takes the next event of the fingers, [d].
  ///
  /// Returns the steps by which it turns the wheel, 0 for all but a scroll.
  /// They are positive when the fingers move down, which scrolls the PC up.
  int update(ScaleUpdateDetails d) {
    // A finger that stays when the other one lifts still sends events.
    if (d.pointerCount < 2) return 0;
    if (_moment == null) {
      _meaning = TwoFingerMeaning.undecided;
      _speed = _readSpeed();
      _startScale = null;
    } else if (_meaning == TwoFingerMeaning.undecided &&
        d.sourceTimeStamp != _moment) {
      // Each finger has an event of its own, and those of one moment have the
      // same time. Between them fingers that move side by side seem to pinch,
      // and fingers that pinch seem to scroll: only a moment that is over
      // counts.
      final start = _startScale;
      if (start == null) {
        // The fingers had to move by some way before the first event, and the
        // scale has been counted from their touch: the gesture starts here.
        _startScale = _scale;
        _travel = 0;
      } else if ((_scale / start - 1).abs() >= _pinchLimit) {
        _meaning = TwoFingerMeaning.pinch;
      } else if (_travel.abs() >= _scrollLimit) {
        _meaning = TwoFingerMeaning.scroll;
      }
    }
    _moment = d.sourceTimeStamp;
    _scale = d.scale;
    _travel += d.focalPointDelta.dy;
    if (_meaning != TwoFingerMeaning.scroll) return 0;
    final steps = _travel ~/ _speed.travelPerStep;
    _travel -= steps * _speed.travelPerStep;
    return steps;
  }

  /// Takes the end of the gesture: the next event of two fingers starts a new
  /// one.
  void end() => _moment = null;
}

/// Counts the fingers on the picture, one touch after the other.
///
/// A touch begins with a finger that lands while no other one is there, and
/// ends when the last one has gone.
class TouchFingers {
  // The pointers of the fingers that are there.
  final _there = <int>{};
  var _several = false;

  /// Whether the touch has had more than one finger. This is kept after its end
  /// until the next one begins: a tap is told only when its finger has gone.
  bool get several => _several;

  /// Takes a finger that lands; [e] is the event of its pointer.
  void land(PointerDownEvent e) {
    _several = _there.isNotEmpty;
    _there.add(e.pointer);
  }

  /// Takes a finger that has gone, because it has lifted or the phone has
  /// cancelled it; [e] is the event of its pointer.
  void leave(PointerEvent e) => _there.remove(e.pointer);
}
