import 'dart:async';
import 'dart:io';

import 'package:aetheria/core/providers/audio_player_provider.dart';
import 'package:aetheria/src/rust/audio/player.dart';
import 'package:aetheria/src/rust/frb_generated.dart';
import 'package:aetheria/src/rust/models/song.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _PlaybackApi extends Fake implements RustLibApi {
  var started = Completer<void>();
  var openGate = Completer<void>();
  final paths = <String>[];
  String? enginePath;
  PlaybackProgress nextProgress = const PlaybackProgress(
    positionSecs: 0,
    playbackRate: 1.0,
    finished: false,
  );
  double? lastPitch;
  String? lastAlgo;
  int defaultDeviceProbeCalls = 0;

  void reset() {
    started = Completer<void>();
    openGate = Completer<void>();
    paths.clear();
    enginePath = null;
    nextProgress = const PlaybackProgress(
      positionSecs: 0,
      playbackRate: 1.0,
      finished: false,
    );
    lastPitch = null;
    lastAlgo = null;
    defaultDeviceProbeCalls = 0;
  }

  @override
  Future<void> crateApiPlaybackConfigureHitsoundBank({String? seDir}) async {}

  @override
  Future<void> crateApiPlaybackUpdatePlaybackHitsound({
    String? chartPath,
    required bool enabled,
    required double volume,
    required int offsetMs,
  }) async {}

  @override
  Future<void> crateApiPlaybackStartPlayback({
    required String path,
    required double volume,
    required double pitch,
    required String algo,
    required String versionId,
    required double balanceStrength,
    String? chartPath,
    required bool hitsoundEnabled,
    required double hitsoundVolume,
    required int hitsoundOffsetMs,
  }) async {
    paths.add(path);
    if (!started.isCompleted) started.complete();
    await openGate.future;
    enginePath = path;
  }

  @override
  Future<void> crateApiPlaybackStopPlayback() async {
    enginePath = null;
  }

  @override
  Future<void> crateApiPlaybackSetPitch({
    required double pitch,
    required String algo,
  }) async {
    lastPitch = pitch;
    lastAlgo = algo;
  }

  @override
  Future<String> crateApiPlaybackGetDefaultOutputDeviceName() async {
    defaultDeviceProbeCalls++;
    return '';
  }

  @override
  Future<PlaybackProgress> crateApiPlaybackGetPlaybackProgress() async =>
      nextProgress;
}

class _Audio extends AudioPlayerProvider {
  @override
  Future<void> loadSettings() async {}

  @override
  Future<void> refreshAudioOutputInfo() async {}
}

Song _song(String id, {String? filepath, PhigrosSongMeta? phigros}) => Song(
  id: id,
  title: id,
  rating: 0,
  createdAt: '',
  tags: const [],
  phigros: phigros,
  versions: [
    AudioVersion(
      id: 'v-$id',
      songId: id,
      filepath: filepath ?? 'files/$id.wav',
      originalName: '$id.wav',
      duration: 180,
      fileSize: 10,
      isEnabled: true,
      isPrimary: true,
      metadataScanned: true,
    ),
  ],
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _PlaybackApi api;
  late _Audio audio;
  late Directory library;
  var disposed = false;

  setUpAll(() {
    api = _PlaybackApi();
    RustLib.initMock(api: api);
  });
  tearDownAll(RustLib.dispose);

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    api.reset();
    audio = _Audio();
    disposed = false;
    library = await Directory.systemTemp.createTemp('aetheria-player-test-');
    await Directory('${library.path}/files').create();
    for (final id in ['a', 'b', 'c']) {
      await File('${library.path}/files/$id.wav').writeAsBytes([0]);
    }
  });

  tearDown(() async {
    if (!api.openGate.isCompleted) api.openGate.complete();
    if (!disposed) audio.dispose();
    await Future<void>.delayed(Duration.zero);
    await library.delete(recursive: true);
  });

  test(
    'sync waits for an in-flight native open before releasing files',
    () async {
      final song = _song('a');
      final opening = audio.playSong(song, [song], library.path);
      await api.started.future;
      var stopped = false;
      final stopping = audio.stopForLibrarySync().then((_) => stopped = true);
      await Future<void>.delayed(Duration.zero);
      expect(stopped, isFalse);
      api.openGate.complete();
      await opening;
      await stopping;
      expect(api.enginePath, isNull);
      expect(audio.playingSong, isNull);
      expect(audio.isPlaying, isFalse);
    },
  );

  test('dispose stops a stream that finishes opening afterwards', () async {
    final song = _song('a');
    final opening = audio.playSong(song, [song], library.path);
    await api.started.future;
    audio.dispose();
    disposed = true;
    api.openGate.complete();
    await opening;
    await Future<void>.delayed(Duration.zero);
    expect(api.enginePath, isNull);
  });

  test('rapid skips open only the newest queued song', () async {
    final songs = [_song('a'), _song('b'), _song('c')];
    final first = audio.playSong(songs[0], songs, library.path);
    await api.started.future;
    final second = audio.playSong(songs[1], songs, library.path);
    final third = audio.playSong(songs[2], songs, library.path);
    api.openGate.complete();
    await Future.wait([first, second, third]);
    expect(api.paths, [
      '${library.path}/files/a.wav',
      '${library.path}/files/c.wav',
    ]);
    expect(api.enginePath, '${library.path}/files/c.wav');
    expect(audio.playingSong?.id, 'c');
    expect(audio.isPlaying, isTrue);
  });

  test(
    'playback confines synced paths to the managed audio directory',
    () async {
      final song = _song('a', filepath: '../../a.wav');
      api.openGate.complete();
      await audio.playSong(song, [song], library.path);
      expect(api.enginePath, '${library.path}/files/a.wav');
    },
  );

  test('drive-relative filenames never reach the audio engine', () async {
    final song = _song('a', filepath: 'C:a.wav');
    await expectLater(
      audio.playSong(song, [song], library.path),
      throwsFormatException,
    );
    expect(api.paths, isEmpty);
    expect(audio.isPlaying, isFalse);
  });

  test(
    'playbackRate reflects resample speed shifts and live progress updates',
    () async {
      final song = _song('a');
      api.openGate.complete();
      await audio.setPitchAlgorithm('resample');
      await audio.setPitchSemitones(12.0);
      await audio.setPitchEnabled(true);
      await audio.playSong(song, [song], library.path);

      expect(audio.playbackRate, closeTo(2.0, 0.001));

      api.nextProgress = const PlaybackProgress(
        positionSecs: 18.0,
        playbackRate: 1.7818,
        finished: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 130));

      expect(audio.currentPosition, const Duration(seconds: 18));
      expect(audio.playbackRate, closeTo(1.7818, 0.001));
    },
  );

  test(
    'position persistence throttles steady playback and flushes on lifecycle flush',
    () async {
      final song = _song('a');
      api.openGate.complete();
      await audio.playSong(song, [song], library.path);

      if (Platform.isLinux) {
        expect(api.defaultDeviceProbeCalls, 0);
      }

      final prefs = await SharedPreferences.getInstance();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(prefs.getInt('aetheria-playback-position-ms'), 0);

      for (final sec in [1.2, 2.3, 4.1]) {
        api.nextProgress = PlaybackProgress(
          positionSecs: sec,
          playbackRate: 1.0,
          finished: false,
        );
        await Future<void>.delayed(const Duration(milliseconds: 120));
      }
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(audio.currentPosition, const Duration(milliseconds: 4100));
      expect(prefs.getInt('aetheria-playback-position-ms'), 0);

      api.nextProgress = const PlaybackProgress(
        positionSecs: 5.4,
        playbackRate: 1.0,
        finished: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 130));
      expect(prefs.getInt('aetheria-playback-position-ms'), 5400);

      api.nextProgress = const PlaybackProgress(
        positionSecs: 7.2,
        playbackRate: 1.0,
        finished: false,
      );
      await Future<void>.delayed(const Duration(milliseconds: 130));
      expect(prefs.getInt('aetheria-playback-position-ms'), 5400);

      await audio.flushPersistedPosition();
      expect(prefs.getInt('aetheria-playback-position-ms'), 7200);
      if (Platform.isLinux) {
        expect(api.defaultDeviceProbeCalls, 0);
      }
    },
  );

  test(
    'restores playMode, queue, playback position, and independent detail pane state across restarts',
    () async {
      final songs = [_song('a'), _song('b'), _song('c')];
      api.openGate.complete();

      await audio.playSong(songs[0], [songs[2], songs[0]], library.path);
      audio.togglePlayMode(); // list -> shuffle
      audio.setActiveSong(songs[1]);
      audio.setDetailOpen(true);
      audio.setActiveTab('versions');
      await audio.flushPendingPersistence();

      final restored = _Audio();
      addTearDown(restored.dispose);
      await restored.restorePlaybackState(songs, library.path);

      expect(restored.playMode, PlayMode.shuffle);
      expect(restored.playingSong?.id, 'a');
      expect(restored.playingVersion?.id, 'v-a');
      expect(restored.currentQueue.map((s) => s.id), ['c', 'a']);
      expect(restored.activeSong?.id, 'b');
      expect(restored.isDetailOpen, isTrue);
      expect(restored.activeTab, 'versions');

      // Disposing an untouched instance before restore must not wipe prefs.
      final earlyClosed = _Audio();
      earlyClosed.dispose();
      await Future<void>.delayed(Duration.zero);

      final restoredAgain = _Audio();
      addTearDown(restoredAgain.dispose);
      await restoredAgain.restorePlaybackState(songs, library.path);
      expect(restoredAgain.playingSong?.id, 'a');
      expect(restoredAgain.activeSong?.id, 'b');
      expect(restoredAgain.isDetailOpen, isTrue);
    },
  );

  test(
    'restores detail pane state even without an active playing track and handles missing songs or Phigros tabs',
    () async {
      final regular = _song('a');
      final phi = _song(
        'b',
        phigros: const PhigrosSongMeta(
          phigrosId: 'phi-b',
          chapter: 'Legacy',
          composer: 'Composer',
          illustrator: 'Illustrator',
          selectedDifficulty: 'IN',
          hitsoundMode: 'global',
          charts: [],
        ),
      );
      final songs = [regular, phi];

      audio.setActiveSong(phi);
      expect(audio.activeTab, 'phigros');
      // Explicitly switching a Phigros song to lyrics tab must survive reopen.
      audio.setActiveTab('lyrics');
      audio.setDetailOpen(true);
      await audio.flushPendingPersistence();

      final restored = _Audio();
      addTearDown(restored.dispose);
      await restored.restorePlaybackState(songs, library.path);
      expect(restored.playingSong, isNull);
      expect(restored.activeSong?.id, 'b');
      expect(restored.isDetailOpen, isTrue);
      expect(restored.activeTab, 'lyrics');

      // If the previously opened song vanished, close detail instead of breaking.
      final afterDelete = _Audio();
      addTearDown(afterDelete.dispose);
      await afterDelete.restorePlaybackState([regular], library.path);
      expect(afterDelete.activeSong, isNull);
      expect(afterDelete.isDetailOpen, isFalse);
      expect(afterDelete.activeTab, 'lyrics');
    },
  );
}
