import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:aetheria/core/theme/app_theme_config.dart';
import 'package:aetheria/core/theme/aetheria_theme.dart';

export 'package:aetheria/core/theme/app_theme_config.dart';
export 'package:aetheria/core/theme/aetheria_theme.dart';
export 'package:aetheria/core/theme/tokens/space.dart';
export 'package:aetheria/core/theme/tokens/radius.dart';
export 'package:aetheria/core/theme/tokens/motion.dart';
export 'package:aetheria/core/theme/tokens/typography.dart';
export 'package:aetheria/core/theme/tokens/icon_size.dart';
export 'package:aetheria/core/theme/tokens/palettes.dart';

class UIThemeProvider extends ChangeNotifier {
  static const String _themePrefsKey = 'aetheria-theme';
  static const String _tagAlignmentPrefsKey = 'aetheria-tag-alignment-enabled';
  static const String _detailDrawerWidthPrefsKey =
      'aetheria-detail-drawer-width-v1';
  static const String _lyricsFontSizePrefsKey = 'aetheria-lyrics-font-size-v1';
  static const String _lyricsLineGapPrefsKey = 'aetheria-lyrics-line-gap-v1';

  static const double defaultDetailDrawerWidth = 400.0;
  static const double minDetailDrawerWidth = 340.0;
  static const double maxDetailDrawerWidth = 960.0;

  static const double defaultLyricsFontSize = 14.0;
  static const double minLyricsFontSize = 11.0;
  static const double maxLyricsFontSize = 28.0;

  static const double defaultLyricsLineGap = 14.0;
  static const double minLyricsLineGap = 4.0;
  static const double maxLyricsLineGap = 40.0;

  AppThemeType _themeType = AppThemeType.dark;
  bool _tagAlignmentEnabled = false;
  double _detailDrawerWidth = defaultDetailDrawerWidth;
  double _lyricsFontSize = defaultLyricsFontSize;
  double _lyricsLineGap = defaultLyricsLineGap;
  bool _detailDrawerWidthDirty = false;
  bool _lyricsFontSizeDirty = false;
  bool _lyricsLineGapDirty = false;

  UIThemeProvider() {
    _loadPreferences();
  }

  AppThemeType get themeType => _themeType;

  /// Whether desktop song table tags align vertically by category slots.
  bool get tagAlignmentEnabled => _tagAlignmentEnabled;

  /// Preferred width of the desktop right-hand song detail drawer.
  double get detailDrawerWidth => _detailDrawerWidth;

  /// Base font size for synced lyrics in the detail panel.
  double get lyricsFontSize => _lyricsFontSize;

  /// Vertical spacing between lines in the synced lyrics view.
  double get lyricsLineGap => _lyricsLineGap;

  bool get hasCustomLyricsTypography =>
      (_lyricsFontSize - defaultLyricsFontSize).abs() > 0.05 ||
      (_lyricsLineGap - defaultLyricsLineGap).abs() > 0.05;

  AppThemeConfig get currentTheme => AppThemeConfig.forType(_themeType);

  Future<void> _loadPreferences() async {
    final prefs = await SharedPreferences.getInstance();
    var changed = false;

    final savedTheme = prefs.getString(_themePrefsKey);
    if (savedTheme != null) {
      final parsed = AppThemeType.values.firstWhere(
        (e) => e.toString().split('.').last == savedTheme,
        orElse: () => AppThemeType.dark,
      );
      if (parsed != _themeType) {
        _themeType = parsed;
        changed = true;
      }
    }

    final savedAlign = prefs.getBool(_tagAlignmentPrefsKey);
    if (savedAlign != null && savedAlign != _tagAlignmentEnabled) {
      _tagAlignmentEnabled = savedAlign;
      changed = true;
    }

    if (!_detailDrawerWidthDirty) {
      final savedWidth = prefs.getDouble(_detailDrawerWidthPrefsKey);
      if (savedWidth != null && savedWidth.isFinite) {
        final clamped = savedWidth
            .clamp(minDetailDrawerWidth, maxDetailDrawerWidth)
            .toDouble();
        if (clamped != _detailDrawerWidth) {
          _detailDrawerWidth = clamped;
          changed = true;
        }
      }
    }

    if (!_lyricsFontSizeDirty) {
      final savedFontSize = prefs.getDouble(_lyricsFontSizePrefsKey);
      if (savedFontSize != null && savedFontSize.isFinite) {
        final clamped = savedFontSize
            .clamp(minLyricsFontSize, maxLyricsFontSize)
            .toDouble();
        if (clamped != _lyricsFontSize) {
          _lyricsFontSize = clamped;
          changed = true;
        }
      }
    }

    if (!_lyricsLineGapDirty) {
      final savedLineGap = prefs.getDouble(_lyricsLineGapPrefsKey);
      if (savedLineGap != null && savedLineGap.isFinite) {
        final clamped = savedLineGap
            .clamp(minLyricsLineGap, maxLyricsLineGap)
            .toDouble();
        if (clamped != _lyricsLineGap) {
          _lyricsLineGap = clamped;
          changed = true;
        }
      }
    }

    if (changed) {
      notifyListeners();
    }
  }

  Future<void> setTheme(AppThemeType type) async {
    if (_themeType == type) return;
    _themeType = type;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_themePrefsKey, type.toString().split('.').last);
  }

  /// Toggles tag column alignment mode in the desktop song table.
  Future<void> setTagAlignmentEnabled(bool enabled) async {
    if (_tagAlignmentEnabled == enabled) return;
    _tagAlignmentEnabled = enabled;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_tagAlignmentPrefsKey, enabled);
  }

  /// Updates the desktop detail drawer width, optionally persisting immediately.
  Future<void> setDetailDrawerWidth(double width, {bool persist = true}) async {
    if (!width.isFinite) return;
    final clamped = width
        .clamp(minDetailDrawerWidth, maxDetailDrawerWidth)
        .toDouble();
    _detailDrawerWidthDirty = true;
    final changed = (clamped - _detailDrawerWidth).abs() >= 0.5;
    if (changed) {
      _detailDrawerWidth = clamped;
      notifyListeners();
    }
    if (persist) {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble(_detailDrawerWidthPrefsKey, _detailDrawerWidth);
    }
  }

  Future<void> setLyricsFontSize(double size) async {
    if (!size.isFinite) return;
    final clamped = size.clamp(minLyricsFontSize, maxLyricsFontSize).toDouble();
    _lyricsFontSizeDirty = true;
    if ((clamped - _lyricsFontSize).abs() < 0.05) return;
    _lyricsFontSize = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_lyricsFontSizePrefsKey, clamped);
  }

  Future<void> setLyricsLineGap(double gap) async {
    if (!gap.isFinite) return;
    final clamped = gap.clamp(minLyricsLineGap, maxLyricsLineGap).toDouble();
    _lyricsLineGapDirty = true;
    if ((clamped - _lyricsLineGap).abs() < 0.05) return;
    _lyricsLineGap = clamped;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setDouble(_lyricsLineGapPrefsKey, clamped);
  }

  Future<void> resetLyricsTypography() async {
    _lyricsFontSizeDirty = true;
    _lyricsLineGapDirty = true;
    final changed = hasCustomLyricsTypography;
    _lyricsFontSize = defaultLyricsFontSize;
    _lyricsLineGap = defaultLyricsLineGap;
    if (changed) {
      notifyListeners();
    }
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_lyricsFontSizePrefsKey);
    await prefs.remove(_lyricsLineGapPrefsKey);
  }

  ThemeData get themeData => buildAetheriaThemeData(currentTheme);
}

