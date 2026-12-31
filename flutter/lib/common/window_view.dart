/// The window view on the phone: one window of the PC instead of a whole display.
///
/// The state of the view, the geometry behind it and the sheet that chooses the
/// window, kept free of platform code so that they can be unit-tested.
library;

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_hbb/consts.dart';

/// How large the text of a window that is fitted to the phone comes out.
enum WindowTextSize {
  small('Small', 1.6),
  medium('Medium', 1.25),
  large('Large', 1.0);

  const WindowTextSize(this.label, this.factor);

  /// The name of the size on the sheet.
  final String label;

  /// The pixels of the PC, at 96 DPI, that the window gets for each logical
  /// pixel of the phone. Sensible: 1.0 to 2.0. A larger factor shows more of the
  /// program with smaller text; with 1.0 the text of the PC has its nominal size
  /// on the phone, and few programs accept so small a window.
  final double factor;
}

/// A window that is open on the PC: its [id], its [title], the name of its
/// program ([app]), and whether it is [minimized].
typedef PeerWindow = ({String id, String title, String app, bool minimized});

/// Returns the part of [window] that lies on [display], counted from the corner
/// of the display, or null when there is none. Both are given in the coordinates
/// of the PC's desktop. A maximised window reaches some pixels past its display.
Rect? windowOnDisplay(Rect window, Rect display) {
  final part = window.intersect(display);
  return part.isEmpty ? null : part.shift(-display.topLeft);
}

/// Returns the position and the scale of the canvas that show [window], counted
/// from the corner of its display, whole and in the middle of a view of the size
/// [view].
({double x, double y, double scale}) canvasForWindow(Rect window, Size view) {
  final scale = min(view.width / window.width, view.height / window.height);
  final corner = view.center(Offset.zero) - window.center * scale;
  return (x: corner.dx, y: corner.dy, scale: scale);
}

/// Returns the size, in pixels at 96 DPI, that a window is asked to take for a
/// view of [view] logical pixels and text of the size [textSize].
({int width, int height}) wantedWindowSize(
        Size view, WindowTextSize textSize) =>
    (
      width: (view.width * textSize.factor).round(),
      height: (view.height * textSize.factor).round(),
    );

/// Returns whether a window that was fitted to a view of the size [before] needs
/// another shape for a view of the size [now].
///
/// A turned or unfolded phone and a split screen change a side by far more than a
/// fifth. The bars of the phone, which come and go with the soft keyboard, change
/// it by less, and the window stays as it is.
bool isOtherShape(Size before, Size now) =>
    (now.width - before.width).abs() > before.width / 5 ||
    (now.height - before.height).abs() > before.height / 5;

/// The state of the window view of one session.
class WindowView with ChangeNotifier {
  /// Creates the state from what it needs of its session.
  ///
  /// [send] sends a request to the PC, as the key and the value of
  /// `sessionSetCommon`. [getOption] and [setOption] read and store an option of
  /// this phone; an option that is not set reads as an empty text. [viewSize]
  /// gives the size of the view in logical pixels, without the soft keyboard.
  /// [onEnded] shows the whole screen again.
  WindowView({
    required void Function(String key, String value) send,
    required String Function(String key) getOption,
    required void Function(String key, String value) setOption,
    required Size Function() viewSize,
    required VoidCallback onEnded,
  })  : _send = send,
        _getOption = getOption,
        _setOption = setOption,
        _viewSize = viewSize,
        _onEnded = onEnded;

  final void Function(String key, String value) _send;
  final String Function(String key) _getOption;
  final void Function(String key, String value) _setOption;
  final Size Function() _viewSize;
  final VoidCallback _onEnded;

  /// How long the sheet waits for the list. Sensible: 2 to 10 seconds. The PC
  /// answers within a tenth of a second, and a slow line adds its delay twice.
  static const _listTimeout = Duration(seconds: 5);
  Timer? _listTimer;

  // The window asked for last, and the size of the view at that moment.
  String? _wanted;
  Size _wantedFor = Size.zero;

  List<PeerWindow>? _windows;
  String? _window;
  int _display = 0;
  Rect? _rect;
  late bool _fitToPhone = _getOption(kOptionWindowFitToPhone) != 'N';
  late WindowTextSize _textSize = WindowTextSize.values
          .asNameMap()[_getOption(kOptionWindowFitTextSize)] ??
      WindowTextSize.medium;

  /// The open windows of the PC, front to back; null until they have arrived.
  List<PeerWindow>? get windows => _windows;

  /// Whether the sheet still waits for the list of windows.
  bool get isWaiting => _listTimer?.isActive ?? false;

  /// The id of the window that is shown; null while the whole screen is.
  String? get window => _window;

  /// The index of the display that the shown window is on.
  int get display => _display;

  /// The place of the shown window in the coordinates of the PC's desktop.
  Rect? get rect => _rect;

  /// Whether a chosen window is reshaped on the PC to the shape of the phone.
  bool get fitToPhone => _fitToPhone;

  set fitToPhone(bool on) {
    _fitToPhone = on;
    _setOption(kOptionWindowFitToPhone, on ? 'Y' : 'N');
    _requestAgain();
  }

  /// How large the text of a fitted window is.
  WindowTextSize get textSize => _textSize;

  set textSize(WindowTextSize size) {
    _textSize = size;
    _setOption(kOptionWindowFitTextSize, size.name);
    _requestAgain();
  }

  /// Asks the PC for its open windows.
  void requestList() {
    _windows = null;
    _listTimer?.cancel();
    _listTimer = Timer(_listTimeout, notifyListeners);
    _send('window-list', '');
  }

  /// Takes the open windows of the PC from the event [evt] of the session.
  void onList(Map<String, dynamic> evt) {
    _listTimer?.cancel();
    _windows = [
      for (final w in evt['windows'])
        (
          id: w['id'],
          title: w['title'],
          app: w['app'],
          minimized: w['minimized']
        )
    ];
    notifyListeners();
  }

  /// Asks the PC to show the window with this [id]. What is shown now stays until
  /// the place of that window arrives.
  void focus(String id) {
    _wanted = id;
    _request();
  }

  void _request() {
    _wantedFor = _viewSize();
    final size = _fitToPhone
        ? wantedWindowSize(_wantedFor, _textSize)
        : (width: 0, height: 0);
    _send('window-focus', '$_wanted,${size.width},${size.height}');
  }

  void _requestAgain() {
    if (_wanted != null) _request();
    notifyListeners();
  }

  /// Takes the place of the window, or the end of its view, from the event [evt]
  /// of the session.
  ///
  /// Returns false, and changes nothing, when the event is about another window
  /// than the one asked for last.
  bool onRect(Map<String, dynamic> evt) {
    if (evt['id'] != _wanted) return false;
    if (evt['closed']) return end();
    _window = _wanted;
    _display = evt['display'];
    _rect = Rect.fromLTWH(evt['x'].toDouble(), evt['y'].toDouble(),
        evt['width'].toDouble(), evt['height'].toDouble());
    notifyListeners();
    return true;
  }

  /// Asks for the window in the new shape of the view, when it has one.
  void onViewResized() {
    if (_wanted != null &&
        _fitToPhone &&
        isOtherShape(_wantedFor, _viewSize())) {
      _request();
    }
  }

  /// Shows the whole screen again; the PC gives a fitted window its old place.
  void release() {
    _send('window-release', '');
    clear();
    _onEnded();
  }

  /// Shows the whole screen again after the PC has let go of the window.
  ///
  /// Returns whether there was a window to end the view of.
  bool end() {
    if (_wanted == null) return false;
    clear();
    _onEnded();
    return true;
  }

  /// Forgets the window at the end of the session.
  void clear() {
    _wanted = null;
    _window = null;
    _rect = null;
    notifyListeners();
  }
}

/// Opens the sheet that chooses what the phone shows: the whole screen or one
/// window of the PC.
///
/// [context] is the page of the session, [view] the state that the sheet shows
/// and changes, and [translate] gives a text in the language of the app.
/// [mayChoose] is whether the session may use the mouse and keyboard of the PC.
/// Without that the PC answers no request for its windows, so the sheet asks for
/// none and says why. Returns when the sheet is closed.
Future<void> showWindowViewSheet(BuildContext context, WindowView view,
    String Function(String text) translate,
    {required bool mayChoose}) {
  if (mayChoose) view.requestList();
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Theme.of(context).dialogBackgroundColor,
    shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(18))),
    builder: (context) => ListenableBuilder(
        listenable: view,
        builder: (context, _) => ConstrainedBox(
            // The session stays in sight above the sheet; a tap there closes it.
            constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.85),
            child: SafeArea(
                child: ListView(
                    shrinkWrap: true,
                    children:
                        _sheetRows(context, view, translate, mayChoose))))),
  );
}

List<Widget> _sheetRows(BuildContext context, WindowView view,
    String Function(String text) translate, bool mayChoose) {
  final theme = Theme.of(context);
  final mark = Icon(Icons.check, color: theme.colorScheme.secondary);
  final windows = view.windows;
  final ifFitted = view.fitToPhone ? null : TextStyle(color: theme.disabledColor);

  Widget textSizeChoice(WindowTextSize size) {
    final choose = view.fitToPhone ? () => view.textSize = size : null;
    return InkWell(
      onTap: choose,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Radio(
            value: size,
            groupValue: view.textSize,
            onChanged: choose == null ? null : (_) => choose()),
        Text(translate(size.label), style: ifFitted),
        const SizedBox(width: 8),
      ]),
    );
  }

  return [
    ListTile(
      leading: const Icon(Icons.desktop_windows),
      title: Text(translate('Whole screen')),
      trailing: view.window == null ? mark : null,
      onTap: () {
        Navigator.pop(context);
        view.release();
      },
    ),
    if (!mayChoose)
      ListTile(
          title: Text(translate('This session may not use the mouse and '
              'keyboard of the PC, so it cannot choose a window.')))
    else if (windows == null && view.isWaiting)
      const Padding(
          padding: EdgeInsets.all(16),
          child: Center(child: CircularProgressIndicator()))
    else if (windows == null)
      ListTile(
          title: Text(translate(
              'The PC did not answer. Please open this list again.')))
    else if (windows.isEmpty)
      ListTile(
          title: Text(translate('No window to show. The PC may be locked.')))
    else
      for (final w in windows)
        ListTile(
          leading: const Icon(Icons.web_asset),
          title: Text(w.title, maxLines: 2, overflow: TextOverflow.ellipsis),
          subtitle:
              Text(w.minimized ? '${w.app}, ${translate('minimized')}' : w.app),
          trailing: view.window == w.id ? mark : null,
          onTap: () {
            Navigator.pop(context);
            view.focus(w.id);
          },
        ),
    const Divider(),
    SwitchListTile(
      title: Text(translate('Fit to phone')),
      value: view.fitToPhone,
      onChanged: (on) => view.fitToPhone = on,
    ),
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Text(translate('Text size'), style: ifFitted),
    ),
    Padding(
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Wrap(children: WindowTextSize.values.map(textSizeChoice).toList()),
    ),
  ];
}
