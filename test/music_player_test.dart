import 'package:ferrogram/models/drive_item.dart';
import 'package:ferrogram/services/audio_playback_service.dart';
import 'package:ferrogram/services/music_metadata_service.dart';
import 'package:ferrogram/theme/app_theme.dart';
import 'package:ferrogram/widgets/mini_audio_player.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeMetadataService extends MusicMetadataService {
  _FakeMetadataService(this._entries);

  final Map<String, MusicMetadata> _entries;

  @override
  MusicMetadata? cachedFor(String fileName) => _entries[fileName];

  @override
  bool isLoading(String fileName) => false;

  @override
  void prefetch(String fileName) {}

  @override
  Future<MusicMetadata> fetchForFileName(
    String fileName, {
    bool forceRefresh = false,
  }) async {
    return _entries[fileName] ?? fallbackFor(fileName);
  }
}

class _FakeAudioPlaybackService extends ChangeNotifier
    implements AudioPlaybackService {
  _FakeAudioPlaybackService(this._queue);

  final List<DriveItem> _queue;
  int _index = 0;
  bool _playing = true;
  bool _shuffle = false;
  AudioRepeatMode _repeat = AudioRepeatMode.off;
  Duration _position = const Duration(seconds: 12);
  final Duration _duration = const Duration(minutes: 3, seconds: 42);

  @override
  List<DriveItem> get queue => _queue;
  @override
  int get currentIndex => _index;
  @override
  DriveItem? get currentItem =>
      (_index >= 0 && _index < _queue.length) ? _queue[_index] : null;
  @override
  bool get hasActiveTrack => currentItem != null;
  @override
  bool get isPlaying => _playing;
  @override
  bool get isLoading => false;
  @override
  Duration get position => _position;
  @override
  Duration get duration => _duration;
  @override
  bool get muted => false;
  @override
  double get playbackRate => 1.0;
  @override
  bool get shuffle => _shuffle;
  @override
  AudioRepeatMode get repeatMode => _repeat;
  @override
  String? get error => null;
  @override
  bool get hasNext => _index + 1 < _queue.length;
  @override
  bool get hasPrevious => _index > 0;

  @override
  Future<void> togglePlayPause() async {
    _playing = !_playing;
    notifyListeners();
  }

  @override
  Future<void> seekTo(Duration target) async {
    _position = target;
    notifyListeners();
  }

  @override
  Future<void> skipToIndex(int index) async {
    _index = index;
    _position = Duration.zero;
    notifyListeners();
  }

  @override
  void toggleShuffle() {
    _shuffle = !_shuffle;
    notifyListeners();
  }

  @override
  void cycleRepeatMode() {
    _repeat = switch (_repeat) {
      AudioRepeatMode.off => AudioRepeatMode.all,
      AudioRepeatMode.all => AudioRepeatMode.one,
      AudioRepeatMode.one => AudioRepeatMode.off,
    };
    notifyListeners();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

DriveItem _audioItem(String id, String name) {
  final now = DateTime(2026, 1, 1);
  return DriveItem(
    id: id,
    name: name,
    type: DriveItemType.file,
    size: 1024 * 1024,
    mimeType: 'audio/mpeg',
    createdAt: now,
    updatedAt: now,
  );
}

class _PauseListener {
  bool paused = false;

  Future<void> pause() async {
    paused = true;
  }
}

void main() {
  group('MusicMetadataService parsing & cover art matching', () {
    test(
      'cleans messy filenames including dots, domains, feat, and noise tags',
      () {
        final q1 = MusicMetadataService.parseTrackQuery(
          '01 - Daft Punk - Get Lucky (Official Audio) [320kbps].mp3',
        );
        expect(q1.artist, 'Daft Punk');
        expect(q1.title, 'Get Lucky');

        final q2 = MusicMetadataService.parseTrackQuery(
          '04. Coldplay_–_Yellow_(Official_Video).flac',
        );
        expect(q2.artist, 'Coldplay');
        expect(q2.title, 'Yellow');

        final q3 = MusicMetadataService.parseTrackQuery(
          'Daft.Punk.-.Get.Lucky.feat.Pharrell.mp3',
        );
        expect(q3.artist, 'Daft Punk');
        expect(q3.title, 'Get Lucky');

        final q4 = MusicMetadataService.parseTrackQuery(
          'y2mate.com - Starboy (Official Video) - The Weeknd.mp3',
        );
        expect(q4.artist, 'Starboy');
        expect(q4.title, 'The Weeknd');

        final q5 = MusicMetadataService.parseTrackQuery(
          'ambient_rain_loop.wav',
        );
        expect(q5.artist, isNull);
        expect(q5.title, 'ambient rain loop');
      },
    );

    test('scores exact match above karaoke/remix and handles reversed & soundtrack names', () {
      final daftQuery = MusicMetadataService.parseTrackQuery(
        'Daft Punk - Get Lucky.mp3',
      );
      final exact = MusicMetadataService.scoreCandidate(
        query: daftQuery,
        trackName: 'Get Lucky',
        artistName: 'Daft Punk',
        albumName: 'Random Access Memories',
      );
      final karaoke = MusicMetadataService.scoreCandidate(
        query: daftQuery,
        trackName: 'Get Lucky (Karaoke Version)',
        artistName: 'Daft Punk Tribute Band',
      );
      final unrelated = MusicMetadataService.scoreCandidate(
        query: daftQuery,
        trackName: 'Totally Different Song',
        artistName: 'Unknown Artist',
      );
      expect(exact, greaterThan(80));
      expect(exact, greaterThan(karaoke));
      expect(unrelated, lessThan(42));

      // Reversed "Title - Artist"
      final reversedQuery = MusicMetadataService.parseTrackQuery(
        'Starboy - The Weeknd.mp3',
      );
      expect(
        MusicMetadataService.scoreCandidate(
          query: reversedQuery,
          trackName: 'Starboy',
          artistName: 'The Weeknd',
        ),
        greaterThan(80),
      );

      // Soundtrack "Title - Movie/Album"
      final movieQuery = MusicMetadataService.parseTrackQuery(
        'Kesariya - Brahmastra.mp3',
      );
      expect(
        MusicMetadataService.scoreCandidate(
          query: movieQuery,
          trackName: 'Kesariya',
          artistName: 'Arijit Singh',
          albumName: 'Brahmastra (Original Motion Picture Soundtrack)',
        ),
        greaterThan(70),
      );

      // Singular/plural typo & rejecting Baby Lullabies ("Harley in Hawaii.mp3")
      final harleyQuery = MusicMetadataService.parseTrackQuery(
        'Harley in Hawaii.mp3',
      );
      final katyScore = MusicMetadataService.scoreCandidate(
        query: harleyQuery,
        trackName: 'Harleys in Hawaii',
        artistName: 'Katy Perry',
        albumName: 'Smile',
        resultIndex: 0,
      );
      final lullabyScore = MusicMetadataService.scoreCandidate(
        query: harleyQuery,
        trackName: 'Harley in Hawaii',
        artistName: 'Sweet Baby Lullabies',
        albumName: 'Baby Lullabies Versions of Pop Hits',
        resultIndex: 2,
      );
      expect(katyScore, greaterThan(90));
      expect(lullabyScore, lessThan(42));

      // Non-noise parenthetical movie/album hint ("Aari Aari (Dhurandhar).mp3")
      final aariQuery = MusicMetadataService.parseTrackQuery(
        'Aari Aari (Dhurandhar).mp3',
      );
      expect(aariQuery.title, 'Aari Aari');
      expect(aariQuery.albumHint, 'Dhurandhar');
      final movieMatch = MusicMetadataService.scoreCandidate(
        query: aariQuery,
        trackName: 'Aari Aari',
        artistName: 'Shashwat Sachdev',
        albumName: 'Dhurandhar',
        resultIndex: 0,
      );
      final devotionalMismatch = MusicMetadataService.scoreCandidate(
        query: aariQuery,
        trackName: 'Aari Aari',
        artistName: 'Bajrang Veer',
        albumName: 'Jai Hanuman',
        resultIndex: 1,
      );
      expect(movieMatch, greaterThan(devotionalMismatch + 25));

      final wrongMovie = MusicMetadataService.scoreCandidate(
        query: aariQuery,
        trackName: 'Aari Aari',
        artistName: 'Shashwat Sachdev',
        albumName: 'Satellite Shankar (Original Motion Picture Soundtrack)',
      );
      expect(wrongMovie, lessThan(42));
      final metadataService = MusicMetadataService();
      addTearDown(metadataService.dispose);
      expect(
        metadataService.fallbackFor('Aari Aari (Dhurandhar).mp3').album,
        'Dhurandhar',
      );
    });
  });

  group('MiniAudioPlayer modernized UI', () {
    testWidgets('opens the expanded player directly', (tester) async {
      final track = _audioItem('1', 'Daft Punk - Get Lucky.mp3');
      final service = _FakeAudioPlaybackService([track]);
      addTearDown(service.dispose);
      final meta = _FakeMetadataService({});

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );

      MiniAudioPlayer.showExpandedPlayer(
        tester.element(find.byType(Scaffold)),
        service: service,
        metadataService: meta,
      );
      await tester.pumpAndSettle();

      expect(find.text('Playing'), findsOneWidget);
      expect(find.text('Daft Punk - Get Lucky.mp3'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('hides expand icon & lyrics, shows Playing and Up next tabs', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final track1 = _audioItem('1', 'Daft Punk - Get Lucky.mp3');
      final track2 = _audioItem('2', 'Coldplay - Yellow.mp3');
      final service = _FakeAudioPlaybackService([track1, track2]);
      addTearDown(service.dispose);

      final meta = _FakeMetadataService({
        track1.name: const MusicMetadata(
          displayTitle: 'Get Lucky',
          artist: 'Daft Punk',
          album: 'Random Access Memories',
        ),
        track2.name: const MusicMetadata(
          displayTitle: 'Yellow',
          artist: 'Coldplay',
        ),
      });

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            bottomNavigationBar: MiniAudioPlayer(
              service: service,
              metadataService: meta,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Expand icon must be removed from mini player and original filename kept.
      expect(find.byIcon(Icons.open_in_full_rounded), findsNothing);
      expect(find.text('Daft Punk - Get Lucky.mp3'), findsOneWidget);
      expect(find.text('Daft Punk'), findsOneWidget);

      // Tap mini player title to open expanded sheet.
      await tester.tap(find.text('Daft Punk - Get Lucky.mp3'));
      await tester.pumpAndSettle();

      expect(find.text('Playing'), findsOneWidget);
      expect(find.text('Lyrics'), findsNothing);
      expect(find.text('Up next (2)'), findsWidgets);

      // Switch to Up next tab and verify modernized pinned card + upcoming queue.
      await tester.tap(find.text('Up next (2)').first);
      await tester.pumpAndSettle();
      expect(find.text('NOW PLAYING'), findsOneWidget);
      expect(find.text('IN QUEUE'), findsOneWidget);
      expect(find.text('Coldplay - Yellow.mp3'), findsOneWidget);
      expect(find.text('Shuffle'), findsOneWidget);
      expect(find.text('Repeat off'), findsOneWidget);

      // Toggle shuffle & repeat pills.
      await tester.tap(find.text('Shuffle'));
      await tester.tap(find.text('Repeat off'));
      await tester.pumpAndSettle();
      expect(find.text('Shuffle on'), findsOneWidget);
      expect(find.text('Repeat all'), findsOneWidget);

      // Tap upcoming track to switch playback.
      await tester.tap(find.text('Coldplay - Yellow.mp3'));
      await tester.pumpAndSettle();
      expect(service.currentIndex, 1);

      expect(tester.takeException(), isNull);
    });

    testWidgets('prefetch during build never triggers setState-during-build', (
      tester,
    ) async {
      final track = _audioItem('1', 'Daft Punk - Get Lucky.mp3');
      final service = _FakeAudioPlaybackService([track]);
      final realMeta = MusicMetadataService();
      addTearDown(service.dispose);
      addTearDown(realMeta.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: AppTheme.dark(),
          home: Scaffold(
            bottomNavigationBar: MiniAudioPlayer(
              service: service,
              metadataService: realMeta,
            ),
          ),
        ),
      );
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('Daft Punk - Get Lucky.mp3'), findsOneWidget);
    });

    test(
      'pauseAllExcept pauses all other registered players and skips self',
      () async {
        var playerAPaused = false;
        var playerBPaused = false;
        var playerCPaused = false;

        Future<void> pauseA() async => playerAPaused = true;
        Future<void> pauseB() async => playerBPaused = true;
        Future<void> pauseC() async => playerCPaused = true;

        final unregA = AudioPlaybackService.registerPauseListener(pauseA);
        final unregB = AudioPlaybackService.registerPauseListener(pauseB);
        final unregC = AudioPlaybackService.registerPauseListener(pauseC);
        addTearDown(unregA);
        addTearDown(unregB);
        addTearDown(unregC);

        await AudioPlaybackService.pauseAllExcept(pauseB);
        expect(playerAPaused, isTrue);
        expect(playerBPaused, isFalse);
        expect(playerCPaused, isTrue);

        playerAPaused = false;
        unregA();
        await AudioPlaybackService.pauseAllExcept(pauseB);
        expect(playerAPaused, isFalse);
      },
    );

    test(
      'pauseAllExcept excludes an equivalent bound method tear-off',
      () async {
        final owner = _PauseListener();
        final unregister = AudioPlaybackService.registerPauseListener(
          owner.pause,
        );
        addTearDown(unregister);

        await AudioPlaybackService.pauseAllExcept(owner.pause);

        expect(owner.paused, isFalse);
      },
    );
  });
}
