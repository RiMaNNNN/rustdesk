import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hbb/common/widgets/gestures.dart';
import 'package:flutter_test/flutter_test.dart';

/// A tap, and what the fingers mean that land right after it.
void main() {
  const tapped = Offset(300, 250);
  // Near enough to the tap to be its second one, and too far away for that.
  const near = Offset(320, 270);
  const alsoNear = Offset(370, 290);
  const far = Offset(480, 330);

  /// What the recognizer for "tap, then hold and drag" tells; updates one right
  /// after the other count once.
  late List<String> drag;

  /// What the recognizer for one, two and three fingers tells at each start.
  late List<int> fingers;

  void tell(String what) {
    if (drag.isEmpty || drag.last != what) drag.add(what);
  }

  /// Shows both recognizers; [all] adds the other ones of the app, so that the
  /// same ones compete for a finger.
  Future<void> pump(WidgetTester tester, {required bool all}) {
    drag = [];
    fingers = [];
    return tester.pumpWidget(RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: {
        if (all) ...{
          TapGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                  () => TapGestureRecognizer(),
                  (instance) => instance.onTap = () {}),
          DoubleTapGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<DoubleTapGestureRecognizer>(
                  () => DoubleTapGestureRecognizer(),
                  (instance) => instance.onDoubleTap = () {}),
          LongPressGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<LongPressGestureRecognizer>(
                  () => LongPressGestureRecognizer(),
                  (instance) => instance.onLongPress = () {}),
        },
        HoldTapMoveGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<HoldTapMoveGestureRecognizer>(
                () => HoldTapMoveGestureRecognizer(),
                (instance) => instance
                  ..onHoldDragStart = ((_) => tell('start'))
                  ..onHoldDragUpdate = ((_) => tell('update'))
                  ..onHoldDragEnd = (_) => tell('end')),
        if (all)
          DoubleFinerTapGestureRecognizer: GestureRecognizerFactoryWithHandlers<
                  DoubleFinerTapGestureRecognizer>(
              () => DoubleFinerTapGestureRecognizer(),
              (instance) => instance.onDoubleFinerTap = (_) {}),
        CustomTouchGestureRecognizer:
            GestureRecognizerFactoryWithHandlers<CustomTouchGestureRecognizer>(
                () => CustomTouchGestureRecognizer(),
                (instance) => instance
                  ..onOneFingerPanStart = ((_) => fingers.add(1))
                  ..onTwoFingerScaleStart = ((_) => fingers.add(2))
                  ..onThreeFingerVerticalDragStart = (_) => fingers.add(3)),
      },
    ));
  }

  /// Taps the picture, and lets less time pass than a second tap may take.
  Future<void> tap(WidgetTester tester) async {
    final finger = await tester.startGesture(tapped);
    await tester.pump(const Duration(milliseconds: 60));
    await finger.up();
    await tester.pump(const Duration(milliseconds: 100));
  }

  /// Moves [moving] down by 50 pixels, side by side.
  Future<void> move(WidgetTester tester, List<TestGesture> moving) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      for (final finger in moving) {
        await finger.moveBy(const Offset(0, 10));
      }
    }
  }

  /// Lets the time pass in which the recognizers wait for more, and checks that
  /// a tap and one finger that is held and dragged are a drag.
  Future<void> expectDragWorks(WidgetTester tester) async {
    await tester.pump(const Duration(seconds: 1));
    drag.clear();
    fingers.clear();
    await tap(tester);
    final finger = await tester.startGesture(near);
    await move(tester, [finger]);
    await finger.up();
    expect(drag, ['start', 'update', 'end']);
    await tester.pump(const Duration(seconds: 1));
    expect(drag, ['start', 'update', 'end']);
    expect(fingers, isEmpty);
  }

  for (final all in [false, true]) {
    group(all ? 'with the other recognizers of the app' : 'on their own', () {
      testWidgets('a tap, then one finger held and dragged, is a drag',
          (tester) async {
        await pump(tester, all: all);
        await expectDragWorks(tester);
      });

      for (final (name, first, second) in [
        ('the near one first', near, far),
        ('the far one first', far, near),
        ('both near', near, alsoNear),
      ]) {
        testWidgets('a tap, then two fingers, $name, is no drag',
            (tester) async {
          await pump(tester, all: all);
          await tap(tester);
          final a = await tester.startGesture(first);
          await tester.pump(const Duration(milliseconds: 20));
          final b = await tester.startGesture(second);
          await move(tester, [a, b]);
          expect(fingers, [2]);
          await a.up();
          await b.up();
          await tester.pump(const Duration(seconds: 1));
          expect(drag, isEmpty);
          expect(fingers, [2]);
          await expectDragWorks(tester);
        });
      }

      testWidgets('a tap, then two fingers that rest first, is no drag',
          (tester) async {
        await pump(tester, all: all);
        await tap(tester);
        final a = await tester.startGesture(near);
        final b = await tester.startGesture(far);
        // One finger alone starts a drag after 300 ms.
        await tester.pump(const Duration(milliseconds: 400));
        await move(tester, [a, b]);
        expect(drag, isEmpty);
        expect(fingers, [2]);
        await a.up();
        await b.up();
        await expectDragWorks(tester);
      });

      for (final two in [true, false]) {
        testWidgets(
            'a finger that ends the wait for the second tap is no first tap, '
            '${two ? 'one of two' : 'one far away'}', (tester) async {
          await pump(tester, all: all);
          await tap(tester);
          final one = two ? await tester.startGesture(near) : null;
          final other = await tester.startGesture(far);
          // Longer than a tap of two takes, which would win these fingers.
          await tester.pump(const Duration(milliseconds: 350));
          await one?.up();
          await other.up();
          await tester.pump(const Duration(milliseconds: 100));
          // It lands where the other one tapped, and early enough for a drag.
          final finger = await tester.startGesture(far);
          await move(tester, [finger]);
          expect(drag, isEmpty);
          expect(fingers, [1]);
          await finger.up();
          await expectDragWorks(tester);
        });
      }

      for (final otherLiftsFirst in [true, false]) {
        testWidgets(
            'a drag goes on when another finger lands and moves, and ends with '
            'its own, which lifts ${otherLiftsFirst ? 'last' : 'first'}',
            (tester) async {
          await pump(tester, all: all);
          await tap(tester);
          final finger = await tester.startGesture(near);
          await move(tester, [finger]);
          final other = await tester.startGesture(far);
          await move(tester, [finger, other]);
          expect(drag, ['start', 'update']);
          if (otherLiftsFirst) await other.up();
          drag.clear();
          await move(tester, [finger]);
          expect(drag, ['update']);
          await finger.up();
          expect(drag, ['update', 'end']);
          if (!otherLiftsFirst) await other.up();
          await tester.pump(const Duration(seconds: 1));
          expect(drag, ['update', 'end']);
          await expectDragWorks(tester);
        });
      }
    });
  }
}
