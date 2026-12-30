import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Optional track metadata fetched from the internet (cover art + clean tags).
@immutable
class MusicMetadata {
  const MusicMetadata({
    required this.displayTitle,
    this.artist,
    this.album,
    this.artworkUrl,
  });

  final String displayTitle;
  final String? artist;
  final String? album;
  final String? artworkUrl;

  bool get hasArtwork => artworkUrl != null && artworkUrl!.isNotEmpty;
}

/// Parsed search query extracted from an audio filename.
@immutable
class ParsedTrackQuery {
  const ParsedTrackQuery({
    required this.title,
    this.artist,
    this.albumHint,
    required this.cleanedFull,
    required this.rawLower,
  });

  final String title;
  final String? artist;
  final String? albumHint;
  final String cleanedFull;
  final String rawLower;

  String get combined {
    final parts = <String>[
      if (artist != null && artist!.isNotEmpty) artist!,
      title,
      if (albumHint != null && albumHint!.isNotEmpty) albumHint!,
    ];
    return parts.join(' ');
  }
}

/// Lightweight, offline-safe cover art fetcher for audio tracks.
///
/// Queries iTunes Search API first (free, keyless) with multi-candidate scoring,
/// and falls back to Deezer Search API (free, keyless) if no strong match is found.
///
/// All network calls are cached in memory, deduplicated per track, timed out,
/// and fail silently so playback is never blocked.
class MusicMetadataService extends ChangeNotifier {
  MusicMetadataService({HttpClient Function()? httpClientFactory})
    : _httpClientFactory = httpClientFactory ?? HttpClient.new;

  static final MusicMetadataService instance = MusicMetadataService();

  final HttpClient Function() _httpClientFactory;
  final Map<String, MusicMetadata> _cache = {};
  final Set<String> _inFlight = {};
  final Map<String, Future<MusicMetadata>> _inFlightFutures = {};
  bool _disposed = false;

  static const Duration _timeout = Duration(seconds: 7);
  static const Set<String> _audioExtensions = {
    '.mp3',
    '.flac',
    '.m4a',
    '.wav',
    '.ogg',
    '.opus',
    '.aac',
    '.wma',
    '.alac',
    '.aiff',
  };

  static const Set<String> _unwantedVariants = {
    'karaoke',
    'tribute',
    'instrumental',
    'cover',
    'covers',
    'ringtone',
    '8bit',
    'lofi',
    'slowed',
    'reverb',
    'remix',
    'nightcore',
    'sped',
    'karaokeversion',
    'acoustic',
    'live',
    'lullaby',
    'lullabye',
    'baby',
    'babie',
    'nursery',
    'sleep',
    'rockabye',
    'toddler',
    'kid',
    'musicbox',
    'parody',
    'famous',
    'originally',
    'performed',
    'piano',
    'guitar',
    'violin',
    'cello',
    'flute',
    'saxophone',
    'ukulele',
    'orchestral',
    'symphony',
    'backing',
    'version',
    'box',
  };

  static const List<String> _unwantedArtistPhrases = [
    'lullaby',
    'lullabies',
    'baby',
    'tribute',
    'karaoke',
    'made famous',
    'originally performed',
    'backing track',
    'music box',
    'piano cover',
    'acoustic cover',
    'ringtone',
    'sleep music',
    'nursery',
    'kids',
    'soundalike',
  ];

  static const Set<String> _stopWords = {
    'the',
    'a',
    'an',
    'and',
    'of',
    'in',
    'on',
    'to',
    'for',
    'with',
    'by',
  };

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  /// Cleans messy audio filenames like `01 - Daft Punk - Get Lucky (Official Audio) [320kbps].mp3`
  /// or `Daft.Punk.-.Get.Lucky.mp3` into a structured query.
  static ParsedTrackQuery parseTrackQuery(String fileName) {
    final rawLower = fileName.trim().toLowerCase();
    var base = fileName.trim();
    for (final ext in _audioExtensions) {
      if (base.toLowerCase().endsWith(ext) && base.length > ext.length) {
        base = base.substring(0, base.length - ext.length);
        break;
      }
    }

    // Replace underscores and dot-separators (when there are few/no spaces).
    base = base.replaceAll('_', ' ');
    if (RegExp(r'\.').allMatches(base).length >= 2 &&
        RegExp(r'\s').allMatches(base).length <= 1) {
      base = base.replaceAll('.', ' ');
    }

    // Strip common site/download prefixes and domains.
    base = base.replaceAll(
      RegExp(
        r'\b(?:www\.)?[a-z0-9-]+\.(?:com|net|org|in|co|io|info|me|cc|to|pk|fm)\b',
        caseSensitive: false,
      ),
      ' ',
    );

    // Remove bracketed/parenthesized noise tags (Official Video, 320kbps, FLAC, etc.).
    final noisePattern = RegExp(
      r'[\(\[](?:[^)\]]*(?:official|audio|video|lyric|lyrics|visualizer|hd|hq|4k|1080p|720p|320\s*kbps|256\s*kbps|192\s*kbps|128\s*kbps|kbps|flac|mp3|wav|m4a|remaster(?:ed)?|explicit|clean|radio\s*edit|full\s*song|full\s*video|mv|audio\s*only|download|pagalworld|djmaza|wapking|songspk|mp3juice|y2mate|spotifymate|web|rip|vbr|cbr|lossless)[^)\]]*)[\)\]]',
      caseSensitive: false,
    );
    base = base.replaceAll(noisePattern, ' ');

    // Strip trailing/inline featuring credits for cleaner search matching.
    base = base.replaceAll(
      RegExp(
        r'[\(\[]?\b(?:feat|ft|featuring)\.?\s+[^()\[\]\-–—]+[\)\]]?',
        caseSensitive: false,
      ),
      ' ',
    );

    // Strip trailing " - Topic" (YouTube Music channel names).
    base = base.replaceAll(RegExp(r'\s*-\s*topic\b', caseSensitive: false), '');

    // Strip standalone noise keywords like "320kbps", "official video", "mp3".
    base = base.replaceAll(
      RegExp(
        r'\b(?:320\s*kbps|256\s*kbps|192\s*kbps|128\s*kbps|kbps|official\s+audio|official\s+video|official\s+lyric\s+video|lyric\s+video|full\s+song|full\s+audio|pagalworld|y2mate|spotifymate)\b',
        caseSensitive: false,
      ),
      ' ',
    );

    // Strip leading track numbers like "01. ", "02 - ", "12) ", "03 ".
    base = base.replaceFirst(RegExp(r'^\s*\d{1,3}\s*[-._)]\s*'), '');

    // Extract remaining non-noise parenthetical like "(Dhurandhar)" as a movie/album hint
    // so it helps scoring without polluting the song title.
    String? albumHint;
    final parenMatches = RegExp(r'\(([^)]+)\)|\[([^\]]+)\]').allMatches(base);
    final extractedHints = <String>[];
    for (final m in parenMatches) {
      final content = (m.group(1) ?? m.group(2) ?? '').trim();
      if (content.isNotEmpty) extractedHints.add(content);
    }
    if (extractedHints.isNotEmpty) {
      albumHint = extractedHints.join(' ');
      base = base.replaceAll(RegExp(r'\([^)]*\)|\[[^\]]*\]'), ' ');
    }

    // Normalize whitespace & stray dashes.
    base = base
        .replaceAll(RegExp(r'\s*[-–—]{2,}\s*'), ' - ')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .replaceAll(RegExp(r'^[\s\-–—._]+|[\s\-–—._]+$'), '')
        .trim();

    if (base.isEmpty) {
      return ParsedTrackQuery(
        title: fileName.trim(),
        cleanedFull: fileName.trim(),
        rawLower: rawLower,
      );
    }

    // Split on spaced separator " - " / " – " / " — " / " | ".
    final parts = base
        .split(RegExp(r'\s+[-–—|]\s+'))
        .map((p) => p.trim())
        .where((p) => p.isNotEmpty)
        .toList();

    if (parts.length >= 2) {
      return ParsedTrackQuery(
        artist: parts.first,
        title: parts.sublist(1).join(' '),
        albumHint: albumHint,
        cleanedFull: parts.join(' '),
        rawLower: rawLower,
      );
    }

    return ParsedTrackQuery(
      title: base,
      albumHint: albumHint,
      cleanedFull: base,
      rawLower: rawLower,
    );
  }

  /// Scores a candidate track against [query] across:
  /// - `Artist - Title`
  /// - `Title - Artist`
  /// - `Title - Album` (common for soundtracks / regional songs)
  /// - whole cleaned filename
  ///
  /// Returns a score in roughly `[-100, 100]`. Callers require `>= 42`.
  @visibleForTesting
  static int scoreCandidate({
    required ParsedTrackQuery query,
    required String? trackName,
    required String? artistName,
    String? albumName,
    int resultIndex = 0,
  }) {
    final cTrack = _normalizeTokens(trackName ?? '');
    final cArtist = _normalizeTokens(artistName ?? '');
    final cAlbum = _normalizeTokens(albumName ?? '');
    if (cTrack.isEmpty) return -100;

    final qTitle = _normalizeTokens(query.title);
    final qArtist = _normalizeTokens(query.artist ?? '');
    final qAll = _normalizeTokens(query.cleanedFull);
    final qHint = _normalizeTokens(query.albumHint ?? '');
    final hasAlbumHint = qHint.isNotEmpty;
    final hintScore = hasAlbumHint
        ? _tokenOverlap(qHint, {...cAlbum, ...cArtist, ...cTrack})
        : 1.0;
    if (hasAlbumHint && hintScore < 0.6) return -100;

    double bestMatch = 0;

    if (qArtist.isNotEmpty && qTitle.isNotEmpty) {
      // Orientation 1: Artist - Title
      final titleScore1 = _tokenOverlap(qTitle, cTrack);
      final artistScore1 = _tokenOverlap(qArtist, cArtist);
      final combined1 = titleScore1 * 0.62 + artistScore1 * 0.38;
      if (combined1 > bestMatch) bestMatch = combined1;

      // Orientation 2: Title - Artist
      final titleScore2 = _tokenOverlap(qArtist, cTrack);
      final artistScore2 = _tokenOverlap(qTitle, cArtist);
      final combined2 = titleScore2 * 0.62 + artistScore2 * 0.38;
      if (combined2 > bestMatch) bestMatch = combined2;

      // Orientation 3: Title - Album/Movie (e.g. "Kesariya - Brahmastra.mp3")
      if (cAlbum.isNotEmpty) {
        final albumScore3 = _tokenOverlap(qTitle, cAlbum);
        final titleScore3 = _tokenOverlap(qArtist, cTrack);
        final combined3 = titleScore3 * 0.62 + albumScore3 * 0.38;
        if (combined3 > bestMatch) bestMatch = combined3;

        final albumScore4 = _tokenOverlap(qArtist, cAlbum);
        final titleScore4 = _tokenOverlap(qTitle, cTrack);
        final combined4 = titleScore4 * 0.62 + albumScore4 * 0.38;
        if (combined4 > bestMatch) bestMatch = combined4;
      }
    } else if (query.albumHint != null && query.albumHint!.isNotEmpty) {
      // e.g. "Aari Aari (Dhurandhar).mp3" -> match title + album/movie or artist.
      final titleScore = _tokenOverlap(qTitle, cTrack);
      if (titleScore == 0) return -100;
      bestMatch = titleScore * 0.58 + hintScore * 0.42;
    } else {
      // Single string without separator: match against track + artist + album pool.
      final candidatePool = {...cTrack, ...cArtist, ...cAlbum};
      final trackScore = _tokenOverlap(qAll, cTrack);
      final poolScore = _tokenOverlap(qAll, candidatePool);
      bestMatch = trackScore * 0.65 + poolScore * 0.35;
    }

    if (hasAlbumHint && qArtist.isNotEmpty) {
      bestMatch = bestMatch * 0.8 + hintScore * 0.2;
    }

    var score = (bestMatch * 100).round();

    // Bonus for exact normalized title match (stemmed so "Harley" matches "Harleys").
    final normTrack = _normalizeStemmed(trackName ?? '');
    if (normTrack.isNotEmpty &&
        (normTrack == _normalizeStemmed(query.title) ||
            normTrack == _normalizeStemmed(query.artist ?? '') ||
            normTrack == _normalizeStemmed(query.cleanedFull))) {
      score += 15;
    }

    // Gentle preference for higher-ranked API results (official/popular originals
    // rank above obscure covers & lullabies).
    score += (10 - resultIndex).clamp(0, 10);

    // Penalize unwanted variants (karaoke, lullaby, baby, tribute, cover, remix, etc.)
    // when the user's filename doesn't ask for them.
    final candidateWords = {...cTrack, ...cArtist, ...cAlbum};
    final queryWords = _normalizeTokens(query.rawLower);
    for (final variant in _unwantedVariants) {
      if (candidateWords.contains(variant) && !queryWords.contains(variant)) {
        score -= 35;
      }
    }

    final lowerArtistAndAlbum = '${artistName ?? ''} ${albumName ?? ''}'
        .toLowerCase();
    for (final phrase in _unwantedArtistPhrases) {
      if (lowerArtistAndAlbum.contains(phrase) &&
          !query.rawLower.contains(phrase)) {
        score -= 45;
      }
    }

    return score;
  }

  static String _stemWord(String word) {
    if (word.length > 4 && word.endsWith('ies')) {
      return '${word.substring(0, word.length - 3)}y';
    }
    if (word.length > 3 &&
        word.endsWith('s') &&
        !word.endsWith('ss') &&
        !word.endsWith('us') &&
        !word.endsWith('is')) {
      return word.substring(0, word.length - 1);
    }
    return word;
  }

  static String _normalizeText(String input) {
    return input
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static String _normalizeStemmed(String input) {
    final norm = _normalizeText(input);
    if (norm.isEmpty) return '';
    return norm.split(' ').where((t) => t.isNotEmpty).map(_stemWord).join(' ');
  }

  static Set<String> _normalizeTokens(String input) {
    final norm = _normalizeText(input);
    if (norm.isEmpty) return const {};
    final all = norm
        .split(' ')
        .where((t) => t.isNotEmpty)
        .map(_stemWord)
        .toList();
    final filtered = all.where((t) => !_stopWords.contains(t)).toSet();
    return filtered.isNotEmpty ? filtered : all.toSet();
  }

  static double _tokenOverlap(
    Set<String> queryTokens,
    Set<String> candidateTokens,
  ) {
    if (queryTokens.isEmpty || candidateTokens.isEmpty) return 0;
    var hits = 0;
    for (final token in queryTokens) {
      if (candidateTokens.contains(token)) {
        hits++;
      }
    }
    if (hits == 0) return 0;
    final recall = hits / queryTokens.length;
    final precision = hits / candidateTokens.length;
    // F1-like balance favoring recall so subtitles like "(Original Motion Picture Soundtrack)" don't destroy a true hit.
    return recall * 0.7 + precision * 0.3;
  }

  /// Returns cached metadata synchronously, or `null` if not fetched yet.
  MusicMetadata? cachedFor(String fileName) => _cache[_cacheKey(fileName)];

  bool isLoading(String fileName) => _inFlight.contains(_cacheKey(fileName));

  /// Immediately returns metadata using the original filename without hitting the network.
  MusicMetadata fallbackFor(String fileName) {
    final query = parseTrackQuery(fileName);
    return MusicMetadata(displayTitle: fileName, album: query.albumHint);
  }

  /// Triggers an async fetch if not already cached or in flight. Safe to call in
  /// `build()` or `initState()` (never calls `notifyListeners` synchronously).
  void prefetch(String fileName) {
    final key = _cacheKey(fileName);
    if (_cache.containsKey(key) || _inFlight.contains(key)) return;
    unawaited(_startFetch(fileName, notifyStart: false));
  }

  /// Fetches cover art (force-retrying if [forceRefresh] is true).
  Future<MusicMetadata> fetchForFileName(
    String fileName, {
    bool forceRefresh = false,
  }) {
    return _startFetch(fileName, forceRefresh: forceRefresh, notifyStart: true);
  }

  Future<MusicMetadata> _startFetch(
    String fileName, {
    bool forceRefresh = false,
    bool notifyStart = true,
  }) {
    final key = _cacheKey(fileName);
    if (!forceRefresh && _cache.containsKey(key)) {
      return Future.value(_cache[key]!);
    }
    if (!forceRefresh && _inFlightFutures.containsKey(key)) {
      return _inFlightFutures[key]!;
    }
    if (forceRefresh) {
      _cache.remove(key);
    }

    _inFlight.add(key);
    final future = _fetchInternal(fileName, key);
    _inFlightFutures[key] = future;
    if (notifyStart && !_disposed) {
      notifyListeners();
    }
    return future;
  }

  String _cacheKey(String fileName) => fileName.trim().toLowerCase();

  Future<MusicMetadata> _fetchInternal(String fileName, String key) async {
    final parsed = parseTrackQuery(fileName);
    try {
      var art = await _fetchItunesArtwork(parsed);
      art ??= await _fetchDeezerArtwork(parsed);

      final metadata = MusicMetadata(
        displayTitle: fileName,
        album: art?.albumName ?? parsed.albumHint,
        artworkUrl: art?.artworkUrl,
      );
      _cache[key] = metadata;
      return metadata;
    } catch (_) {
      final fallback = MusicMetadata(
        displayTitle: fileName,
        album: parsed.albumHint,
      );
      _cache[key] = fallback;
      return fallback;
    } finally {
      _inFlight.remove(key);
      _inFlightFutures.remove(key);
      if (!_disposed) {
        notifyListeners();
      }
    }
  }

  Future<Map<String, dynamic>?> _getJsonObject(Uri uri) async {
    HttpClient? client;
    try {
      client = _httpClientFactory()..connectionTimeout = _timeout;
      final req = await client.getUrl(uri).timeout(_timeout);
      req.headers.set(HttpHeaders.acceptHeader, 'application/json');
      req.headers.set(HttpHeaders.userAgentHeader, 'FerroGram/1.2');
      final res = await req.close().timeout(_timeout);
      if (res.statusCode < 200 || res.statusCode >= 300) {
        return null;
      }
      final bytes = await res
          .fold<List<int>>([], (acc, chunk) => acc..addAll(chunk))
          .timeout(_timeout);
      final decoded = jsonDecode(utf8.decode(bytes, allowMalformed: true));
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    } finally {
      client?.close(force: true);
    }
  }

  static String? _upgradeItunesArtworkUrl(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) return null;
    var url = raw.trim();
    if (url.startsWith('http://')) {
      url = 'https://${url.substring(7)}';
    }
    return url.replaceAll(RegExp(r'\d+x\d+bb'), '600x600bb');
  }

  Future<_ArtworkResult?> _fetchItunesArtwork(ParsedTrackQuery query) async {
    final terms = <String>[
      query.combined,
      if (query.artist != null && query.artist!.isNotEmpty) query.artist!,
      if (query.artist != null && query.artist!.isNotEmpty) query.title,
    ];
    final seen = <String>{};

    _ArtworkResult? best;
    var bestScore = 41; // Require >= 42 to reject unrelated songs.

    for (final term in terms) {
      final cleanTerm = term.trim();
      if (cleanTerm.isEmpty || !seen.add(cleanTerm.toLowerCase())) continue;

      final uri = Uri.https('itunes.apple.com', '/search', {
        'term': cleanTerm,
        'media': 'music',
        'entity': 'song',
        'limit': '10',
      });
      final json = await _getJsonObject(uri);
      final results = json?['results'];
      if (results is! List || results.isEmpty) continue;

      for (var i = 0; i < results.length; i++) {
        final raw = results[i];
        if (raw is! Map) continue;
        final artworkUrl = _upgradeItunesArtworkUrl(raw['artworkUrl100']);
        if (artworkUrl == null) continue;
        final trackName = _nonEmpty(raw['trackName']);
        final artistName = _nonEmpty(raw['artistName']);
        final albumName = _nonEmpty(raw['collectionName']);
        final score = scoreCandidate(
          query: query,
          trackName: trackName,
          artistName: artistName,
          albumName: albumName,
          resultIndex: i,
        );
        if (score > bestScore) {
          bestScore = score;
          best = _ArtworkResult(
            artworkUrl: artworkUrl,
            trackName: trackName,
            artistName: artistName,
            albumName: albumName,
          );
        }
      }
      if (bestScore >= 75) break;
    }

    return best;
  }

  Future<_ArtworkResult?> _fetchDeezerArtwork(ParsedTrackQuery query) async {
    final uri = Uri.https('api.deezer.com', '/search', {
      'q': query.combined,
      'limit': '10',
    });
    final json = await _getJsonObject(uri);
    final data = json?['data'];
    if (data is! List || data.isEmpty) return null;

    _ArtworkResult? best;
    var bestScore = 41;

    for (var i = 0; i < data.length; i++) {
      final raw = data[i];
      if (raw is! Map) continue;
      final album = raw['album'];
      final artist = raw['artist'];
      final rawArt = album is Map
          ? (album['cover_big'] ?? album['cover_xl'] ?? album['cover_medium'])
          : null;
      if (rawArt is! String || rawArt.trim().isEmpty) continue;
      var artworkUrl = rawArt.trim();
      if (artworkUrl.startsWith('http://')) {
        artworkUrl = 'https://${artworkUrl.substring(7)}';
      }
      final trackName = _nonEmpty(raw['title']);
      final artistName = artist is Map ? _nonEmpty(artist['name']) : null;
      final albumName = album is Map ? _nonEmpty(album['title']) : null;

      final score = scoreCandidate(
        query: query,
        trackName: trackName,
        artistName: artistName,
        albumName: albumName,
        resultIndex: i,
      );
      if (score > bestScore) {
        bestScore = score;
        best = _ArtworkResult(
          artworkUrl: artworkUrl,
          trackName: trackName,
          artistName: artistName,
          albumName: albumName,
        );
      }
    }

    return best;
  }

  static String? _nonEmpty(Object? raw) {
    if (raw is! String) return null;
    final trimmed = raw.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  @visibleForTesting
  void clearCache() {
    _cache.clear();
    _inFlight.clear();
    _inFlightFutures.clear();
  }
}

class _ArtworkResult {
  const _ArtworkResult({
    this.artworkUrl,
    this.trackName,
    this.artistName,
    this.albumName,
  });

  final String? artworkUrl;
  final String? trackName;
  final String? artistName;
  final String? albumName;
}
