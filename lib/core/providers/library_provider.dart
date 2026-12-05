import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge_for_generated.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:aetheria/core/utils/tag_ordering.dart';
import 'package:aetheria/src/rust/api/music.dart' as music;
import 'package:aetheria/src/rust/models/song.dart';
import 'package:aetheria/src/rust/models/playlist.dart';

bool _isAsciiDigit(int codeUnit) => codeUnit >= 0x30 && codeUnit <= 0x39;

/// Compares text using Windows Explorer-style natural ordering.
///
/// Numeric runs are compared by value, so "Track 2" precedes "Track 10".
/// The implementation lives in Dart so every supported platform presents the
/// same order instead of relying on platform-specific native comparators.
int explorerStyleCompare(String left, String right) {
  var leftIndex = 0;
  var rightIndex = 0;
  var numericFormattingOrder = 0;

  while (leftIndex < left.length && rightIndex < right.length) {
    final leftIsDigit = _isAsciiDigit(left.codeUnitAt(leftIndex));
    final rightIsDigit = _isAsciiDigit(right.codeUnitAt(rightIndex));

    if (leftIsDigit && rightIsDigit) {
      final leftStart = leftIndex;
      final rightStart = rightIndex;
      while (leftIndex < left.length &&
          _isAsciiDigit(left.codeUnitAt(leftIndex))) {
        leftIndex += 1;
      }
      while (rightIndex < right.length &&
          _isAsciiDigit(right.codeUnitAt(rightIndex))) {
        rightIndex += 1;
      }

      var leftSignificantStart = leftStart;
      var rightSignificantStart = rightStart;
      while (leftSignificantStart < leftIndex - 1 &&
          left.codeUnitAt(leftSignificantStart) == 0x30) {
        leftSignificantStart += 1;
      }
      while (rightSignificantStart < rightIndex - 1 &&
          right.codeUnitAt(rightSignificantStart) == 0x30) {
        rightSignificantStart += 1;
      }

      final leftSignificantLength = leftIndex - leftSignificantStart;
      final rightSignificantLength = rightIndex - rightSignificantStart;
      final lengthOrder = leftSignificantLength.compareTo(
        rightSignificantLength,
      );
      if (lengthOrder != 0) {
        return lengthOrder;
      }
      for (var index = 0; index < leftSignificantLength; index++) {
        final digitOrder = left
            .codeUnitAt(leftSignificantStart + index)
            .compareTo(right.codeUnitAt(rightSignificantStart + index));
        if (digitOrder != 0) {
          return digitOrder;
        }
      }

      if (numericFormattingOrder == 0) {
        numericFormattingOrder = (leftIndex - leftStart).compareTo(
          rightIndex - rightStart,
        );
      }
      continue;
    }

    if (leftIsDigit != rightIsDigit) {
      return leftIsDigit ? -1 : 1;
    }

    final leftStart = leftIndex;
    final rightStart = rightIndex;
    while (leftIndex < left.length &&
        !_isAsciiDigit(left.codeUnitAt(leftIndex))) {
      leftIndex += 1;
    }
    while (rightIndex < right.length &&
        !_isAsciiDigit(right.codeUnitAt(rightIndex))) {
      rightIndex += 1;
    }
    final textOrder = left
        .substring(leftStart, leftIndex)
        .toLowerCase()
        .compareTo(right.substring(rightStart, rightIndex).toLowerCase());
    if (textOrder != 0) {
      return textOrder;
    }
  }

  final remainingOrder = (left.length - leftIndex).compareTo(
    right.length - rightIndex,
  );
  if (remainingOrder != 0) {
    return remainingOrder;
  }
  if (numericFormattingOrder != 0) {
    return numericFormattingOrder;
  }
  return left.compareTo(right);
}

int _compareSongsLikeExplorer(Song left, Song right) {
  final titleOrder = explorerStyleCompare(left.title, right.title);
  if (titleOrder != 0) {
    return titleOrder;
  }
  final artistOrder = explorerStyleCompare(
    left.artist ?? '',
    right.artist ?? '',
  );
  if (artistOrder != 0) {
    return artistOrder;
  }
  return left.id.compareTo(right.id);
}

/// One file to import. A non-null [title] overrides what the file's tags say.
typedef SongImportRequest = ({String filepath, String? title, String? artist});

/// Outcome of an import batch, including per-file failure reasons and any
/// playlist that the imported songs were added to.
typedef SongImportReport = ({
  List<String> failures,
  int importedCount,
  Playlist? targetPlaylist,
  String? playlistError,
});

String _importFileBasename(String filepath) {
  return filepath.replaceAll('\\', '/').split('/').last;
}

String _expectedImportedTitle(SongImportRequest request, String baseName) {
  final raw = request.title ?? '';
  if (raw.trim().isNotEmpty) {
    return raw;
  }
  final dot = baseName.lastIndexOf('.');
  return dot > 0 ? baseName.substring(0, dot) : baseName;
}

int? _findUnusedMatch<T>(
  List<T> candidates,
  Set<int> used,
  bool Function(T item) predicate,
) {
  for (var i = 0; i < candidates.length; i++) {
    if (!used.contains(i) && predicate(candidates[i])) {
      return i;
    }
  }
  return null;
}

enum SongClipboardMode { copy, cut }

/// Songs picked up with copy/cut, waiting to be pasted into a playlist.
class SongClipboard {
  const SongClipboard({
    required this.mode,
    required this.songIds,
    this.sourcePlaylistId,
  });

  final SongClipboardMode mode;
  final List<String> songIds;
  final String? sourcePlaylistId;
}

Song _copySong(
  Song song, {
  required String? lyrics,
  required String? coverPath,
  List<Tag>? tags,
  PhigrosSongMeta? phigros,
}) {
  return Song(
    id: song.id,
    title: song.title,
    artist: song.artist,
    album: song.album,
    lyrics: lyrics,
    coverPath: coverPath,
    rating: song.rating,
    createdAt: song.createdAt,
    versions: song.versions,
    tags: tags ?? song.tags,
    phigros: phigros ?? song.phigros,
  );
}

enum SongListViewport { desktop, mobile }

class LibraryProvider extends ChangeNotifier {
  static const String _tagOrderPrefsKey = 'aetheria-tag-order-v1';
  static const String _activePlaylistPrefsKey = 'aetheria-active-playlist-v1';
  static const String _viewStatePrefsKey = 'aetheria-library-view-state-v1';
  static const String _scrollOffsetsPrefsKey =
      'aetheria-song-list-scroll-offsets-v1';
  static const String _filteredScopePrefix = 'filtered:';

  List<Song> songs = [];
  List<Tag> tags = [];
  List<Playlist> playlists = [];
  Set<String> songIdsWithLyrics = {};

  String? activePlaylistId;
  List<String> playlistSongIds = [];
  String? activePhigrosChapter;

  /// The currently selected playlist, or null when viewing all songs.
  Playlist? get activePlaylist => playlistById(activePlaylistId);

  /// The dedicated Phigros zone playlist if imported/created, else null.
  Playlist? get phigrosPlaylist {
    for (final playlist in playlists) {
      if (playlist.kind == 'phigros') return playlist;
    }
    return null;
  }

  /// Whether the user is currently browsing the Phigros zone playlist.
  bool get isPhigrosPlaylistActive => activePlaylist?.kind == 'phigros';

  /// Distinct chapter names across Phigros tracks in playlist order.
  List<String> get phigrosChapters {
    final chapters = <String>[];
    final seen = <String>{};
    for (final song in _phigrosBaseSongs()) {
      final ch = song.phigros?.chapter;
      if (ch != null && ch.isNotEmpty && seen.add(ch)) {
        chapters.add(ch);
      }
    }
    return chapters;
  }

  Iterable<Song> _phigrosBaseSongs() {
    final phiPl = phigrosPlaylist;
    if (phiPl != null && activePlaylistId == phiPl.id && playlistSongIds.isNotEmpty) {
      final byId = {for (final song in songs) song.id: song};
      return [
        for (final id in playlistSongIds)
          if (byId[id]?.phigros != null) byId[id]!,
      ];
    }
    return songs.where((song) => song.phigros != null);
  }

  /// Returns the playlist matching [id], or null if missing.
  Playlist? playlistById(String? id) {
    if (id == null) return null;
    for (final playlist in playlists) {
      if (playlist.id == id) return playlist;
    }
    return null;
  }

  String searchQuery = '';
  List<PlatformInt64> selectedTags = [];
  List<PlatformInt64> excludedTags = [];
  String filterMode = 'AND'; // 'AND' or 'OR'
  bool tagFilterExpanded = true;

  /// Whether any search text or tag include/exclude filter is currently active.
  bool get hasActiveFilters =>
      searchQuery.isNotEmpty ||
      selectedTags.isNotEmpty ||
      excludedTags.isNotEmpty;

  String libraryPath = '';

  /// True only while the very first load is running; later reloads keep the
  /// current list on screen instead of flashing a loading state.
  bool isLoading = true;
  String? error;
  SongClipboard? clipboard;

  bool _disposed = false;
  Completer<void>? _scanDone;
  bool get isRefreshingDatabase => _scanDone != null;
  int _pendingReplacements = 0;
  int refreshProgressCurrent = 0;
  int refreshProgressTotal = 0;
  String refreshProgressLabel = '';

  bool _hasLoaded = false;
  int _loadRequest = 0;
  int _playlistRequest = 0;
  bool _activePlaylistLoaded = false;
  bool _viewStateLoaded = false;
  bool _searchQueryDirty = false;
  bool _tagFiltersDirty = false;
  bool _filterModeDirty = false;
  bool _phigrosChapterDirty = false;
  bool _tagFilterExpandedDirty = false;
  int _viewStatePersistSeq = 0;
  Future<void>? _pendingActivePlaylistPersist;
  Future<void>? _pendingViewStatePersist;
  Future<void>? _pendingScrollPersist;
  String? _loadingPlaylistSongsId;
  final Map<SongListViewport, Map<String, double>> _songListScrollOffsets = {
    for (final viewport in SongListViewport.values) viewport: <String, double>{},
  };
  final Map<SongListViewport, Set<String>> _dirtyScrollScopes = {
    for (final viewport in SongListViewport.values) viewport: <String>{},
  };
  bool _scrollOffsetsLoaded = false;
  bool _scrollOffsetsDirty = false;
  Future<void>? _scrollOffsetsLoadFuture;
  int _scrollOffsetPersistSeq = 0;
  List<Song>? _displaySongsCache;
  TagOrderConfig _tagOrderConfig = const TagOrderConfig();
  bool _tagOrderLoaded = false;
  int _tagOrderRevision = 0;
  List<Tag>? _orderedTagsCache;
  List<Tag>? _orderedTagsCacheSource;
  int _orderedTagsCacheRevision = -1;

  /// Active priority order for tag categories and tags within each category.
  TagOrderConfig get tagOrderConfig => _tagOrderConfig;

  /// Increments whenever category or in-category tag priorities change.
  int get tagOrderRevision => _tagOrderRevision;

  /// Library tags sorted by category priority first, then tag priority.
  List<Tag> get orderedTags {
    final cached = _orderedTagsCache;
    if (cached != null &&
        identical(_orderedTagsCacheSource, tags) &&
        _orderedTagsCacheRevision == _tagOrderRevision) {
      return cached;
    }
    final sorted = _tagOrderConfig.sortTags(tags);
    _orderedTagsCacheSource = tags;
    _orderedTagsCacheRevision = _tagOrderRevision;
    return _orderedTagsCache = sorted;
  }

  /// Returns [song]'s tags sorted according to [tagOrderConfig].
  List<Tag> orderedTagsFor(Song song) => _tagOrderConfig.sortTags(song.tags);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  @override
  void notifyListeners() {
    if (_disposed) return;
    _displaySongsCache = null;
    _orderedTagsCache = null;
    super.notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Loading
  // ---------------------------------------------------------------------------

  Future<void> _ensureTagOrderLoaded() async {
    if (_tagOrderLoaded) return;
    _tagOrderLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_tagOrderPrefsKey);
      if (raw != null && raw.isNotEmpty) {
        _tagOrderConfig = TagOrderConfig.fromJson(jsonDecode(raw));
        _tagOrderRevision++;
      }
    } catch (_) {
      // Pure Dart unit tests may run without a Flutter binding or prefs mock.
    }
  }

  Future<void> _saveTagOrderToPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_tagOrderPrefsKey, jsonEncode(_tagOrderConfig.toJson()));
    } catch (_) {
      // Pure Dart unit tests may run without a Flutter binding or prefs mock.
    }
  }

  Future<void> _ensureActivePlaylistLoaded() async {
    if (_activePlaylistLoaded) return;
    _activePlaylistLoaded = true;
    if (activePlaylistId != null) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_activePlaylistPrefsKey);
      if (activePlaylistId == null && saved != null && saved.isNotEmpty) {
        activePlaylistId = saved;
      }
    } catch (_) {
      // Pure Dart unit tests may run without a Flutter binding or prefs mock.
    }
  }

  Future<void> _saveActivePlaylistToPrefs(
    String? playlistId, {
    int? request,
  }) {
    late final Future<void> future;
    future = () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (request != null && request != _playlistRequest) {
          return;
        }
        if (playlistId == null || playlistId.isEmpty) {
          await prefs.remove(_activePlaylistPrefsKey);
        } else {
          await prefs.setString(_activePlaylistPrefsKey, playlistId);
        }
      } catch (_) {
        // Pure Dart unit tests may run without a Flutter binding or prefs mock.
      } finally {
        if (identical(_pendingActivePlaylistPersist, future)) {
          _pendingActivePlaylistPersist = null;
        }
      }
    }();
    _pendingActivePlaylistPersist = future;
    return future;
  }

  static String _normalizeFilterMode(Object? raw) => raw == 'OR' ? 'OR' : 'AND';

  static List<PlatformInt64> _decodeTagIds(
    Object? raw, {
    Set<PlatformInt64>? exclude,
  }) {
    if (raw is! List) return <PlatformInt64>[];
    final seen = <PlatformInt64>{...?exclude};
    final result = <PlatformInt64>[];
    for (final entry in raw) {
      int? value;
      if (entry is int) {
        value = entry;
      } else if (entry is num && entry.toInt() == entry) {
        value = entry.toInt();
      } else if (entry is String) {
        value = int.tryParse(entry);
      }
      if (value == null) continue;
      final id = PlatformInt64Util.from(value);
      if (seen.add(id)) {
        result.add(id);
      }
    }
    return result;
  }

  Future<void> _ensureViewStateLoaded() async {
    if (_viewStateLoaded) return;
    _viewStateLoaded = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_viewStatePrefsKey);
      if (raw == null || raw.isEmpty) {
        return;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map) {
        return;
      }
      if (!_searchQueryDirty && searchQuery.isEmpty) {
        final savedQuery = decoded['searchQuery'];
        if (savedQuery is String) {
          searchQuery = savedQuery;
        }
      }
      if (!_tagFiltersDirty && selectedTags.isEmpty && excludedTags.isEmpty) {
        final restoredSelected = _decodeTagIds(decoded['selectedTags']);
        final restoredExcluded = _decodeTagIds(
          decoded['excludedTags'],
          exclude: restoredSelected.toSet(),
        );
        selectedTags = restoredSelected;
        excludedTags = restoredExcluded;
      }
      if (!_filterModeDirty) {
        filterMode = _normalizeFilterMode(decoded['filterMode']);
      }
      if (!_phigrosChapterDirty && activePhigrosChapter == null) {
        final savedChapter = decoded['activePhigrosChapter'];
        if (savedChapter is String && savedChapter.isNotEmpty) {
          activePhigrosChapter = savedChapter;
        }
      }
      if (!_tagFilterExpandedDirty) {
        final savedExpanded = decoded['tagFilterExpanded'];
        if (savedExpanded is bool) {
          tagFilterExpanded = savedExpanded;
        }
      }
    } catch (_) {
      // Pure Dart unit tests may run without a Flutter binding or prefs mock.
    }
  }

  String? _encodeViewState() {
    final chapter = activePhigrosChapter;
    final hasNonDefault =
        searchQuery.isNotEmpty ||
        selectedTags.isNotEmpty ||
        excludedTags.isNotEmpty ||
        filterMode != 'AND' ||
        (chapter != null && chapter.isNotEmpty) ||
        !tagFilterExpanded;
    if (!hasNonDefault) {
      return null;
    }
    return jsonEncode(<String, Object?>{
      'searchQuery': searchQuery,
      'selectedTags': [for (final id in selectedTags) id.toInt()],
      'excludedTags': [for (final id in excludedTags) id.toInt()],
      'filterMode': filterMode,
      'activePhigrosChapter': chapter,
      'tagFilterExpanded': tagFilterExpanded,
    });
  }

  Future<void> _persistViewState() {
    final seq = ++_viewStatePersistSeq;
    final payload = _encodeViewState();
    late final Future<void> future;
    future = () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (seq != _viewStatePersistSeq) {
          return;
        }
        if (payload == null) {
          await prefs.remove(_viewStatePrefsKey);
        } else {
          await prefs.setString(_viewStatePrefsKey, payload);
        }
      } catch (_) {
        // Pure Dart unit tests may run without a Flutter binding or prefs mock.
      } finally {
        if (identical(_pendingViewStatePersist, future)) {
          _pendingViewStatePersist = null;
        }
      }
    }();
    _pendingViewStatePersist = future;
    return future;
  }

  /// Flushes any dirty scroll offsets and awaits all in-flight session
  /// persistence writes (active playlist, filters/search, scroll offsets).
  Future<void> flushPendingPersistence() async {
    if (_scrollOffsetsDirty) {
      unawaited(persistSongListScrollOffsets());
    }
    final pending = <Future<void>>[
      ?_pendingActivePlaylistPersist,
      ?_pendingViewStatePersist,
      ?_pendingScrollPersist,
    ];
    if (pending.isNotEmpty) {
      await Future.wait(pending);
    }
  }

  /// Whether persisted song list scroll offsets have finished loading.
  bool get hasLoadedSongListScrollOffsets => _scrollOffsetsLoaded;

  /// True while [activePlaylistId]'s track IDs are still loading asynchronously.
  bool get isLoadingActivePlaylistSongs =>
      _loadingPlaylistSongsId != null &&
      _loadingPlaylistSongsId == activePlaylistId;

  String get _baseSongListScrollScope {
    final playlistId = activePlaylistId;
    if (playlistId == null) {
      return 'all';
    }
    if (isPhigrosPlaylistActive && activePhigrosChapter != null) {
      return 'playlist:$playlistId:$activePhigrosChapter';
    }
    return 'playlist:$playlistId';
  }

  String? get _activeFilterSignature {
    if (!hasActiveFilters) {
      return null;
    }
    final inc = [for (final id in selectedTags) id.toInt()]..sort();
    final exc = [for (final id in excludedTags) id.toInt()]..sort();
    return jsonEncode([filterMode, inc, exc, searchQuery]);
  }

  /// Scroll-offset persistence key for the current song list view.
  ///
  /// Unfiltered views use `'all'`, `'playlist:<id>'`, or
  /// `'playlist:<id>:<chapter>'`. Filtered views (search or tag filters active)
  /// use a separate canonical `'filtered:...'` scope so their scroll position
  /// persists across restarts without overwriting the unfiltered list position.
  String get songListScrollScope {
    final base = _baseSongListScrollScope;
    final filterSig = _activeFilterSignature;
    if (filterSig == null) {
      return base;
    }
    return '$_filteredScopePrefix${jsonEncode([base, filterSig])}';
  }

  static ({String base, String signature})? _parseFilteredScrollScope(
    String key,
  ) {
    if (!key.startsWith(_filteredScopePrefix)) {
      return null;
    }
    try {
      final decoded = jsonDecode(key.substring(_filteredScopePrefix.length));
      if (decoded is List &&
          decoded.length == 2 &&
          decoded[0] is String &&
          decoded[1] is String) {
        return (base: decoded[0] as String, signature: decoded[1] as String);
      }
    } catch (_) {
      // Malformed scope keys are treated as invalid and pruned.
    }
    return null;
  }

  /// Returns the saved scroll offset for [viewport] and [scope], or `0.0`.
  double savedSongListScrollOffset(SongListViewport viewport, String? scope) {
    if (scope == null) {
      return 0.0;
    }
    return _songListScrollOffsets[viewport]![scope] ?? 0.0;
  }

  /// Updates the in-memory scroll offset for [viewport] and [scope] without
  /// notifying listeners. Returns true when the stored value changed.
  bool recordSongListScrollOffset(
    SongListViewport viewport,
    String scope,
    double offset,
  ) {
    if (!offset.isFinite || offset < 0) {
      return false;
    }
    final normalized = offset <= 0.5 ? 0.0 : offset;
    final map = _songListScrollOffsets[viewport]!;
    final previous = map[scope] ?? 0.0;
    if ((previous - normalized).abs() < 0.5) {
      return false;
    }
    _dirtyScrollScopes[viewport]!.add(scope);
    _scrollOffsetsDirty = true;
    if (normalized == 0.0) {
      map.remove(scope);
    } else {
      map[scope] = normalized;
    }
    return true;
  }

  Future<void> ensureSongListScrollOffsetsLoaded() {
    if (_scrollOffsetsLoaded) {
      return Future<void>.value();
    }
    return _scrollOffsetsLoadFuture ??= _loadScrollOffsetsFromPrefs();
  }

  Future<void> _loadScrollOffsetsFromPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_scrollOffsetsPrefsKey);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final viewport in SongListViewport.values) {
            final bucket = decoded[viewport.name];
            if (bucket is! Map) continue;
            final target = _songListScrollOffsets[viewport]!;
            final dirty = _dirtyScrollScopes[viewport]!;
            for (final entry in bucket.entries) {
              final key = entry.key;
              final val = entry.value;
              if (key is String && val is num && !dirty.contains(key)) {
                final offset = val.toDouble();
                if (offset.isFinite && offset > 0.5) {
                  target[key] = offset;
                }
              }
            }
          }
        }
      }
    } catch (_) {
      // Pure Dart unit tests may run without a Flutter binding or prefs mock.
    } finally {
      _scrollOffsetsLoaded = true;
      _scrollOffsetsLoadFuture = null;
    }
  }

  String? _encodeScrollOffsets() {
    final encoded = <String, Object?>{};
    for (final viewport in SongListViewport.values) {
      final map = _songListScrollOffsets[viewport]!;
      if (map.isNotEmpty) {
        encoded[viewport.name] = Map<String, double>.from(map);
      }
    }
    return encoded.isEmpty ? null : jsonEncode(encoded);
  }

  Future<void> persistSongListScrollOffsets() {
    final seq = ++_scrollOffsetPersistSeq;
    _scrollOffsetsDirty = false;
    final payload = _encodeScrollOffsets();
    late final Future<void> future;
    future = () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        if (seq != _scrollOffsetPersistSeq) {
          return;
        }
        if (payload == null) {
          await prefs.remove(_scrollOffsetsPrefsKey);
        } else {
          await prefs.setString(_scrollOffsetsPrefsKey, payload);
        }
      } catch (_) {
        // Pure Dart unit tests may run without a Flutter binding or prefs mock.
      } finally {
        if (identical(_pendingScrollPersist, future)) {
          _pendingScrollPersist = null;
        }
      }
    }();
    _pendingScrollPersist = future;
    return future;
  }

  bool _matchesPlaylistId(String rest, String id) =>
      rest == id || rest.startsWith('$id:');

  bool _removePlaylistScrollScopesWhere(bool Function(String rest) shouldRemove) {
    const prefix = 'playlist:';
    var removedAny = false;
    for (final viewport in SongListViewport.values) {
      final map = _songListScrollOffsets[viewport]!;
      final keysToRemove = <String>[];
      for (final key in map.keys) {
        final String baseKey;
        if (key.startsWith(_filteredScopePrefix)) {
          final parsed = _parseFilteredScrollScope(key);
          if (parsed == null) {
            keysToRemove.add(key);
            continue;
          }
          baseKey = parsed.base;
        } else {
          baseKey = key;
        }
        if (baseKey.startsWith(prefix) &&
            shouldRemove(baseKey.substring(prefix.length))) {
          keysToRemove.add(key);
        }
      }
      for (final key in keysToRemove) {
        map.remove(key);
        _dirtyScrollScopes[viewport]!.add(key);
        removedAny = true;
      }
    }
    if (removedAny) {
      _scrollOffsetsDirty = true;
    }
    return removedAny;
  }

  bool _pruneStaleFilteredScrollOffsets() {
    final currentSig = _activeFilterSignature;
    var removedAny = false;
    for (final viewport in SongListViewport.values) {
      final map = _songListScrollOffsets[viewport]!;
      final keysToRemove = <String>[];
      for (final key in map.keys) {
        if (!key.startsWith(_filteredScopePrefix)) continue;
        final parsed = _parseFilteredScrollScope(key);
        if (parsed == null || parsed.signature != currentSig) {
          keysToRemove.add(key);
        }
      }
      for (final key in keysToRemove) {
        map.remove(key);
        _dirtyScrollScopes[viewport]!.add(key);
        removedAny = true;
      }
    }
    if (removedAny) {
      _scrollOffsetsDirty = true;
    }
    return removedAny;
  }

  bool _removePlaylistScrollOffsets(String playlistId) =>
      _removePlaylistScrollScopesWhere(
        (rest) => _matchesPlaylistId(rest, playlistId),
      );

  bool _pruneMissingPlaylistScrollOffsets(List<Playlist> validPlaylists) {
    final validIds = [for (final playlist in validPlaylists) playlist.id];
    return _removePlaylistScrollScopesWhere(
      (rest) => !validIds.any((id) => _matchesPlaylistId(rest, id)),
    );
  }

  Song _songWithSortedTags(Song song) {
    if (_tagOrderConfig.isSorted(song.tags)) {
      return song;
    }
    return _copySong(
      song,
      lyrics: song.lyrics,
      coverPath: song.coverPath,
      tags: _tagOrderConfig.sortTags(song.tags),
    );
  }

  List<Song> _songsWithSortedTags(List<Song> source) {
    return [for (final song in source) _songWithSortedTags(song)];
  }

  Future<void> loadLibrary() async {
    final request = ++_loadRequest;
    final firstLoad = !_hasLoaded;
    if (isLoading != firstLoad || error != null) {
      isLoading = firstLoad;
      error = null;
      notifyListeners();
    }

    try {
      if (!music.isLibraryInitialized()) {
        return;
      }

      await _ensureTagOrderLoaded();
      await _ensureActivePlaylistLoaded();
      await _ensureViewStateLoaded();
      await ensureSongListScrollOffsetsLoaded();
      final playlistId = activePlaylistId;
      final (
        loadedSongs,
        loadedTags,
        loadedPlaylists,
        loadedPath,
        lyricSongIds,
        loadedPlaylistSongIds,
      ) = await (
        music.getSongs(),
        music.getTags(),
        music.getPlaylists(),
        music.getLibraryPath(),
        music.getSongIdsWithLyrics(),
        _playlistSongIdsOrEmpty(playlistId),
      ).wait;

      // A newer load started while this one was in flight; its result wins.
      if (request != _loadRequest) {
        return;
      }

      tags = _tagOrderConfig.sortTags(loadedTags);
      songs = _songsWithSortedTags(loadedSongs);
      playlists = loadedPlaylists;
      libraryPath = loadedPath;
      songIdsWithLyrics = lyricSongIds.toSet();
      var viewStateChanged = false;
      if (activePlaylistId != null &&
          !loadedPlaylists.any((playlist) => playlist.id == activePlaylistId)) {
        final missingId = activePlaylistId;
        activePlaylistId = null;
        playlistSongIds = [];
        if (activePhigrosChapter != null) {
          activePhigrosChapter = null;
          viewStateChanged = true;
        }
        if (missingId == playlistId) {
          unawaited(_saveActivePlaylistToPrefs(null));
        }
      } else if (activePlaylistId == playlistId) {
        playlistSongIds = loadedPlaylistSongIds;
      }

      if (selectedTags.isNotEmpty || excludedTags.isNotEmpty) {
        final validTagIds = {for (final tag in loadedTags) tag.id};
        final prevSelectedLen = selectedTags.length;
        final prevExcludedLen = excludedTags.length;
        selectedTags.removeWhere((id) => !validTagIds.contains(id));
        excludedTags.removeWhere((id) => !validTagIds.contains(id));
        if (selectedTags.length != prevSelectedLen ||
            excludedTags.length != prevExcludedLen) {
          viewStateChanged = true;
        }
      }

      if (activePhigrosChapter != null &&
          (!isPhigrosPlaylistActive ||
              !phigrosChapters.contains(activePhigrosChapter))) {
        activePhigrosChapter = null;
        viewStateChanged = true;
      }

      if (viewStateChanged) {
        unawaited(_persistViewState());
      }
      final prunedPlaylists = _pruneMissingPlaylistScrollOffsets(
        loadedPlaylists,
      );
      final prunedFiltered = _pruneStaleFilteredScrollOffsets();
      if (prunedPlaylists || prunedFiltered) {
        unawaited(persistSongListScrollOffsets());
      }
    } catch (e) {
      if (request == _loadRequest) {
        error = e.toString();
      }
    } finally {
      if (request == _loadRequest) {
        _hasLoaded = true;
        isLoading = false;
        notifyListeners();
      }
    }
  }

  Future<List<String>> _playlistSongIdsOrEmpty(String? playlistId) async {
    if (playlistId == null) {
      return const [];
    }
    try {
      return await music.getPlaylistSongs(playlistId: playlistId);
    } catch (_) {
      // The playlist may have been deleted (locally or by a sync).
      return const [];
    }
  }

  Future<void> initializeLibrary(String path) {
    return withMetadataScanPaused(
      () => _mutate(() => music.initializeLibraryPath(path: path)),
    );
  }

  /// Runs a library mutation, then reloads so every listener sees the result.
  /// Failures are recorded in [error] and rethrown for the caller to present.
  Future<void> _mutate(
    Future<void> Function() action, {
    bool reload = true,
  }) async {
    try {
      await action();
      if (reload) {
        await loadLibrary();
      } else {
        notifyListeners();
      }
    } catch (e) {
      error = e.toString();
      notifyListeners();
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // Lyrics flags and covers
  // ---------------------------------------------------------------------------

  bool songHasLyrics(Song song) {
    final legacy = song.lyrics?.trim();
    return legacy?.isNotEmpty == true || songIdsWithLyrics.contains(song.id);
  }

  void markSongHasLyrics(String songId) {
    if (songId.isEmpty || songIdsWithLyrics.contains(songId)) {
      return;
    }
    songIdsWithLyrics = {...songIdsWithLyrics, songId};
    notifyListeners();
  }

  void markSongHasNoLyrics(String songId) {
    if (songId.isEmpty) {
      return;
    }
    songIdsWithLyrics = {
      for (final id in songIdsWithLyrics)
        if (id != songId) id,
    };
    songs = [
      for (final song in songs)
        if (song.id == songId)
          _copySong(song, lyrics: null, coverPath: song.coverPath)
        else
          song,
    ];
    notifyListeners();
  }

  Future<String?> ensureSongCover(Song song) async {
    if (song.id.isEmpty) {
      return null;
    }
    try {
      final coverPath = await music.ensureSongCover(songId: song.id);
      if (coverPath == null || coverPath.trim().isEmpty) {
        return null;
      }
      if (song.coverPath != coverPath) {
        songs = [
          for (final entry in songs)
            if (entry.id == song.id)
              _copySong(entry, lyrics: entry.lyrics, coverPath: coverPath)
            else
              entry,
        ];
        notifyListeners();
      }
      return coverPath;
    } catch (e) {
      debugPrint('ensureSongCover(${song.id}) failed: $e');
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Metadata refresh
  // ---------------------------------------------------------------------------

  void backfillLoudness() {
    if (songs.any((song) => song.versions.any((v) => !v.metadataScanned))) {
      unawaited(refreshDatabase(onlyUnscanned: true));
    }
  }

  /// Drain the file currently being measured before switching or replacing the database.
  Future<void> withMetadataScanPaused(Future<void> Function() replace) async {
    _pendingReplacements++;
    try {
      await _scanDone?.future;
      await replace();
    } finally {
      _pendingReplacements--;
      if (_pendingReplacements == 0) backfillLoudness();
    }
  }

  Future<void> refreshDatabase({bool onlyUnscanned = false}) async {
    if (_disposed || isRefreshingDatabase || _pendingReplacements > 0) {
      return;
    }
    final done = _scanDone = Completer<void>();
    refreshProgressCurrent = 0;
    refreshProgressTotal = 0;
    refreshProgressLabel = onlyUnscanned ? '正在查找待扫描音源...' : '正在准备刷新任务...';
    notifyListeners();
    try {
      final snapshotSongs = !onlyUnscanned && songs.isNotEmpty
          ? List<Song>.of(songs)
          : await music.getSongs();
      final targetSongs = onlyUnscanned
          ? snapshotSongs
                .where(
                  (song) =>
                      song.versions.any((version) => !version.metadataScanned),
                )
                .toList()
          : snapshotSongs;

      refreshProgressTotal = targetSongs.length;
      if (targetSongs.isEmpty) {
        refreshProgressLabel = onlyUnscanned
            ? '所有音源均已完成扫描。'
            : '音乐库为空，无需刷新。';
      }
      notifyListeners();

      String? firstFailure;
      for (var songIndex = 0; songIndex < targetSongs.length; songIndex++) {
        final song = targetSongs[songIndex];
        refreshProgressCurrent = songIndex;
        refreshProgressLabel =
            '正在刷新 ${songIndex + 1} / ${targetSongs.length} 首歌曲: ${song.title}';
        notifyListeners();

        for (final version in song.versions) {
          if (_disposed || _pendingReplacements > 0) return;
          if (onlyUnscanned && version.metadataScanned) {
            continue;
          }
          try {
            await music.refreshAudioFileMetadata(versionId: version.id);
          } catch (e) {
            // One unreadable file must not abort the rest of the scan.
            firstFailure ??= '${song.title}: $e';
          }
        }
      }

      if (_disposed || _pendingReplacements > 0) return;
      await loadLibrary();
      if (firstFailure != null) {
        error = firstFailure;
      }
    } catch (e) {
      error = e.toString();
    } finally {
      _scanDone = null;
      done.complete();
      refreshProgressCurrent = 0;
      refreshProgressTotal = 0;
      refreshProgressLabel = '';
      notifyListeners();
    }
  }

  // ---------------------------------------------------------------------------
  // Songs and versions
  // ---------------------------------------------------------------------------

  /// Imports [requests] in order and reloads the library once at the end.
  ///
  /// Imported songs are added to [targetPlaylistId] (or [activePlaylistId] when
  /// [addToActivePlaylist] is true). One bad file does not stop the rest: the
  /// reasons of the files that could not be imported are returned.
  /// [onProgress] receives the number handled.
  Future<List<String>> importSongs(
    List<SongImportRequest> requests, {
    void Function(int done)? onProgress,
    String? targetPlaylistId,
    bool addToActivePlaylist = true,
  }) async {
    final report = await importSongsWithReport(
      requests,
      onProgress: onProgress,
      targetPlaylistId: targetPlaylistId,
      addToActivePlaylist: addToActivePlaylist,
    );
    return report.failures;
  }

  /// Imports [requests] in order, reloads the library, and adds successfully
  /// imported songs to [targetPlaylistId] (defaulting to [activePlaylistId]
  /// when [addToActivePlaylist] is true).
  Future<SongImportReport> importSongsWithReport(
    List<SongImportRequest> requests, {
    void Function(int done)? onProgress,
    String? targetPlaylistId,
    bool addToActivePlaylist = true,
  }) async {
    final resolvedPlaylistId =
        targetPlaylistId ?? (addToActivePlaylist ? activePlaylistId : null);
    final previousSongIds = {for (final song in songs) song.id};
    final previousVersionIds = {
      for (final song in songs)
        for (final version in song.versions) version.id,
    };

    final failures = <String>[];
    final orderedSongIds = List<String?>.filled(requests.length, null);
    final claimedVersionIds = <String>{};
    final metadataIndices = <int>[];
    var importedCount = 0;
    var reloaded = false;

    try {
      for (var index = 0; index < requests.length; index++) {
        final request = requests[index];
        final title = request.title;
        try {
          if (title == null) {
            final song = await music.importSong(filepath: request.filepath);
            orderedSongIds[index] = song.id;
            for (final version in song.versions) {
              if (!previousVersionIds.contains(version.id)) {
                claimedVersionIds.add(version.id);
              }
            }
          } else {
            await music.importSongWithMetadata(
              filepath: request.filepath,
              title: title,
              artist: request.artist ?? '',
            );
            metadataIndices.add(index);
          }
          importedCount++;
        } catch (e) {
          failures.add(e.toString());
        }
        onProgress?.call(index + 1);
      }

      await loadLibrary();
      reloaded = true;

      if (resolvedPlaylistId == null || importedCount == 0) {
        return (
          failures: failures,
          importedCount: importedCount,
          targetPlaylist: null,
          playlistError: null,
        );
      }

      final songIdsToAdd = _resolveImportedSongIds(
        requests: requests,
        orderedSongIds: orderedSongIds,
        metadataIndices: metadataIndices,
        previousSongIds: previousSongIds,
        previousVersionIds: previousVersionIds,
        claimedVersionIds: claimedVersionIds,
      );
      final targetPlaylist = playlistById(resolvedPlaylistId);
      if (songIdsToAdd.isEmpty) {
        return (
          failures: failures,
          importedCount: importedCount,
          targetPlaylist: targetPlaylist,
          playlistError: '未能识别已导入歌曲，无法添加到歌单',
        );
      }
      if (targetPlaylist == null && _hasLoaded) {
        return (
          failures: failures,
          importedCount: importedCount,
          targetPlaylist: null,
          playlistError: '目标歌单不存在或已被删除',
        );
      }

      String? playlistError;
      try {
        await addSongsToPlaylist(resolvedPlaylistId, songIdsToAdd);
      } catch (e) {
        playlistError = e.toString();
      }
      return (
        failures: failures,
        importedCount: importedCount,
        targetPlaylist: playlistById(resolvedPlaylistId) ?? targetPlaylist,
        playlistError: playlistError,
      );
    } finally {
      if (!reloaded) {
        await loadLibrary();
      }
    }
  }

  List<String> _resolveImportedSongIds({
    required List<SongImportRequest> requests,
    required List<String?> orderedSongIds,
    required List<int> metadataIndices,
    required Set<String> previousSongIds,
    required Set<String> previousVersionIds,
    required Set<String> claimedVersionIds,
  }) {
    if (metadataIndices.isNotEmpty) {
      final newVersions = <({Song song, AudioVersion version})>[
        for (final song in songs)
          for (final version in song.versions)
            if (!previousVersionIds.contains(version.id) &&
                !claimedVersionIds.contains(version.id))
              (song: song, version: version),
      ];
      final newEmptySongs = <Song>[
        for (final song in songs)
          if (!previousSongIds.contains(song.id) && song.versions.isEmpty) song,
      ];
      final usedVersions = <int>{};
      final usedEmptySongs = <int>{};

      for (final index in metadataIndices) {
        final request = requests[index];
        final baseName = _importFileBasename(request.filepath);
        final expectedTitle = _expectedImportedTitle(request, baseName);

        final versionMatch =
            _findUnusedMatch(
              newVersions,
              usedVersions,
              (entry) =>
                  entry.version.originalName == baseName &&
                  entry.song.title == expectedTitle,
            ) ??
            _findUnusedMatch(
              newVersions,
              usedVersions,
              (entry) => entry.version.originalName == baseName,
            ) ??
            _findUnusedMatch(
              newVersions,
              usedVersions,
              (entry) => entry.song.title == expectedTitle,
            );
        if (versionMatch != null) {
          usedVersions.add(versionMatch);
          orderedSongIds[index] = newVersions[versionMatch].song.id;
          continue;
        }

        final emptySongMatch =
            _findUnusedMatch(
              newEmptySongs,
              usedEmptySongs,
              (song) => song.title == expectedTitle,
            ) ??
            _findUnusedMatch(newEmptySongs, usedEmptySongs, (_) => true);
        if (emptySongMatch != null) {
          usedEmptySongs.add(emptySongMatch);
          orderedSongIds[index] = newEmptySongs[emptySongMatch].id;
          continue;
        }

        final fallbackVersion = _findUnusedMatch(
          newVersions,
          usedVersions,
          (_) => true,
        );
        if (fallbackVersion != null) {
          usedVersions.add(fallbackVersion);
          orderedSongIds[index] = newVersions[fallbackVersion].song.id;
        }
      }

      final seen = <String>{};
      return [
        for (final id in orderedSongIds)
          if (id != null && seen.add(id)) id,
        for (var i = 0; i < newVersions.length; i++)
          if (!usedVersions.contains(i) && seen.add(newVersions[i].song.id))
            newVersions[i].song.id,
      ];
    }

    final seen = <String>{};
    return [
      for (final id in orderedSongIds)
        if (id != null && seen.add(id)) id,
    ];
  }

  Future<void> importAudioVersionForSong(String songId, String filepath) {
    return _mutate(
      () => music.importAudioVersionForSong(songId: songId, filepath: filepath),
    );
  }

  Future<void> setPrimaryVersion(String versionId) {
    return _mutate(() => music.setPrimaryVersion(versionId: versionId));
  }

  Future<void> updateSongMetadata(String songId, String title, String artist) {
    return _mutate(
      () => music.updateSongMetadata(
        songId: songId,
        title: title,
        artist: artist,
      ),
    );
  }

  Future<void> deleteSong(String songId) {
    return _mutate(() => music.deleteSong(songId: songId));
  }

  Future<void> deleteAudioVersion(String versionId) {
    return _mutate(() => music.deleteAudioVersion(versionId: versionId));
  }

  // ---------------------------------------------------------------------------
  // Tags
  // ---------------------------------------------------------------------------

  Future<void> addTag(String name, String? color, String? category) {
    return _mutate(
      () => music.addTag(name: name, color: color, category: category),
    );
  }

  Future<void> updateTag(
    PlatformInt64 tagId,
    String name,
    String? color,
    String? category,
  ) {
    return _mutate(() async {
      await music.updateTag(
        tagId: tagId,
        name: name,
        color: color,
        category: category,
      );
      final trimmed = category?.trim();
      final resolvedCategory =
          (trimmed == null || trimmed.isEmpty) ? kDefaultTagCategory : trimmed;
      final pruned = _tagOrderConfig.pruneTagId(
        tagId.toInt(),
        keepCategory: resolvedCategory,
      );
      if (!identical(pruned, _tagOrderConfig)) {
        _tagOrderConfig = pruned;
        _tagOrderRevision++;
        await _saveTagOrderToPrefs();
      }
    });
  }

  Future<void> deleteTag(PlatformInt64 tagId) {
    return _mutate(() async {
      await music.deleteTag(tagId: tagId);
      // A deleted tag must not keep filtering the list invisibly.
      final removedSelected = selectedTags.remove(tagId);
      final removedExcluded = excludedTags.remove(tagId);
      if (removedSelected || removedExcluded) {
        _tagFiltersDirty = true;
        if (_pruneStaleFilteredScrollOffsets()) {
          await persistSongListScrollOffsets();
        }
        await _persistViewState();
      }
      final pruned = _tagOrderConfig.pruneTagId(tagId.toInt());
      if (!identical(pruned, _tagOrderConfig)) {
        _tagOrderConfig = pruned;
        _tagOrderRevision++;
        await _saveTagOrderToPrefs();
      }
    });
  }

  Future<void> tagSong(String songId, PlatformInt64 tagId, bool bind) {
    return _mutate(
      () => music.tagSong(songId: songId, tagId: tagId, bind: bind),
    );
  }

  /// Moves the tag category at [fromIndex] to [toIndex] and persists the order.
  Future<void> moveTagCategory(int fromIndex, int toIndex) async {
    final next = _tagOrderConfig.moveCategory(tags, fromIndex, toIndex);
    if (identical(next, _tagOrderConfig)) return;
    await _applyTagOrderConfig(next);
  }

  /// Moves a tag inside [category] from [fromIndex] to [toIndex] and persists.
  Future<void> moveTagInCategory(
    String category,
    int fromIndex,
    int toIndex,
  ) async {
    final next = _tagOrderConfig.moveTagInCategory(
      tags,
      category,
      fromIndex,
      toIndex,
    );
    if (identical(next, _tagOrderConfig)) return;
    await _applyTagOrderConfig(next);
  }

  /// Serializes the configured tag and category priorities for LAN sync.
  Map<String, dynamic> exportTagOrderPayload() => _tagOrderConfig.toJson();

  /// Replaces tag and category priorities from a synced remote payload.
  Future<void> applySyncedTagOrder(dynamic payload) async {
    if (payload is! Map) return;
    await _applyTagOrderConfig(TagOrderConfig.fromJson(payload));
  }

  Future<void> _applyTagOrderConfig(TagOrderConfig next) async {
    _tagOrderConfig = next;
    _tagOrderLoaded = true;
    _tagOrderRevision++;
    tags = _tagOrderConfig.sortTags(tags);
    songs = _songsWithSortedTags(songs);
    notifyListeners();
    await _saveTagOrderToPrefs();
  }

  // ---------------------------------------------------------------------------
  // Playlists
  // ---------------------------------------------------------------------------

  Future<void> createPlaylist(String name) {
    return _mutate(() => music.createPlaylist(name: name));
  }

  Future<void> deletePlaylist(String id) {
    return _mutate(() async {
      await music.deletePlaylist(id: id);
      if (activePlaylistId == id) {
        final request = ++_playlistRequest;
        _activePlaylistLoaded = true;
        _loadingPlaylistSongsId = null;
        activePlaylistId = null;
        playlistSongIds = [];
        final hadChapter = activePhigrosChapter != null;
        activePhigrosChapter = null;
        if (hadChapter) {
          _phigrosChapterDirty = true;
          await _persistViewState();
        }
        await _saveActivePlaylistToPrefs(null, request: request);
      }
      if (_removePlaylistScrollOffsets(id)) {
        await persistSongListScrollOffsets();
      }
      if (clipboard?.sourcePlaylistId == id) {
        clipboard = null;
      }
    });
  }

  Future<void> renamePlaylist(String id, String name) {
    return _mutate(() => music.renamePlaylist(id: id, name: name));
  }

  Future<void> addSongsToPlaylist(String playlistId, List<String> songIds) {
    return _mutate(() async {
      await music.addSongsToPlaylist(playlistId: playlistId, songIds: songIds);
      await _reloadActivePlaylistSongs(playlistId);
    }, reload: false);
  }

  Future<void> removeSongsFromPlaylist(
    String playlistId,
    List<String> songIds,
  ) {
    return _mutate(() async {
      await music.removeSongsFromPlaylist(
        playlistId: playlistId,
        songIds: songIds,
      );
      await _reloadActivePlaylistSongs(playlistId);
    }, reload: false);
  }

  // ---------------------------------------------------------------------------
  // Phigros Zone
  // ---------------------------------------------------------------------------

  void setActivePhigrosChapter(String? chapter) {
    final normalized = (chapter == null || chapter.isEmpty) ? null : chapter;
    if (activePhigrosChapter == normalized) return;
    _phigrosChapterDirty = true;
    activePhigrosChapter = normalized;
    notifyListeners();
    unawaited(_persistViewState());
  }

  Future<PhigrosImportResult> importPhigrosPackage(String packageDir) async {
    late final PhigrosImportResult result;
    await _mutate(() async {
      result = await music.importPhigrosPackage(packageDir: packageDir);
    });
    await setActivePlaylist(result.playlistId);
    return result;
  }

  Future<Song?> setPhigrosDifficulty(String songId, String difficulty) async {
    await _mutate(
      () => music.setPhigrosSongDifficulty(
        songId: songId,
        difficulty: difficulty,
      ),
    );
    return songs.where((s) => s.id == songId).firstOrNull;
  }

  Future<Song?> setPhigrosSongHitsound(
    String songId, {
    required String mode,
    double? volume,
    int? offsetMs,
  }) async {
    await _mutate(
      () => music.setPhigrosSongHitsound(
        songId: songId,
        mode: mode,
        volume: volume,
        offsetMs: offsetMs,
      ),
    );
    return songs.where((s) => s.id == songId).firstOrNull;
  }

  Future<void> _reloadActivePlaylistSongs(String playlistId) async {
    if (activePlaylistId != playlistId) {
      return;
    }
    final ids = await music.getPlaylistSongs(playlistId: playlistId);
    if (activePlaylistId == playlistId) {
      playlistSongIds = ids;
    }
  }

  Future<void> setActivePlaylist(String? playlistId) async {
    final request = ++_playlistRequest;
    _activePlaylistLoaded = true;
    activePlaylistId = playlistId;
    final hadChapter = activePhigrosChapter != null;
    if (hadChapter) {
      _phigrosChapterDirty = true;
      activePhigrosChapter = null;
    }
    playlistSongIds = [];
    _loadingPlaylistSongsId = playlistId;
    notifyListeners();
    final persistFuture = _saveActivePlaylistToPrefs(
      playlistId,
      request: request,
    );
    final chapterPersistFuture = hadChapter ? _persistViewState() : null;
    if (playlistId == null) {
      await persistFuture;
      if (chapterPersistFuture != null) {
        await chapterPersistFuture;
      }
      return;
    }
    final ids = await _playlistSongIdsOrEmpty(playlistId);
    await persistFuture;
    if (chapterPersistFuture != null) {
      await chapterPersistFuture;
    }
    if (request != _playlistRequest) {
      return;
    }
    _loadingPlaylistSongsId = null;
    playlistSongIds = ids;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Clipboard
  // ---------------------------------------------------------------------------

  void setClipboard(
    SongClipboardMode mode,
    List<String> songIds,
    String? sourcePlaylistId,
  ) {
    clipboard = SongClipboard(
      mode: mode,
      songIds: List<String>.unmodifiable(songIds),
      sourcePlaylistId: sourcePlaylistId,
    );
    notifyListeners();
  }

  Future<void> pasteSongs(String targetPlaylistId) async {
    final pending = clipboard;
    if (pending == null) {
      return;
    }
    await addSongsToPlaylist(targetPlaylistId, pending.songIds);
    final source = pending.sourcePlaylistId;
    if (pending.mode == SongClipboardMode.cut &&
        source != null &&
        source != targetPlaylistId) {
      await removeSongsFromPlaylist(source, pending.songIds);
    }
    clipboard = null;
    notifyListeners();
  }

  // ---------------------------------------------------------------------------
  // Filtering
  // ---------------------------------------------------------------------------

  void _onFilterStateChanged() {
    if (_pruneStaleFilteredScrollOffsets()) {
      unawaited(persistSongListScrollOffsets());
    }
    notifyListeners();
    unawaited(_persistViewState());
  }

  void setSearchQuery(String query) {
    if (searchQuery == query) {
      return;
    }
    _searchQueryDirty = true;
    searchQuery = query;
    _onFilterStateChanged();
  }

  /// Cycles a tag through: unselected → required → excluded → unselected.
  void toggleTag(PlatformInt64 tagId) {
    _tagFiltersDirty = true;
    if (selectedTags.remove(tagId)) {
      excludedTags.add(tagId);
    } else if (!excludedTags.remove(tagId)) {
      selectedTags.add(tagId);
    }
    _onFilterStateChanged();
  }

  void clearTagFilters() {
    if (selectedTags.isEmpty && excludedTags.isEmpty) {
      return;
    }
    _tagFiltersDirty = true;
    selectedTags = [];
    excludedTags = [];
    _onFilterStateChanged();
  }

  void setFilterMode(String mode) {
    final normalized = _normalizeFilterMode(mode);
    if (filterMode == normalized) {
      return;
    }
    _filterModeDirty = true;
    filterMode = normalized;
    _onFilterStateChanged();
  }

  void setTagFilterExpanded(bool expanded) {
    if (tagFilterExpanded == expanded) {
      return;
    }
    _tagFilterExpandedDirty = true;
    tagFilterExpanded = expanded;
    notifyListeners();
    unawaited(_persistViewState());
  }

  List<Song> get displaySongs {
    final cached = _displaySongsCache;
    if (cached != null) {
      return cached;
    }

    Iterable<Song> list = songs;
    final inPlaylist = activePlaylistId != null;
    if (inPlaylist) {
      final byId = {for (final song in songs) song.id: song};
      list = [for (final id in playlistSongIds) ?byId[id]];
      if (isPhigrosPlaylistActive && activePhigrosChapter != null) {
        list = list.where(
          (song) => song.phigros?.chapter == activePhigrosChapter,
        );
      }
    }

    if (searchQuery.isNotEmpty) {
      final query = searchQuery.toLowerCase();
      list = list.where(
        (song) =>
            song.title.toLowerCase().contains(query) ||
            (song.artist?.toLowerCase().contains(query) ?? false) ||
            (song.album?.toLowerCase().contains(query) ?? false),
      );
    }

    if (selectedTags.isNotEmpty || excludedTags.isNotEmpty) {
      final matchAll = filterMode == 'AND';
      list = list.where((song) {
        final songTagIds = {for (final tag in song.tags) tag.id};
        if (excludedTags.any(songTagIds.contains)) {
          return false;
        }
        if (selectedTags.isEmpty) {
          return true;
        }
        return matchAll
            ? selectedTags.every(songTagIds.contains)
            : selectedTags.any(songTagIds.contains);
      });
    }

    final result = [for (final song in list) _songWithSortedTags(song)];
    // Playlist order is user-defined. Every other list uses one shared natural
    // ordering so desktop and mobile never depend on their native platform.
    if (!inPlaylist) {
      result.sort(_compareSongsLikeExplorer);
    }
    return _displaySongsCache = List<Song>.unmodifiable(result);
  }
}
