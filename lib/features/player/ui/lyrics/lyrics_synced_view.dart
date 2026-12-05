import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import 'package:aetheria/core/providers/audio_player_provider.dart';
import 'package:aetheria/core/providers/ui_theme_provider.dart';
import 'package:aetheria/core/widgets/aether_button.dart';
import 'package:aetheria/core/widgets/aether_icon_button.dart';
import 'package:aetheria/core/widgets/aether_slider.dart';
import 'package:aetheria/core/widgets/aether_surface.dart';
import 'package:aetheria/features/library/ui/song_table/song_table_scroll_controller.dart';
import 'package:aetheria/features/lyrics/lyric_timeline.dart';
import 'package:aetheria/features/player/ui/lyrics/lyrics_shared.dart';

class SyncedLyricsView extends StatefulWidget {
  const SyncedLyricsView({
    super.key,
    required this.content,
    required this.offsetMs,
    required this.cfg,
    this.translation,
    this.compact = false,
    this.allowSeekGuide = true,
  });

  final String content;
  final String? translation;
  final int offsetMs;
  final AppThemeConfig cfg;
  final bool compact;
  final bool allowSeekGuide;

  @override
  State<SyncedLyricsView> createState() => _SyncedLyricsViewState();
}

class _SyncedLyricsViewState extends State<SyncedLyricsView> {
  static const Object _typographyTapGroup = Object();

  final SongTableScrollController _controller = SongTableScrollController();
  late LyricTimeline _timeline;
  Offset? _pointerDownPos;
  DateTime? _pointerDownTime;
  int _lastActiveIndex = -1;
  double _lastLineExtent = 0;
  bool _guideVisible = false;
  bool _autoScrolling = false;
  int _autoScrollSeq = 0;
  bool _typographyOpen = false;
  ValueListenable<Duration>? _position;
  bool _visible = true;

  bool get _hasTranslation =>
      _timeline.translationByTime.isNotEmpty ||
      _timeline.lines.any(
        (l) => l.translation != null && l.translation!.isNotEmpty,
      );

  double _computeLineExtent({
    required double fontSize,
    required double lineGap,
  }) {
    final primaryHeight = fontSize * 1.42;
    if (_hasTranslation) {
      final translationSize = math.max(10.0, fontSize * 0.85);
      return primaryHeight + translationSize * 1.25 + 4.0 + lineGap;
    }
    return primaryHeight + lineGap;
  }

  @override
  void initState() {
    super.initState();
    _parseTimeline();
  }

  @override
  void didUpdateWidget(covariant SyncedLyricsView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.content != widget.content ||
        oldWidget.translation != widget.translation) {
      _parseTimeline();
      _lastActiveIndex = -1;
      _guideVisible = false;
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = TickerMode.valuesOf(context).enabled;
    final position = context.read<AudioPlayerProvider>().positionListenable;
    if (!identical(position, _position)) {
      _position?.removeListener(_onPositionChanged);
      _position = position..addListener(_onPositionChanged);
    }
  }

  int get _activeIndex => _timeline.hasTimedLines
      ? LyricTimeline.activeLineIndex(
          _timeline.lines,
          (_position?.value.inMilliseconds ?? 0) + widget.offsetMs,
        )
      : -1;

  void _onPositionChanged() {
    if (mounted && _visible && _activeIndex != _lastActiveIndex) {
      setState(() {});
    }
  }

  void _parseTimeline() {
    _timeline = LyricTimeline.parse(
      content: widget.content,
      translation: widget.translation,
    );
  }

  @override
  void dispose() {
    _position?.removeListener(_onPositionChanged);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final timeline = _timeline;
    final lines = timeline.lines;
    final timed = timeline.hasTimedLines;
    if (lines.isEmpty) {
      return Center(
        child: Text(
          '暂无歌词',
          style: AetherType.bodyStyle(widget.cfg.textSecondary),
        ),
      );
    }

    final themeProvider = context.read<UIThemeProvider?>();
    final typography = context
        .select<UIThemeProvider?, ({double fontSize, double lineGap})>(
          (theme) => (
            fontSize:
                theme?.lyricsFontSize ?? UIThemeProvider.defaultLyricsFontSize,
            lineGap:
                theme?.lyricsLineGap ?? UIThemeProvider.defaultLyricsLineGap,
          ),
        );
    final baseFontSize = widget.compact
        ? math.max(10.0, typography.fontSize - 1.0)
        : typography.fontSize;
    final effectiveLineGap = widget.compact
        ? math.max(2.0, typography.lineGap - 2.0)
        : typography.lineGap;
    final lineExtent = _computeLineExtent(
      fontSize: baseFontSize,
      lineGap: effectiveLineGap,
    );
    final lineExtentChanged =
        _lastLineExtent > 0 && (lineExtent - _lastLineExtent).abs() >= 0.5;
    _lastLineExtent = lineExtent;
    _controller.smoothWheel = !AetherMotion.reduce(context);

    final activeIndex = _activeIndex;
    final activeChanged = activeIndex != _lastActiveIndex;
    _lastActiveIndex = activeIndex;
    if ((activeChanged || lineExtentChanged) && !_guideVisible) {
      final snapOnly = lineExtentChanged && !activeChanged;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_controller.hasClients || activeIndex < 0) {
          return;
        }
        _autoScrollToIndex(activeIndex, lineExtent, snap: snapOnly);
      });
    }

    return LayoutBuilder(
      builder: (context, constraints) {
        final centerHeight = math.max(34.0, lineExtent);
        final centerY = constraints.maxHeight / 2;
        final centerHalf = centerHeight / 2;

        return Stack(
          children: [
            Positioned.fill(
              child: Listener(
                behavior: HitTestBehavior.translucent,
                onPointerSignal: (event) => _controller.pointerKind = event.kind,
                onPointerDown: (event) {
                  _pointerDownPos = event.localPosition;
                  _pointerDownTime = DateTime.now();
                },
                onPointerUp: (event) {
                  if (!_guideVisible || _pointerDownPos == null) {
                    return;
                  }
                  final moved =
                      (event.localPosition - _pointerDownPos!).distance;
                  final elapsed = _pointerDownTime == null
                      ? Duration.zero
                      : DateTime.now().difference(_pointerDownTime!);
                  if (moved < 12 &&
                      elapsed < const Duration(milliseconds: 500)) {
                    final y = event.localPosition.dy;
                    if (y < centerY - centerHalf || y > centerY + centerHalf) {
                      _recycleToActivePosition();
                    }
                  }
                },
                child: MouseRegion(
                  cursor: _guideVisible
                      ? SystemMouseCursors.click
                      : MouseCursor.defer,
                  child: Stack(
                    children: [
                      NotificationListener<ScrollNotification>(
                        onNotification: (notification) {
                          if (!widget.allowSeekGuide || _autoScrolling) {
                            return false;
                          }
                          if (notification is ScrollStartNotification ||
                              notification is ScrollUpdateNotification) {
                            _showSeekGuide();
                          }
                          return false;
                        },
                        child: RepaintBoundary(
                          child: ListView.builder(
                            controller: _controller,
                            padding: EdgeInsets.symmetric(
                              horizontal: widget.compact ? 18 : 24,
                              vertical: math.max(
                                18,
                                constraints.maxHeight / 2 - lineExtent / 2,
                              ),
                            ),
                            itemExtent: lineExtent,
                            scrollCacheExtent: ScrollCacheExtent.pixels(
                              lineExtent * 3,
                            ),
                            addAutomaticKeepAlives: false,
                            itemCount: lines.length,
                            itemBuilder: (context, index) {
                              final line = lines[index];
                              final active = index == activeIndex;
                              final lineTranslation = timeline.translationFor(
                                line,
                              );
                              return LyricLineTile(
                                line: line,
                                translation: lineTranslation.isEmpty
                                    ? null
                                    : lineTranslation,
                                active: active,
                                cfg: widget.cfg,
                                compact: widget.compact,
                                fontSize: baseFontSize,
                              );
                            },
                          ),
                        ),
                      ),
                      if (widget.allowSeekGuide && _guideVisible)
                        Positioned(
                          top: math.max(0.0, centerY - centerHalf),
                          left: 0,
                          right: 0,
                          height: centerHeight,
                          child: LyricSeekGuideOverlay(
                            cfg: widget.cfg,
                            onSeek: timed
                                ? () => _seekToGuideLine(lines, lineExtent)
                                : null,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
            if (themeProvider != null) ...[
              if (_typographyOpen)
                Positioned(
                  right: AetherSpace.lg,
                  bottom: AetherSpace.lg + 44,
                  child: TapRegion(
                    groupId: _typographyTapGroup,
                    onTapOutside: (_) {
                      if (_typographyOpen) {
                        setState(() => _typographyOpen = false);
                      }
                    },
                    child: _LyricsTypographyPopover(
                      cfg: widget.cfg,
                      fontSize: typography.fontSize,
                      lineGap: typography.lineGap,
                      hasCustom: themeProvider.hasCustomLyricsTypography,
                      onFontSizeChanged: (value) =>
                          unawaited(themeProvider.setLyricsFontSize(value)),
                      onLineGapChanged: (value) =>
                          unawaited(themeProvider.setLyricsLineGap(value)),
                      onReset: () =>
                          unawaited(themeProvider.resetLyricsTypography()),
                    ),
                  ),
                ),
              Positioned(
                right: AetherSpace.lg,
                bottom: AetherSpace.lg,
                child: TapRegion(
                  groupId: _typographyTapGroup,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: widget.cfg.bgElevated,
                      shape: BoxShape.circle,
                      border: Border.all(
                        color: _typographyOpen
                            ? widget.cfg.accent.withValues(alpha: 0.6)
                            : widget.cfg.borderSubtle,
                      ),
                      boxShadow: [
                        BoxShadow(
                          color: widget.cfg.scrim.withValues(alpha: 0.14),
                          blurRadius: 10,
                          offset: const Offset(0, 3),
                        ),
                      ],
                    ),
                    child: AetherIconButton(
                      key: const ValueKey('lyrics-typography-button'),
                      icon: Icons.text_fields_rounded,
                      size: 36,
                      iconSize: AetherIconSize.md,
                      color: _typographyOpen
                          ? widget.cfg.accent
                          : widget.cfg.textSecondary,
                      selected: _typographyOpen,
                      tooltip: '歌词字体与行距',
                      onPressed: () {
                        setState(() => _typographyOpen = !_typographyOpen);
                      },
                    ),
                  ),
                ),
              ),
            ],
          ],
        );
      },
    );
  }

  void _autoScrollToIndex(int index, double lineExtent, {bool snap = false}) {
    if (!_controller.hasClients) {
      return;
    }
    final target = math.max(0.0, index * lineExtent);
    final clamped = math.min(target, _controller.position.maxScrollExtent);
    if (snap || AetherMotion.reduce(context)) {
      _autoScrollSeq++;
      _autoScrolling = true;
      try {
        _controller.jumpTo(clamped);
      } finally {
        _autoScrolling = false;
      }
      return;
    }
    final seq = ++_autoScrollSeq;
    _autoScrolling = true;
    _controller
        .animateTo(
          clamped,
          duration: AetherMotion.duration(context, AetherMotion.panel),
          curve: AetherMotion.out,
        )
        .whenComplete(() {
          if (seq == _autoScrollSeq) {
            _autoScrolling = false;
          }
        });
  }

  void _showSeekGuide() {
    if (!_guideVisible) {
      setState(() {
        _guideVisible = true;
      });
    }
  }

  void _recycleToActivePosition() {
    if (!_guideVisible) {
      return;
    }
    setState(() {
      _guideVisible = false;
      _lastActiveIndex = -1;
    });
  }

  int _centerLineIndex(int count, double lineExtent) {
    if (!_controller.hasClients || count == 0 || lineExtent <= 0) {
      return 0;
    }
    final raw = (_controller.offset / lineExtent).round();
    return raw.clamp(0, count - 1);
  }

  Future<void> _seekToGuideLine(
    List<LyricLine> lines,
    double lineExtent,
  ) async {
    final index = _centerLineIndex(lines.length, lineExtent);
    final target = lines[index].timeMs;
    if (target == null) {
      return;
    }
    final seekMs = math.max(0, target - widget.offsetMs);
    await context.read<AudioPlayerProvider>().seek(
      Duration(milliseconds: seekMs),
    );
    if (!mounted) {
      return;
    }
    setState(() {
      _guideVisible = false;
      _lastActiveIndex = -1;
    });
  }
}

class _LyricsTypographyPopover extends StatelessWidget {
  const _LyricsTypographyPopover({
    required this.cfg,
    required this.fontSize,
    required this.lineGap,
    required this.hasCustom,
    required this.onFontSizeChanged,
    required this.onLineGapChanged,
    required this.onReset,
  });

  final AppThemeConfig cfg;
  final double fontSize;
  final double lineGap;
  final bool hasCustom;
  final ValueChanged<double> onFontSizeChanged;
  final ValueChanged<double> onLineGapChanged;
  final VoidCallback onReset;

  @override
  Widget build(BuildContext context) {
    return AetherSurface(
      key: const ValueKey('lyrics-typography-popover'),
      level: AetherSurfaceLevel.overlay,
      borderRadius: BorderRadius.circular(AetherRadius.lg),
      padding: const EdgeInsets.fromLTRB(
        AetherSpace.lg,
        AetherSpace.md,
        AetherSpace.lg,
        AetherSpace.md,
      ),
      child: SizedBox(
        width: 248,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Text(
                  '歌词排版',
                  style: AetherType.labelStyle(cfg.textPrimary),
                ),
                const Spacer(),
                if (hasCustom)
                  AetherButton.ghost(
                    label: '重置',
                    size: AetherButtonSize.sm,
                    onPressed: onReset,
                  ),
              ],
            ),
            const SizedBox(height: AetherSpace.xs),
            _TypographySliderRow(
              cfg: cfg,
              label: '字体大小',
              valueText: '${fontSize.round()} px',
              value: fontSize,
              min: UIThemeProvider.minLyricsFontSize,
              max: UIThemeProvider.maxLyricsFontSize,
              divisions:
                  (UIThemeProvider.maxLyricsFontSize -
                          UIThemeProvider.minLyricsFontSize)
                      .round(),
              onChanged: onFontSizeChanged,
            ),
            _TypographySliderRow(
              cfg: cfg,
              label: '行间距',
              valueText: '${lineGap.round()} px',
              value: lineGap,
              min: UIThemeProvider.minLyricsLineGap,
              max: UIThemeProvider.maxLyricsLineGap,
              divisions:
                  (UIThemeProvider.maxLyricsLineGap -
                          UIThemeProvider.minLyricsLineGap)
                      .round(),
              onChanged: onLineGapChanged,
            ),
          ],
        ),
      ),
    );
  }
}

class _TypographySliderRow extends StatelessWidget {
  const _TypographySliderRow({
    required this.cfg,
    required this.label,
    required this.valueText,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.onChanged,
  });

  final AppThemeConfig cfg;
  final String label;
  final String valueText;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AetherSpace.xxs),
      child: Row(
        children: [
          SizedBox(
            width: 54,
            child: Text(
              label,
              style: AetherType.captionStyle(cfg.textSecondary),
            ),
          ),
          Expanded(
            child: AetherSlider(
              value: value.clamp(min, max).toDouble(),
              min: min,
              max: max,
              divisions: divisions,
              onChanged: onChanged,
            ),
          ),
          const SizedBox(width: AetherSpace.xs),
          SizedBox(
            width: 42,
            child: Text(
              valueText,
              textAlign: TextAlign.end,
              style: AetherType.captionStyle(cfg.textPrimary).copyWith(
                fontWeight: FontWeight.w600,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class LyricLineTile extends StatelessWidget {
  const LyricLineTile({
    super.key,
    required this.line,
    required this.translation,
    required this.active,
    required this.cfg,
    required this.compact,
    this.fontSize,
  });

  final LyricLine line;
  final String? translation;
  final bool active;
  final AppThemeConfig cfg;
  final bool compact;
  final double? fontSize;

  @override
  Widget build(BuildContext context) {
    final baseFontSize =
        fontSize ?? (compact ? AetherType.bodySm : AetherType.body);
    final translationFontSize = math.max(10.0, baseFontSize * 0.85);
    // Keep fontSize constant across active/inactive transitions and emphasize
    // the active line via GPU-accelerated scale + weight/color. Animating
    // TextStyle.fontSize re-layouts and re-rasterizes CJK glyphs every frame.
    final baseStyle = TextStyle(
      color: active
          ? cfg.textPrimary
          : cfg.textSecondary.withValues(alpha: 0.72),
      fontSize: baseFontSize,
      fontWeight: active ? FontWeight.w700 : FontWeight.w400,
      fontFamilyFallback: lyricsFontFallback,
      height: 1.24,
    );
    final isBlank = line.text.trim().isEmpty;
    final textToShow = isBlank ? (active ? '···' : ' ') : line.text;

    return AnimatedScale(
      scale: active ? 1.12 : 1.0,
      duration: AetherMotion.duration(context, AetherMotion.fast),
      curve: AetherMotion.out,
      child: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              textToShow,
              textAlign: TextAlign.center,
              softWrap: true,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: baseStyle,
            ),
            if (translation != null && translation!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(
                  translation!,
                  textAlign: TextAlign.center,
                  softWrap: true,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: active
                        ? cfg.accent
                        : cfg.textSecondary.withValues(alpha: 0.55),
                    fontSize: translationFontSize,
                    fontWeight: active ? FontWeight.w600 : FontWeight.w400,
                    fontFamilyFallback: lyricsFontFallback,
                    height: 1.15,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class LyricSeekGuideOverlay extends StatelessWidget {
  const LyricSeekGuideOverlay({
    super.key,
    required this.cfg,
    required this.onSeek,
  });

  final AppThemeConfig cfg;
  final VoidCallback? onSeek;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Row(
        children: [
          const SizedBox(width: AetherSpace.xl + 2),
          Expanded(
            child: IgnorePointer(
              child: CustomPaint(
                painter: LyricDashedLinePainter(
                  cfg.accent.withValues(alpha: 0.55),
                ),
                child: const SizedBox(height: 1),
              ),
            ),
          ),
          const SizedBox(width: AetherSpace.md),
          Material(
            color: cfg.accent.withValues(alpha: 0.14),
            shape: const CircleBorder(),
            child: AetherIconButton(
              icon: Icons.play_arrow,
              size: 34,
              iconSize: AetherIconSize.lg,
              color: cfg.accent,
              tooltip: '从这里播放',
              onPressed: onSeek,
            ),
          ),
          const SizedBox(width: AetherSpace.lg),
        ],
      ),
    );
  }
}

class LyricDashedLinePainter extends CustomPainter {
  const LyricDashedLinePainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1;
    const dashWidth = 6.0;
    const dashGap = 5.0;
    var x = 0.0;
    while (x < size.width) {
      canvas.drawLine(
        Offset(x, 0),
        Offset(math.min(x + dashWidth, size.width), 0),
        paint,
      );
      x += dashWidth + dashGap;
    }
  }

  @override
  bool shouldRepaint(covariant LyricDashedLinePainter oldDelegate) {
    return oldDelegate.color != color;
  }
}
