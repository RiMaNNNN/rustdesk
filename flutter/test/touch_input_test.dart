import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/touch_input.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

/// Two fingers on the phone, and what the rules make of them.
///
/// As in the app there is one event for each finger that has moved, those of
/// one moment with the same time, and the scale is counted from the touch.
class _Hand {
  /// The fingers touch [apart] pixels from each other, on a line that is turned
  /// by [degrees]: 0 is side by side, 90 one above the other.
  _Hand({this.option = '', double apart = 140, double degrees = 30})
      : _touched = apart,
        _b = Offset.fromDirection(degrees * pi / 180, apart);

  /// The stored option of the scroll speed.
  String option;
  final double _touched;
  Offset _a = Offset.zero;
  Offset _b;
  int _moment = 0;

  /// The wheel steps of each event.
  final steps = <int>[];
  late final fingers = TwoFingers(() => ScrollSpeed.fromOption(option));

  int get allSteps => steps.fold(0, (sum, n) => sum + n);

  /// The fingers move by [a] and [b], [times] moments one after the other.
  void move(Offset a, Offset b, {int times = 1}) {
    for (var i = 0; i < times; i++) {
      _moment++;
      if (a != Offset.zero) _event(a, Offset.zero);
      if (b != Offset.zero) _event(Offset.zero, b);
    }
  }

  /// Both fingers move down by [dy].
  void down(double dy, {int times = 1}) =>
      move(Offset(0, dy), Offset(0, dy), times: times);

  /// Both fingers move away from each other by [dx] to their side.
  void apart(double dx, {int times = 1}) =>
      move(Offset(-dx, 0), Offset(dx, 0), times: times);

  /// Only one finger is left, and it moves down by [dy].
  void oneDown(double dy) {
    _moment++;
    _tell(fingers: 1, scale: 1, delta: Offset(0, dy));
  }

  void _event(Offset a, Offset b) {
    _a += a;
    _b += b;
    _tell(
        fingers: 2,
        scale: (_b - _a).distance / _touched,
        delta: (a + b) / 2);
  }

  void _tell(
          {required int fingers,
          required double scale,
          required Offset delta}) =>
      steps.add(this.fingers.update(ScaleUpdateDetails(
          pointerCount: fingers,
          scale: scale,
          focalPointDelta: delta,
          sourceTimeStamp: Duration(milliseconds: 16 * _moment))));
}

void main() {
  test('the scroll speed is the stored one, else the medium one', () {
    for (final (stored, speed) in [
      ('', ScrollSpeed.medium),
      ('slow', ScrollSpeed.slow),
      ('medium', ScrollSpeed.medium),
      ('fast', ScrollSpeed.fast),
      ('Fast', ScrollSpeed.medium),
      ('8', ScrollSpeed.medium),
    ]) {
      expect(ScrollSpeed.fromOption(stored), speed, reason: '"$stored"');
    }
    expect([for (final speed in ScrollSpeed.values) speed.label],
        ['Slow', 'Medium', 'Fast']);
  });

  group('two fingers', () {
    test('that move side by side scroll, however they lie', () {
      for (final degrees in [0.0, 30.0, 60.0, 90.0]) {
        for (final dy in [14.0, -14.0]) {
          final hand = _Hand(degrees: degrees)..down(dy, times: 3);
          expect(hand.fingers.meaning, TwoFingerMeaning.scroll,
              reason: '$degrees degrees, $dy');
        }
      }
    });

    test('that move apart or together around a still point pinch', () {
      for (final dx in [7.0, -7.0, 30.0, -20.0]) {
        final hand = _Hand(degrees: 0)..apart(dx, times: 4);
        expect(hand.fingers.meaning, TwoFingerMeaning.pinch, reason: '$dx');
        expect(hand.steps, everyElement(0));
      }
      // One above the other, and so fast that each event moves the focal point
      // by more than a scroll needs.
      final fast = _Hand(degrees: 90)
        ..move(const Offset(0, -30), const Offset(0, 30), times: 4);
      expect(fast.fingers.meaning, TwoFingerMeaning.pinch);
      expect(fast.steps, everyElement(0));
    });

    test('pinch when the moment that makes a scroll makes a pinch as well', () {
      final hand = _Hand(degrees: 90)
        ..move(Offset.zero, const Offset(0, 30), times: 3);
      expect(hand.fingers.meaning, TwoFingerMeaning.pinch);
      expect(hand.steps, everyElement(0));
    });

    test('mean nothing yet while they move little', () {
      // A way of 12 pixels makes a scroll; a moment counts when it is over.
      final hand = _Hand()
        ..down(1)
        ..down(5.5, times: 2)
        ..down(0.5, times: 2);
      expect(hand.fingers.meaning, TwoFingerMeaning.undecided);
      expect(hand.steps, everyElement(0));
      hand.down(0.5);
      expect(hand.fingers.meaning, TwoFingerMeaning.scroll);

      // So does a scale that leaves 1 by 0.08: 5 of 140 pixels are 0.036.
      final pinch = _Hand(degrees: 0)
        ..down(1)
        ..apart(2.5, times: 3);
      expect(pinch.fingers.meaning, TwoFingerMeaning.undecided);
      pinch.down(1);
      expect(pinch.fingers.meaning, TwoFingerMeaning.pinch);
    });

    test('mean nothing while they move sideways only', () {
      final hand = _Hand(degrees: 0)
        ..move(const Offset(40, 0), const Offset(40, 0), times: 10);
      expect(hand.fingers.meaning, TwoFingerMeaning.undecided);
      expect(hand.steps, everyElement(0));
    });

    test('are counted from the first event, not from the touch', () {
      // The recognizer waits until the fingers have moved by some way, and its
      // first event can hold a jump.
      final hand = _Hand(degrees: 0)
        ..move(const Offset(-20, 90), const Offset(30, 110))
        ..down(1, times: 3);
      expect(hand.fingers.meaning, TwoFingerMeaning.undecided);
      expect(hand.steps, everyElement(0));
      hand.down(10, times: 2);
      expect(hand.fingers.meaning, TwoFingerMeaning.scroll);
      expect(hand.allSteps, 1);
    });

    test('go on with what they began', () {
      final scroll = _Hand(degrees: 0)
        ..down(16, times: 3)
        ..apart(40, times: 3);
      expect(scroll.fingers.meaning, TwoFingerMeaning.scroll);
      scroll.steps.clear();
      scroll.down(16);
      expect(scroll.allSteps, 1);

      final pinch = _Hand(degrees: 0)
        ..apart(20, times: 3)
        ..down(40, times: 5);
      expect(pinch.fingers.meaning, TwoFingerMeaning.pinch);
      expect(pinch.steps, everyElement(0));
    });
  });

  group('the steps of the wheel', () {
    test('follow the way of the fingers and the speed that is set', () {
      // 160 pixels after the first moment.
      for (final (speed, steps) in [
        ('slow', 5),
        ('', 10),
        ('medium', 10),
        ('fast', 20),
      ]) {
        expect((_Hand(option: speed)..down(16, times: 11)).allSteps, steps,
            reason: '"$speed", down');
        expect((_Hand(option: speed)..down(-16, times: 11)).allSteps, -steps,
            reason: '"$speed", up');
      }
    });

    test('keep the rest of the way for the next events', () {
      final hand = _Hand()
        ..down(1)
        ..down(20)
        ..down(10, times: 3);
      expect(hand.steps, [0, 0, 0, 0, 1, 0, 1, 0, 0, 1]);
    });

    test('can be several in one event', () {
      final hand = _Hand()
        ..down(1)
        ..down(40, times: 2);
      expect(hand.steps, [0, 0, 0, 0, 3, 2]);
      final fast = _Hand(option: 'fast')
        ..down(-1)
        ..down(-40, times: 2);
      expect(fast.steps, [0, 0, 0, 0, -7, -3]);
    });

    test('go back with the fingers', () {
      final hand = _Hand()
        ..down(1)
        ..down(20, times: 2);
      expect(hand.allSteps, 2);
      hand.down(-20, times: 2);
      expect(hand.allSteps, 0);
    });
  });

  group('after the end of a gesture', () {
    test('two fingers start anew, with the speed that is set now', () {
      final hand = _Hand()..down(16, times: 4);
      expect(hand.fingers.meaning, TwoFingerMeaning.scroll);

      hand.fingers.end();
      hand.steps.clear();
      hand.apart(20, times: 4);
      expect(hand.fingers.meaning, TwoFingerMeaning.pinch);
      expect(hand.steps, everyElement(0));

      hand.fingers.end();
      hand.option = 'fast';
      hand.down(16);
      expect(hand.fingers.meaning, TwoFingerMeaning.undecided);
      hand.down(16, times: 10);
      expect(hand.allSteps, 20);
    });

    test('a finger that stays scrolls no more and goes on with a pinch', () {
      final scroll = _Hand()..down(16, times: 4);
      scroll.fingers.end();
      scroll.steps.clear();
      for (var i = 0; i < 5; i++) {
        scroll.oneDown(30);
      }
      expect(scroll.steps, everyElement(0));
      expect(scroll.fingers.meaning, TwoFingerMeaning.scroll);

      final pinch = _Hand(degrees: 0)..apart(20, times: 4);
      pinch.fingers.end();
      pinch.oneDown(30);
      expect(pinch.steps, everyElement(0));
      expect(pinch.fingers.meaning, TwoFingerMeaning.pinch);
      pinch.down(16);
      expect(pinch.fingers.meaning, TwoFingerMeaning.undecided);
    });
  });

  group('the fingers on the picture', () {
    late TouchFingers fingers;
    setUp(() => fingers = TouchFingers());

    void land(int finger) => fingers.land(PointerDownEvent(pointer: finger));
    void lift(int finger) => fingers.leave(PointerUpEvent(pointer: finger));

    test('are not several in a touch of one finger', () {
      expect(fingers.several, isFalse);
      land(1);
      expect(fingers.several, isFalse);
      lift(1);
      expect(fingers.several, isFalse);
      land(2);
      expect(fingers.several, isFalse);
    });

    test('are several from the second one on until the next touch', () {
      land(1);
      land(2);
      expect(fingers.several, isTrue);
      lift(1);
      expect(fingers.several, isTrue, reason: 'the other one goes on');
      land(3);
      expect(fingers.several, isTrue, reason: 'there is still a finger');
      lift(2);
      lift(3);
      expect(fingers.several, isTrue,
          reason: 'a tap is told after the last finger has gone');
      land(4);
      expect(fingers.several, isFalse);
    });

    test('that the phone cancels are gone', () {
      land(1);
      land(2);
      fingers.leave(const PointerCancelEvent(pointer: 1));
      fingers.leave(const PointerCancelEvent(pointer: 2));
      land(3);
      expect(fingers.several, isFalse);
    });

    test('are never fewer than none', () {
      lift(1);
      land(2);
      expect(fingers.several, isFalse);
      land(3);
      expect(fingers.several, isTrue);
    });
  });

  group('with the recognizer of the app', () {
    late TwoFingers fingers;
    late int steps;
    late int starts;
    late int milliseconds;

    Future<void> pump(WidgetTester tester) {
      fingers = TwoFingers(() => ScrollSpeed.medium);
      steps = starts = milliseconds = 0;
      return tester.pumpWidget(RawGestureDetector(
        behavior: HitTestBehavior.opaque,
        gestures: {
          // As in the app the fingers must move before the gesture is theirs.
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                  () => LongPressGestureRecognizer(),
                  (instance) => instance.onLongPress = () {}),
          CustomTouchGestureRecognizer: GestureRecognizerFactoryWithHandlers<
                  CustomTouchGestureRecognizer>(
              () => CustomTouchGestureRecognizer(),
              (instance) => instance
                ..onTwoFingerScaleStart = ((_) => starts++)
                ..onTwoFingerScaleUpdate = ((d) => steps += fingers.update(d))
                ..onTwoFingerScaleEnd = (_) => fingers.end()),
        },
      ));
    }

    /// Puts two fingers on the phone.
    Future<(TestGesture, TestGesture)> touch(WidgetTester tester) async => (
          await tester.startGesture(const Offset(300, 250)),
          await tester.startGesture(const Offset(420, 320)),
        );

    /// Moves the fingers [a] and [b] by [byA] and [byB], [times] times.
    Future<void> move(TestGesture a, Offset byA, TestGesture b, Offset byB,
        {required int times}) async {
      for (var i = 0; i < times; i++) {
        final time = Duration(milliseconds: milliseconds += 8);
        await a.moveBy(byA, timeStamp: time);
        await b.moveBy(byB, timeStamp: time);
      }
    }

    testWidgets('a swipe scrolls, and so does one that follows at once',
        (tester) async {
      await pump(tester);
      var (a, b) = await touch(tester);
      const down = Offset(0, 10);
      await move(a, down, b, down, times: 20);
      // The gesture is theirs after 20 of the 200 pixels.
      expect(steps, 11);
      await a.up();
      await b.up();

      await tester.pump(const Duration(milliseconds: 100));
      (a, b) = await touch(tester);
      await move(a, -down, b, -down, times: 20);
      expect(steps, 0);
      // The recognizer tells no start of a gesture that follows at once.
      expect(starts, 1);
      await a.up();
      await b.up();
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('the finger that lifts last does not scroll', (tester) async {
      await pump(tester);
      final (a, b) = await touch(tester);
      const down = Offset(0, 10);
      await move(a, down, b, down, times: 20);
      await a.up();
      for (var i = 0; i < 10; i++) {
        await b.moveBy(down,
            timeStamp: Duration(milliseconds: milliseconds += 8));
      }
      expect(steps, 11);
      await b.up();
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('fingers that move apart pinch', (tester) async {
      await pump(tester);
      final (a, b) = await touch(tester);
      const out = Offset(5, 3);
      await move(a, -out, b, out, times: 10);
      expect(fingers.meaning, TwoFingerMeaning.pinch);
      expect(steps, 0);
      await a.up();
      await b.up();
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
