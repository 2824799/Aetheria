import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum FloatingLyricAlign { left, center, right }

enum FloatingLyricShadowStyle { soft, outline, outlineShadow }

class FloatingLyricsProvider extends ChangeNotifier {
  static const _prefix = 'aetheria-floating-lyrics';
  static const double unsetWindowPos = -99999.0;
  static const int minPreviousLineCount = 0;
  static const int maxPreviousLineCount = 4;
  static const int minNextLineCount = 0;
  static const int maxNextLineCount = 5;
  static const double maxWindowHeight = 720.0;

  bool enabled = false;
  bool superLyricEnabled = false;
  bool locked = false;
  bool alwaysOnTop = true;
  double pauseOpacity = 0.95 * 0.22;
  bool showTranslation = true;
  bool showNextLine = true;
  bool boldCurrentLine = true;
  bool zoomCurrentLine = true;
  bool compactMultiline = false;
  int previousLineCount = 1;
  int nextLineCount = 2;
  bool textShadowEnabled = true;
  FloatingLyricShadowStyle shadowStyle = FloatingLyricShadowStyle.soft;
  double backdropOpacity = 0.0;
  FloatingLyricAlign align = FloatingLyricAlign.center;
  double fontSize = 30;
  double lineGap = 8;
  double opacity = 0.95;
  int refreshFps = 30;
  Color unplayedColor = const Color(0xFFFFFFFF);
  Color playedColor = const Color(0xFF22C55E);
  Color shadowColor = const Color(0x99000000);
  double windowX = unsetWindowPos;
  double windowY = unsetWindowPos;
  double windowWidth = 760;
  double windowHeight = 200;
  int lyricRevision = 0;

  /// Effective count of upcoming lines shown below the active line.
  int get effectiveNextLineCount => showNextLine ? nextLineCount : 0;

  FloatingLyricsProvider() {
    load();
  }

  bool get hasSavedWindowPosition =>
      windowX > -9000 && windowY > -9000 && !(windowX == -1 && windowY == -1);

  void notifyLyricUpdated() {
    lyricRevision++;
    notifyListeners();
  }

  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    enabled = prefs.getBool('$_prefix-enabled') ?? enabled;
    superLyricEnabled =
        prefs.getBool('$_prefix-super-lyric-enabled') ?? superLyricEnabled;
    locked = prefs.getBool('$_prefix-locked') ?? locked;
    alwaysOnTop = prefs.getBool('$_prefix-always-on-top') ?? alwaysOnTop;
    showTranslation =
        prefs.getBool('$_prefix-show-translation') ?? showTranslation;
    showNextLine = prefs.getBool('$_prefix-show-next-line') ?? showNextLine;
    boldCurrentLine = prefs.getBool('$_prefix-bold-current') ?? boldCurrentLine;
    zoomCurrentLine = prefs.getBool('$_prefix-zoom-current') ?? zoomCurrentLine;
    compactMultiline =
        prefs.getBool('$_prefix-compact-multiline') ?? compactMultiline;
    previousLineCount =
        (prefs.getInt('$_prefix-previous-line-count') ?? previousLineCount)
            .clamp(minPreviousLineCount, maxPreviousLineCount);
    final savedNextCount = prefs.getInt('$_prefix-next-line-count');
    if (savedNextCount != null) {
      nextLineCount = savedNextCount.clamp(minNextLineCount, maxNextLineCount);
      showNextLine = nextLineCount > 0;
      compactMultiline = nextLineCount > 1;
    } else if (!showNextLine) {
      nextLineCount = 0;
    } else if (compactMultiline) {
      nextLineCount = 4;
    }
    textShadowEnabled =
        prefs.getBool('$_prefix-text-shadow-enabled') ?? textShadowEnabled;
    shadowStyle =
        _shadowStyleFromName(prefs.getString('$_prefix-shadow-style')) ??
        shadowStyle;
    backdropOpacity =
        (prefs.getDouble('$_prefix-backdrop-opacity') ?? backdropOpacity)
            .clamp(0.0, 0.85)
            .toDouble();
    align = _alignFromName(prefs.getString('$_prefix-align')) ?? align;
    fontSize = prefs.getDouble('$_prefix-font-size') ?? fontSize;
    lineGap = prefs.getDouble('$_prefix-line-gap') ?? lineGap;
    opacity = prefs.getDouble('$_prefix-opacity') ?? opacity;
    final savedPauseOpacity = prefs.getDouble('$_prefix-pause-opacity');
    // Preserve the old switch's visible opacity when migrating to a slider.
    pauseOpacity =
        (savedPauseOpacity ??
                opacity *
                    ((prefs.getBool('$_prefix-pause-fade') ?? true)
                        ? 0.22
                        : 1.0))
            .clamp(0.0, 1.0)
            .toDouble();
    if (savedPauseOpacity == null) {
      await prefs.setDouble('$_prefix-pause-opacity', pauseOpacity);
    }
    refreshFps = prefs.getInt('$_prefix-refresh-fps') ?? refreshFps;
    unplayedColor =
        _colorFromPrefs(prefs, '$_prefix-unplayed-color') ?? unplayedColor;
    playedColor =
        _colorFromPrefs(prefs, '$_prefix-played-color') ?? playedColor;
    shadowColor =
        _colorFromPrefs(prefs, '$_prefix-shadow-color') ?? shadowColor;
    windowX = prefs.getDouble('$_prefix-window-x') ?? windowX;
    windowY = prefs.getDouble('$_prefix-window-y') ?? windowY;
    windowWidth = prefs.getDouble('$_prefix-window-width') ?? windowWidth;
    windowHeight = prefs.getDouble('$_prefix-window-height') ?? windowHeight;
    notifyListeners();
  }

  Map<String, dynamic> stylePayload() {
    return <String, dynamic>{
      'locked': locked,
      'alwaysOnTop': alwaysOnTop,
      'pauseOpacity': pauseOpacity,
      'showTranslation': showTranslation,
      'showNextLine': showNextLine,
      'boldCurrentLine': boldCurrentLine,
      'zoomCurrentLine': zoomCurrentLine,
      'compactMultiline': compactMultiline,
      'previousLineCount': previousLineCount,
      'nextLineCount': effectiveNextLineCount,
      'textShadowEnabled': textShadowEnabled,
      'shadowStyle': _shadowStyleWireName(shadowStyle),
      'backdropOpacity': backdropOpacity,
      'align': align.name,
      'fontSize': fontSize,
      'lineGap': lineGap,
      'opacity': opacity,
      'refreshFps': refreshFps,
      'unplayedColor': _argb(unplayedColor),
      'playedColor': _argb(playedColor),
      'shadowColor': _argb(shadowColor),
      'windowX': windowX,
      'windowY': windowY,
      'windowWidth': windowWidth,
      'windowHeight': windowHeight,
    };
  }

  String get styleSignature => stylePayload().entries
      .map((entry) => '${entry.key}:${entry.value}')
      .join('|');

  Future<void> setEnabled(bool value) async {
    enabled = value;
    notifyListeners();
    await _setBool('enabled', value);
  }

  Future<void> setSuperLyricEnabled(bool value) async {
    superLyricEnabled = value;
    notifyListeners();
    await _setBool('super-lyric-enabled', value);
  }

  Future<void> setLocked(bool value) async {
    locked = value;
    notifyListeners();
    await _setBool('locked', value);
  }

  Future<void> setAlwaysOnTop(bool value) async {
    alwaysOnTop = value;
    notifyListeners();
    await _setBool('always-on-top', value);
  }

  Future<void> setPauseOpacity(double value) async {
    pauseOpacity = value.clamp(0.0, 1.0).toDouble();
    notifyListeners();
    await _setDouble('pause-opacity', pauseOpacity);
  }

  Future<void> setShowTranslation(bool value) async {
    showTranslation = value;
    notifyListeners();
    await _setBool('show-translation', value);
  }

  Future<void> setShowNextLine(bool value) async {
    showNextLine = value;
    if (!value) {
      nextLineCount = 0;
      compactMultiline = false;
    } else if (nextLineCount == 0) {
      nextLineCount = compactMultiline ? 4 : 1;
    }
    notifyListeners();
    await _setBool('show-next-line', showNextLine);
    await _setBool('compact-multiline', compactMultiline);
    await _setInt('next-line-count', nextLineCount);
  }

  Future<void> setBoldCurrentLine(bool value) async {
    boldCurrentLine = value;
    notifyListeners();
    await _setBool('bold-current', value);
  }

  Future<void> setZoomCurrentLine(bool value) async {
    zoomCurrentLine = value;
    notifyListeners();
    await _setBool('zoom-current', value);
  }

  Future<void> setCompactMultiline(bool value) async {
    compactMultiline = value;
    nextLineCount = value ? 4 : (showNextLine ? 1 : 0);
    if (value) {
      showNextLine = true;
    }
    notifyListeners();
    await _setBool('compact-multiline', compactMultiline);
    await _setBool('show-next-line', showNextLine);
    await _setInt('next-line-count', nextLineCount);
  }

  Future<void> setPreviousLineCount(int value) async {
    final clamped = value.clamp(minPreviousLineCount, maxPreviousLineCount);
    if (previousLineCount == clamped) return;
    previousLineCount = clamped;
    notifyListeners();
    await _setInt('previous-line-count', clamped);
  }

  Future<void> setNextLineCount(int value) async {
    final clamped = value.clamp(minNextLineCount, maxNextLineCount);
    if (nextLineCount == clamped && showNextLine == (clamped > 0)) return;
    nextLineCount = clamped;
    showNextLine = clamped > 0;
    compactMultiline = clamped > 1;
    notifyListeners();
    await _setInt('next-line-count', clamped);
    await _setBool('show-next-line', showNextLine);
    await _setBool('compact-multiline', compactMultiline);
  }

  Future<void> setTextShadowEnabled(bool value) async {
    textShadowEnabled = value;
    notifyListeners();
    await _setBool('text-shadow-enabled', value);
  }

  Future<void> setShadowStyle(FloatingLyricShadowStyle value) async {
    if (shadowStyle == value) return;
    shadowStyle = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('$_prefix-shadow-style', _shadowStyleWireName(value));
  }

  Future<void> setBackdropOpacity(double value) async {
    final clamped = value.clamp(0.0, 0.85).toDouble();
    if ((backdropOpacity - clamped).abs() < 0.001) return;
    backdropOpacity = clamped;
    notifyListeners();
    await _setDouble('backdrop-opacity', clamped);
  }

  Future<void> setAlign(FloatingLyricAlign value) async {
    align = value;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('$_prefix-align', value.name);
  }

  Future<void> setFontSize(double value) async {
    fontSize = value.clamp(8, 72).toDouble();
    notifyListeners();
    await _setDouble('font-size', fontSize);
  }

  Future<void> setLineGap(double value) async {
    lineGap = value.clamp(0, 32).toDouble();
    notifyListeners();
    await _setDouble('line-gap', lineGap);
  }

  Future<void> setOpacity(double value) async {
    opacity = value.clamp(0.2, 1.0).toDouble();
    notifyListeners();
    await _setDouble('opacity', opacity);
  }

  Future<void> setRefreshFps(double value) async {
    refreshFps = value.round().clamp(10, 60);
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('$_prefix-refresh-fps', refreshFps);
  }

  Future<void> setWindowWidth(double value) async {
    await updateWindowBounds(
      x: windowX,
      y: windowY,
      width: value,
      height: windowHeight,
    );
  }

  Future<void> setWindowHeight(double value) async {
    await updateWindowBounds(
      x: windowX,
      y: windowY,
      width: windowWidth,
      height: value,
    );
  }

  // Color-dialog scrubbing is transient; only confirmation writes preferences.
  void previewColors({Color? unplayed, Color? played, Color? shadow}) {
    if (unplayed != null) unplayedColor = unplayed;
    if (played != null) playedColor = played;
    if (shadow != null) shadowColor = shadow;
    notifyListeners();
  }

  Future<void> setUnplayedColor(Color value) async {
    unplayedColor = value;
    notifyListeners();
    await _setColor('unplayed-color', value);
  }

  Future<void> setPlayedColor(Color value) async {
    playedColor = value;
    notifyListeners();
    await _setColor('played-color', value);
  }

  Future<void> setShadowColor(Color value) async {
    shadowColor = value;
    notifyListeners();
    await _setColor('shadow-color', value);
  }

  Future<void> updateWindowBounds({
    required double x,
    required double y,
    required double width,
    required double height,
  }) async {
    windowX = x;
    windowY = y;
    windowWidth = width.clamp(120, 1800).toDouble();
    windowHeight = height.clamp(36, maxWindowHeight).toDouble();
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('$_prefix-window-x', windowX);
    await prefs.setDouble('$_prefix-window-y', windowY);
    await prefs.setDouble('$_prefix-window-width', windowWidth);
    await prefs.setDouble('$_prefix-window-height', windowHeight);
  }

  Future<void> resetWindowBounds() async {
    windowX = unsetWindowPos;
    windowY = unsetWindowPos;
    windowWidth = 760;
    windowHeight = 200;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('$_prefix-window-x');
    await prefs.remove('$_prefix-window-y');
    await prefs.setDouble('$_prefix-window-width', windowWidth);
    await prefs.setDouble('$_prefix-window-height', windowHeight);
  }

  Future<void> resetStyle() async {
    align = FloatingLyricAlign.center;
    fontSize = 30;
    lineGap = 8;
    opacity = 0.95;
    unplayedColor = const Color(0xFFFFFFFF);
    playedColor = const Color(0xFF22C55E);
    shadowColor = const Color(0x99000000);
    showTranslation = true;
    showNextLine = true;
    boldCurrentLine = true;
    zoomCurrentLine = true;
    compactMultiline = true;
    previousLineCount = 1;
    nextLineCount = 2;
    textShadowEnabled = true;
    shadowStyle = FloatingLyricShadowStyle.soft;
    backdropOpacity = 0.0;
    refreshFps = 30;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('$_prefix-align', align.name);
    await prefs.setDouble('$_prefix-font-size', fontSize);
    await prefs.setDouble('$_prefix-line-gap', lineGap);
    await prefs.setDouble('$_prefix-opacity', opacity);
    await _setColor('unplayed-color', unplayedColor);
    await _setColor('played-color', playedColor);
    await _setColor('shadow-color', shadowColor);
    await prefs.setBool('$_prefix-show-translation', showTranslation);
    await prefs.setBool('$_prefix-show-next-line', showNextLine);
    await prefs.setBool('$_prefix-bold-current', boldCurrentLine);
    await prefs.setBool('$_prefix-zoom-current', zoomCurrentLine);
    await prefs.setBool('$_prefix-compact-multiline', compactMultiline);
    await prefs.setInt('$_prefix-previous-line-count', previousLineCount);
    await prefs.setInt('$_prefix-next-line-count', nextLineCount);
    await prefs.setBool('$_prefix-text-shadow-enabled', textShadowEnabled);
    await prefs.setString(
      '$_prefix-shadow-style',
      _shadowStyleWireName(shadowStyle),
    );
    await prefs.setDouble('$_prefix-backdrop-opacity', backdropOpacity);
    await prefs.setInt('$_prefix-refresh-fps', refreshFps);
  }

  Future<void> _setBool(String key, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('$_prefix-$key', value);
  }

  Future<void> _setInt(String key, int value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('$_prefix-$key', value);
  }

  Future<void> _setDouble(String key, double value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble('$_prefix-$key', value);
  }

  Future<void> _setColor(String key, Color value) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('$_prefix-$key', _argb(value));
  }

  static Color? _colorFromPrefs(SharedPreferences prefs, String key) {
    final value = prefs.getInt(key);
    if (value == null) {
      return null;
    }
    return Color(value);
  }

  static int _argb(Color color) {
    return ((color.a * 255).round() << 24) |
        ((color.r * 255).round() << 16) |
        ((color.g * 255).round() << 8) |
        (color.b * 255).round();
  }

  static String _shadowStyleWireName(FloatingLyricShadowStyle style) {
    return switch (style) {
      FloatingLyricShadowStyle.soft => 'soft',
      FloatingLyricShadowStyle.outline => 'outline',
      FloatingLyricShadowStyle.outlineShadow => 'outline_shadow',
    };
  }

  static FloatingLyricShadowStyle? _shadowStyleFromName(String? name) {
    return switch (name) {
      'soft' => FloatingLyricShadowStyle.soft,
      'outline' => FloatingLyricShadowStyle.outline,
      'outline_shadow' => FloatingLyricShadowStyle.outlineShadow,
      _ => null,
    };
  }

  static FloatingLyricAlign? _alignFromName(String? name) {
    return switch (name) {
      'left' => FloatingLyricAlign.left,
      'right' => FloatingLyricAlign.right,
      'center' => FloatingLyricAlign.center,
      _ => null,
    };
  }
}
