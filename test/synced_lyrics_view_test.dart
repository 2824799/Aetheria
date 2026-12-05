import 'package:aetheria/core/providers/audio_player_provider.dart';
import 'package:aetheria/core/providers/ui_theme_provider.dart';
import 'package:aetheria/features/player/ui/lyrics/lyrics_synced_view.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _original = '''
[00:01.000]A bright morning
[00:02.000]Open the window
''';
const _translation = '''
[00:01.000]明亮的早晨
[00:02.000]打开窗户
''';

void main() {
  for (final embedded in <bool>[true, false]) {
    testWidgets('bilingual text shares one active lyric tile ($embedded)', (
      tester,
    ) async {
      final audio = _TestAudioPlayer();
      addTearDown(audio.dispose);
      await tester.pumpWidget(
        _view(
          audio,
          content: embedded ? '$_original\n$_translation' : _original,
          translation: embedded ? null : _translation,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(LyricLineTile), findsNWidgets(2));
      final firstTile = find.ancestor(
        of: find.text('A bright morning'),
        matching: find.byType(LyricLineTile),
      );
      expect(
        find.descendant(of: firstTile, matching: find.text('明亮的早晨')),
        findsOneWidget,
      );
      expect(tester.widget<LyricLineTile>(firstTile).active, isTrue);
      final verticalGap =
          tester.getTopLeft(find.text('明亮的早晨')).dy -
          tester.getTopLeft(find.text('A bright morning')).dy;
      expect(verticalGap, inExclusiveRange(0, 30));

      audio.setPosition(const Duration(milliseconds: 2500));
      await tester.pumpAndSettle();
      final secondTile = find.ancestor(
        of: find.text('Open the window'),
        matching: find.byType(LyricLineTile),
      );
      expect(tester.widget<LyricLineTile>(secondTile).active, isTrue);
      expect(
        find.descendant(of: secondTile, matching: find.text('打开窗户')),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('ticks within one lyric line do not rebuild its tiles', (
    tester,
  ) async {
    final audio = _TestAudioPlayer();
    addTearDown(audio.dispose);
    await tester.pumpWidget(_view(audio, content: _original));
    await tester.pumpAndSettle();
    final tile = tester.widget<LyricLineTile>(find.byType(LyricLineTile).first);
    audio.setPosition(const Duration(milliseconds: 1750));
    await tester.pump();
    expect(
      identical(
        tile,
        tester.widget<LyricLineTile>(find.byType(LyricLineTile).first),
      ),
      isTrue,
    );
    audio.setPosition(const Duration(milliseconds: 2250));
    await tester.pumpAndSettle();
    expect(
      tester.widget<LyricLineTile>(find.byType(LyricLineTile).last).active,
      isTrue,
    );
  });

  testWidgets('replacing lyric content refreshes the cached timeline', (
    tester,
  ) async {
    final audio = _TestAudioPlayer();
    addTearDown(audio.dispose);
    await tester.pumpWidget(_view(audio, content: _original));
    await tester.pumpAndSettle();
    expect(find.text('明亮的早晨'), findsNothing);

    await tester.pumpWidget(
      _view(audio, content: _original, translation: _translation),
    );
    await tester.pumpAndSettle();
    expect(find.text('明亮的早晨'), findsOneWidget);

    await tester.pumpWidget(
      _view(audio, content: '[00:01.000]Another sentence\n[00:01.000]另一句话'),
    );
    await tester.pumpAndSettle();
    expect(find.text('A bright morning'), findsNothing);
    expect(find.text('明亮的早晨'), findsNothing);
    expect(find.text('Another sentence'), findsOneWidget);
    expect(find.text('另一句话'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('blank line displays ellipsis when active', (
    tester,
  ) async {
    final audio = _TestAudioPlayer();
    addTearDown(audio.dispose);
    const lrc = '''
[00:01.000]First line
[00:02.000]
[00:03.000]Third line
''';
    await tester.pumpWidget(_view(audio, content: lrc));
    await tester.pumpAndSettle();
    audio.setPosition(const Duration(milliseconds: 2200));
    await tester.pumpAndSettle();
    expect(find.text('···'), findsOneWidget);
  });

  testWidgets('line spacing is tight and compact without excessive padding', (
    tester,
  ) async {
    final audio = _TestAudioPlayer();
    addTearDown(audio.dispose);
    await tester.pumpWidget(_view(audio, content: _original));
    await tester.pumpAndSettle();
    final listView = tester.widget<ListView>(find.byType(ListView));
    expect(listView.itemExtent, lessThanOrEqualTo(45.0));
  });

  testWidgets(
    'scrolling away keeps seek guide open without auto-recycling until user taps upper/lower area',
    (tester) async {
      final audio = _TestAudioPlayer();
      addTearDown(audio.dispose);
      const manyLines = '''
[00:01.000]Line 1
[00:02.000]Line 2
[00:03.000]Line 3
[00:04.000]Line 4
[00:05.000]Line 5
[00:06.000]Line 6
[00:07.000]Line 7
[00:08.000]Line 8
''';
      await tester.pumpWidget(
        _view(audio, content: manyLines, allowSeekGuide: true),
      );
      await tester.pumpAndSettle();

      // Initially no seek guide
      expect(find.byType(LyricSeekGuideOverlay), findsNothing);

      // Scroll down
      await tester.drag(find.byType(ListView), const Offset(0, -60));
      await tester.pumpAndSettle();
      expect(find.byType(LyricSeekGuideOverlay), findsOneWidget);

      // Scroll AGAIN while seek guide is already visible - MUST NOT GET STUCK!
      final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
      final offsetBefore = scrollable.position.pixels;
      await tester.drag(find.byType(ListView), const Offset(0, -60));
      await tester.pumpAndSettle();
      final offsetAfter = scrollable.position.pixels;
      expect(offsetAfter, greaterThan(offsetBefore));

      // Wait 3 seconds - should NOT auto-recycle!
      await tester.pump(const Duration(seconds: 3));
      expect(find.byType(LyricSeekGuideOverlay), findsOneWidget);

      // Tap top area above center line
      final listTop = tester.getTopLeft(find.byType(ListView));
      await tester.tapAt(listTop + const Offset(100, 20));
      await tester.pumpAndSettle();

      // Guide should now be recycled
      expect(find.byType(LyricSeekGuideOverlay), findsNothing);

      // Scroll again
      await tester.drag(find.byType(ListView), const Offset(0, -60));
      await tester.pumpAndSettle();
      expect(find.byType(LyricSeekGuideOverlay), findsOneWidget);

      // Scroll AGAIN while guide is visible
      await tester.drag(find.byType(ListView), const Offset(0, -40));
      await tester.pumpAndSettle();

      // Tap bottom area below center line
      final listBottom = tester.getBottomLeft(find.byType(ListView));
      await tester.tapAt(listBottom + const Offset(100, -20));
      await tester.pumpAndSettle();

      // Guide should be recycled again
      expect(find.byType(LyricSeekGuideOverlay), findsNothing);

      // Scroll once more and test seeking with the play button
      await tester.drag(find.byType(ListView), const Offset(0, -60));
      await tester.pumpAndSettle();
      expect(find.byType(LyricSeekGuideOverlay), findsOneWidget);

      final playButton = find.byIcon(Icons.play_arrow);
      expect(playButton, findsOneWidget);
      await tester.tap(playButton);
      await tester.pumpAndSettle();

      expect(find.byType(LyricSeekGuideOverlay), findsNothing);

      // Scroll again to show the guide
      await tester.drag(find.byType(ListView), const Offset(0, -60));
      await tester.pumpAndSettle();
      expect(find.byType(LyricSeekGuideOverlay), findsOneWidget);

      // Drag starting exactly from the center (over the dashed line) - MUST scroll freely without getting stuck!
      final centerPoint = tester.getCenter(find.byType(ListView));
      final offsetBeforeCenterDrag = scrollable.position.pixels;
      await tester.dragFrom(centerPoint, const Offset(0, -50));
      await tester.pumpAndSettle();
      expect(scrollable.position.pixels, greaterThan(offsetBeforeCenterDrag));
    },
  );

  testWidgets(
    'mouse wheel scrolls smoothly across frames and typography popover updates & persists font size and line gap',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final audio = _TestAudioPlayer();
      final theme = UIThemeProvider();
      addTearDown(audio.dispose);
      addTearDown(theme.dispose);
      final manyLines = List.generate(
        40,
        (i) => '[00:${(i + 1).toString().padLeft(2, '0')}.000]Lyric line $i',
      ).join('\n');

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AudioPlayerProvider>.value(value: audio),
            ChangeNotifierProvider<UIThemeProvider>.value(value: theme),
          ],
          child: MaterialApp(
            theme: theme.themeData,
            home: Scaffold(
              body: SizedBox(
                width: 420,
                height: 520,
                child: SyncedLyricsView(
                  content: manyLines,
                  offsetMs: 0,
                  cfg: AppThemeConfig.pink,
                  allowSeekGuide: true,
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Mouse wheel produces smooth multi-frame motion instead of a single jump.
      final listCenter = tester.getCenter(find.byType(ListView));
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(pointer.hover(listCenter));
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, 120)));
      await tester.pump();
      final scrollable = tester.state<ScrollableState>(find.byType(Scrollable));
      final firstFrame = scrollable.position.pixels;
      await tester.pump(const Duration(milliseconds: 40));
      final midFrame = scrollable.position.pixels;
      await tester.pumpAndSettle();
      final settled = scrollable.position.pixels;
      expect(midFrame, greaterThan(firstFrame));
      expect(settled, greaterThan(midFrame));

      // Open bottom-right typography popover and adjust font size + line spacing.
      final initialExtent =
          tester.widget<ListView>(find.byType(ListView)).itemExtent!;
      await tester.tap(find.byKey(const ValueKey('lyrics-typography-button')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('lyrics-typography-popover')),
        findsOneWidget,
      );

      final sliders = find.descendant(
        of: find.byKey(const ValueKey('lyrics-typography-popover')),
        matching: find.byType(Slider),
      );
      expect(sliders, findsNWidgets(2));
      await tester.drag(sliders.at(0), const Offset(120, 0));
      await tester.pumpAndSettle();
      await tester.drag(sliders.at(1), const Offset(120, 0));
      await tester.pumpAndSettle();

      expect(theme.lyricsFontSize, greaterThan(UIThemeProvider.defaultLyricsFontSize));
      expect(theme.lyricsLineGap, greaterThan(UIThemeProvider.defaultLyricsLineGap));
      expect(
        tester.widget<ListView>(find.byType(ListView)).itemExtent!,
        greaterThan(initialExtent + 12),
      );

      // Persists across restarts.
      final restoredTheme = UIThemeProvider();
      addTearDown(restoredTheme.dispose);
      await tester.pump(const Duration(milliseconds: 50));
      expect(restoredTheme.lyricsFontSize, closeTo(theme.lyricsFontSize, 0.1));
      expect(restoredTheme.lyricsLineGap, closeTo(theme.lyricsLineGap, 0.1));

      // Reset returns to defaults cleanly.
      await tester.tap(find.text('重置'));
      await tester.pumpAndSettle();
      expect(theme.lyricsFontSize, UIThemeProvider.defaultLyricsFontSize);
      expect(theme.lyricsLineGap, UIThemeProvider.defaultLyricsLineGap);
    },
  );
}

Widget _view(
  AudioPlayerProvider audio, {
  required String content,
  String? translation,
  bool allowSeekGuide = false,
}) {
  return ChangeNotifierProvider<AudioPlayerProvider>.value(
    value: audio,
    child: MaterialApp(
      theme: buildAetheriaThemeData(AppThemeConfig.pink),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 560,
            height: 420,
            child: SyncedLyricsView(
              content: content,
              translation: translation,
              offsetMs: 0,
              cfg: AppThemeConfig.pink,
              compact: true,
              allowSeekGuide: allowSeekGuide,
            ),
          ),
        ),
      ),
    ),
  );
}

class _TestAudioPlayer extends ChangeNotifier implements AudioPlayerProvider {
  @override
  final ValueNotifier<Duration> positionListenable = ValueNotifier(
    const Duration(milliseconds: 1500),
  );

  @override
  Duration get currentPosition => positionListenable.value;

  void setPosition(Duration position) {
    positionListenable.value = position;
  }

  @override
  Future<void> seek(Duration position) async {
    setPosition(position);
  }

  @override
  void dispose() {
    positionListenable.dispose();
    super.dispose();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
