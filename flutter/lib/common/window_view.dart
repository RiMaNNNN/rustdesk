/// The window view on the phone: one window of the PC instead of a whole display.
///
/// The state of the view, the geometry behind it and the sheet that chooses the
/// window, kept free of platform code so that they can be unit-tested.
library;

import 'dart:async';
import 'dart:convert';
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
/// [view]. With [atTop] it starts at the top of the view, so that nothing above it
/// is in view.
({double x, double y, double scale}) canvasForWindow(Rect window, Size view,
    {bool atTop = false}) {
  final scale = min(view.width / window.width, view.height / window.height);
  final corner = view.center(Offset.zero) - window.center * scale;
  return (
    x: corner.dx,
    y: atTop ? -window.top * scale : corner.dy,
    scale: scale
  );
}

/// The height that is hidden at the top of a window that has no standard title
/// bar, in pixels at 96 DPI, until the user sets another one. Sensible: 28 to 48.
/// The tab row of Windows Terminal and of the Windows 11 file explorer has about
/// 40, a classic title bar 31. Too small leaves a stripe of the bar in view, too
/// large hides the top of the content.
const defaultHiddenTop = 40;

/// The most that the user can hide at the top of a window, in pixels at 96 DPI. It
/// covers a title bar with tabs and a ribbon below it; what lies lower is content.
const maxHiddenTop = 200;

/// How much a tap on the sheet changes the hidden height, in pixels at 96 DPI.
/// Sensible: 2 to 8. A smaller step meets the edge of a tab row more exactly and
/// takes more taps.
const _hiddenTopStep = 4;

/// Returns the height to hide at the top of a window, in pixels at 96 DPI.
///
/// [own] is the height that the user set for the program of the window, or null.
/// Without it the title bar is hidden: [titleBar] is its height in pixels, 0 when
/// the program draws its own or the height is not known, and [dpi] the density of
/// the monitor that the window is on.
int heightToHide(int? own, int titleBar, int dpi) =>
    own ?? (titleBar > 0 ? (titleBar * 96 / dpi).round() : defaultHiddenTop);

/// Returns the part of [window] to zoom onto: the one on its [display], as
/// [windowOnDisplay] gives it, without the [strip] at the top of the window.
/// [strip] is a height in pixels of the PC.
///
/// The strip stays in view when the window fills its display, as the lock screen,
/// a consent prompt and a program in full screen do, and when it would take half
/// of the part or more.
Rect? contentOnDisplay(Rect window, Rect display, double strip) {
  final part = windowOnDisplay(window, display);
  if (part == null || part.size == display.size) return part;
  final top = max(part.top, window.top + strip - display.top);
  return top - part.top < part.height / 2
      ? Rect.fromLTRB(part.left, top, part.right, part.bottom)
      : part;
}

/// Returns the size, in pixels at 96 DPI, that a window is asked to take for a
/// view of [view] logical pixels and text of the size [textSize]. [hiddenTop] is
/// the height that is hidden at its top: the window gets that much higher, so the
/// rest of it has the shape of the view.
({int width, int height}) wantedWindowSize(
        Size view, WindowTextSize textSize, int hiddenTop) =>
    (
      width: (view.width * textSize.factor).round(),
      height: (view.height * textSize.factor).round() + hiddenTop,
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

/// Returns the window of [windows] that is most likely the one shown [last]: the
/// same one; else the first with the title it had then; else the only one there is.
/// Each has to be of the same program. Returns null when none of them fits.
PeerWindow? findWindow(PeerWindow last, List<PeerWindow> windows) {
  final ofProgram = windows.where((w) => w.app == last.app);
  return ofProgram.where((w) => w.id == last.id).firstOrNull ??
      ofProgram.where((w) => w.title == last.title).firstOrNull ??
      ofProgram.singleOrNull;
}

/// Reads the heights by program from their option as it is [stored]. A text that
/// cannot be read counts as empty.
Map<String, int> _readHeights(String stored) {
  try {
    return Map.from(jsonDecode(stored));
  } catch (_) {
    return {};
  }
}

/// Reads the window that was shown last from its option as it is [stored]. Returns
/// null when there is none or the text cannot be read.
PeerWindow? _readWindow(String stored) {
  try {
    final window = jsonDecode(stored);
    return (
      id: window['id'],
      title: window['title'],
      app: window['app'],
      minimized: false
    );
  } catch (_) {
    return null;
  }
}

/// The state of the window view of one session.
class WindowView with ChangeNotifier {
  /// Creates the state from what it needs of its session.
  ///
  /// [send] sends a request to the PC, as the key and the value of
  /// `sessionSetCommon`. [getOption] and [setOption] read and store an option of
  /// this phone, [getPeerOption] and [setPeerOption] one that the phone keeps for
  /// this PC; an option that is not set reads as an empty text. [viewSize] gives
  /// the size of the view in logical pixels, without the soft keyboard. [onEnded]
  /// shows the whole screen again.
  WindowView({
    required void Function(String key, String value) send,
    required String Function(String key) getOption,
    required void Function(String key, String value) setOption,
    required Future<String> Function(String key) getPeerOption,
    required void Function(String key, String value) setPeerOption,
    required Size Function() viewSize,
    required VoidCallback onEnded,
  })  : _send = send,
        _getOption = getOption,
        _setOption = setOption,
        _getPeerOption = getPeerOption,
        _setPeerOption = setPeerOption,
        _viewSize = viewSize,
        _onEnded = onEnded;

  final void Function(String key, String value) _send;
  final String Function(String key) _getOption;
  final void Function(String key, String value) _setOption;
  final Future<String> Function(String key) _getPeerOption;
  final void Function(String key, String value) _setPeerOption;
  final Size Function() _viewSize;
  final VoidCallback _onEnded;

  /// How long the sheet and [reopen] wait for the list. Sensible: 2 to 10 seconds.
  /// The PC answers within a tenth of a second, and a slow line adds its delay
  /// twice.
  static const _listTimeout = Duration(seconds: 5);
  Timer? _listTimer;

  // The window to look for in the list that is on its way.
  PeerWindow? _last;

  // The window asked for last, and the size of the view at that moment.
  PeerWindow? _wanted;
  Size _wantedFor = Size.zero;

  // The hidden height that the last request counted with, until it is answered.
  int? _askedTop;

  List<PeerWindow>? _windows;
  String? _window;
  int _display = 0;
  Rect? _rect;

  // The title bar of the window and the density of its monitor, as the PC told them
  // last.
  int _titleBar = 0;
  int _dpi = 0;

  late bool _fitToPhone = _getOption(kOptionWindowFitToPhone) != 'N';
  late WindowTextSize _textSize = WindowTextSize.values
          .asNameMap()[_getOption(kOptionWindowFitTextSize)] ??
      WindowTextSize.medium;
  late bool _hideTitleBar = _getOption(kOptionWindowHideTitleBar) != 'N';

  // The heights that the user set, by program.
  late final Map<String, int> _hiddenTops =
      _readHeights(_getOption(kOptionWindowHiddenTop));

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

  /// Whether the top of a window, where its title bar is, stays out of view.
  bool get hideTitleBar => _hideTitleBar;

  set hideTitleBar(bool on) {
    _hideTitleBar = on;
    _setOption(kOptionWindowHideTitleBar, on ? 'Y' : 'N');
    _requestAgain();
  }

  /// The name of the program whose window is followed; null while the whole screen
  /// is shown.
  String? get app => _wanted?.app;

  /// The height that [hideTitleBar] keeps out of view at the top of the followed
  /// window, in pixels at 96 DPI.
  ///
  /// A height that is set is brought into the range from 0 to [maxHiddenTop] and
  /// stored for all windows of the program [app], so a window has to be followed.
  int get hiddenTop => heightToHide(_hiddenTops[app], _titleBar, _dpi);

  set hiddenTop(int height) {
    _hiddenTops[app!] = height.clamp(0, maxHiddenTop);
    _setOption(kOptionWindowHiddenTop, jsonEncode(_hiddenTops));
    _requestAgain();
  }

  /// The height that is out of view at the top of the shown window, in pixels of the
  /// PC; 0 while the title bar is not hidden.
  double get hiddenStrip => _topOutOfView * _dpi / 96;

  int get _topOutOfView => _hideTitleBar ? hiddenTop : 0;

  /// Asks the PC for its open windows.
  void requestList() {
    _windows = null;
    _listTimer?.cancel();
    _listTimer = Timer(_listTimeout, () {
      _last = null;
      notifyListeners();
    });
    _send('window-list', '');
  }

  /// Shows the window again that was shown last in a session with this PC, if the PC
  /// still has it: asks for the list, and then for the window that [findWindow]
  /// finds in it. Without such a window, or without a list in time, the whole screen
  /// stays.
  ///
  /// Returns whether there is a window to look for.
  Future<bool> reopen() async {
    final last = _readWindow(await _getPeerOption(kOptionWindowLast));
    if (last == null) return false;
    _last = last;
    requestList();
    return true;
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
    final last = _last;
    _last = null;
    final found = last == null ? null : findWindow(last, _windows!);
    if (found != null) focus(found);
    notifyListeners();
  }

  /// Asks the PC to show this [window]. What is shown now stays until the place of
  /// that window arrives.
  void focus(PeerWindow window) {
    // The title bar of another window is not known yet.
    if (window.id != _wanted?.id) _titleBar = 0;
    _wanted = window;
    _request();
  }

  void _request() {
    _wantedFor = _viewSize();
    _askedTop = _fitToPhone ? _topOutOfView : null;
    final size = _fitToPhone
        ? wantedWindowSize(_wantedFor, _textSize, _topOutOfView)
        : (width: 0, height: 0);
    _send('window-focus', '${_wanted!.id},${size.width},${size.height}');
  }

  void _requestAgain() {
    if (_wanted != null) _request();
    notifyListeners();
  }

  /// Takes the place of the window, or the end of its view, from the event [evt]
  /// of the session. The phone remembers a window that is shown for [reopen], until
  /// its view is ended here or on the PC; the end of the session does not count.
  ///
  /// Returns false, and changes nothing, when the event is about another window
  /// than the one asked for last.
  bool onRect(Map<String, dynamic> evt) {
    final wanted = _wanted;
    if (evt['id'] != wanted?.id) return false;
    if (evt['closed']) {
      _setPeerOption(kOptionWindowLast, '');
      return end();
    }
    if (_window != wanted!.id) {
      _setPeerOption(
          kOptionWindowLast,
          jsonEncode(
              {'id': wanted.id, 'app': wanted.app, 'title': wanted.title}));
    }
    _window = wanted.id;
    _display = evt['display'];
    _rect = Rect.fromLTWH(evt['x'].toDouble(), evt['y'].toDouble(),
        evt['width'].toDouble(), evt['height'].toDouble());
    _titleBar = evt['title_bar'];
    _dpi = evt['dpi'];
    // The first request did not know the title bar. Only an answer is looked at: a
    // window that is maximized or fills the screen later has another title bar too,
    // and one more request would undo that.
    final asked = _askedTop;
    _askedTop = null;
    if (asked != null && asked != _topOutOfView) _request();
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
    _setPeerOption(kOptionWindowLast, '');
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

  /// Shows no window any more, and looks for none, at the end of the session.
  void clear() {
    _wanted = null;
    _window = null;
    _rect = null;
    _last = null;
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
  final app = view.app;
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

  Widget heightButton(IconData icon, int step, int limit) => IconButton(
      icon: Icon(icon),
      onPressed:
          view.hiddenTop == limit ? null : () => view.hiddenTop += step);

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
            view.focus(w);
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
    SwitchListTile(
      title: Text(translate('Hide title bar')),
      value: view.hideTitleBar,
      onChanged: (on) => view.hideTitleBar = on,
    ),
    if (view.hideTitleBar && app != null)
      ListTile(
        title: Text(translate('Hidden height')),
        subtitle: Text(app),
        trailing: Row(mainAxisSize: MainAxisSize.min, children: [
          heightButton(Icons.remove, -_hiddenTopStep, 0),
          Text('${view.hiddenTop}'),
          heightButton(Icons.add, _hiddenTopStep, maxHiddenTop),
        ]),
      ),
  ];
}
