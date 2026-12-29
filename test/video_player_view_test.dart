import 'dart:io';

import 'package:ferrogram/models/drive_item.dart';
import 'package:ferrogram/services/playback_position_service.dart';
import 'package:ferrogram/widgets/video_player_view.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _InMemoryPositionService extends PlaybackPositionService {
  final Map<String, Duration> _mem = {};

  @override
  Future<Duration?> getPosition(String itemId) async => _mem[itemId];

  @override
  Future<void> savePosition({
    required String itemId,
    required Duration position,
    required Duration duration,
  }) async {
    _mem[itemId] = position;
  }

  @override
  Future<void> clearPosition(String itemId) async {
    _mem.remove(itemId);
  }
}

class _FakeVideoBackend extends FerroVideoBackend {
  final ChangeNotifier _notifier = ChangeNotifier();

  Duration _pos = const Duration(seconds: 30);
  final Duration _dur = const Duration(minutes: 5);
  final Duration _buf = const Duration(minutes: 2);
  bool _playing = true;
  final bool _buffering = false;
  bool _completed = false;
  double _volume = 1.0;
  double _rate = 1.0;
  int seeks = 0;

  @override
  Listenable get listenable => _notifier;

  @override
  Duration get position => _pos;

  @override
  Duration get duration => _dur;

  @override
  Duration get buffered => _buf;

  @override
  double get aspectRatio => 16 / 9;

  @override
  int get width => 1920;

  @override
  int get height => 1080;

  @override
  bool get isPlaying => _playing;

  @override
  bool get isBuffering => _buffering;

  @override
  bool get isCompleted => _completed;

  @override
  double get volume => _volume;

  @override
  double get playbackRate => _rate;

  @override
  Widget buildVideoSurface() => const ColoredBox(color: Colors.black);

  @override
  Future<void> play() async {
    _playing = true;
    _completed = false;
    _notifier.notifyListeners();
  }

  @override
  Future<void> pause() async {
    _playing = false;
    _notifier.notifyListeners();
  }

  @override
  Future<void> seekTo(Duration position) async {
    _pos = position;
    seeks++;
    _notifier.notifyListeners();
  }

  @override
  Future<void> setVolume(double volume) async {
    _volume = volume;
    _notifier.notifyListeners();
  }

  @override
  Future<void> setPlaybackRate(double rate) async {
    _rate = rate;
    _notifier.notifyListeners();
  }
}

void main() {
  test(
    'PlaybackPositionService persists, resumes, and clears near end',
    () async {
      final dir = await Directory.systemTemp.createTemp('fg_playback_pos_test');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final file = File('${dir.path}/positions.json');
      final svc = PlaybackPositionService(storageFileOverride: file);

      // Too early -> ignored.
      await svc.savePosition(
        itemId: 'v1',
        position: const Duration(seconds: 2),
        duration: const Duration(minutes: 2),
      );
      expect(await svc.getPosition('v1'), isNull);

      // Valid mid-video position -> persisted across reloads.
      await svc.savePosition(
        itemId: 'v1',
        position: const Duration(seconds: 75),
        duration: const Duration(minutes: 5),
      );
      final svc2 = PlaybackPositionService(storageFileOverride: file);
      expect(await svc2.getPosition('v1'), const Duration(seconds: 75));

      // Near end -> cleared.
      await svc2.savePosition(
        itemId: 'v1',
        position: const Duration(seconds: 295),
        duration: const Duration(minutes: 5),
      );
      expect(await svc2.getPosition('v1'), isNull);
    },
  );

  testWidgets('VideoPlayerView supports speed, loop, aspect, info, and seek', (
    tester,
  ) async {
    final posSvc = _InMemoryPositionService();
    final backend = _FakeVideoBackend();
    var fullscreenCalls = 0;
    final now = DateTime.now().toUtc();
    final item = DriveItem(
      id: 'video-1',
      name: 'Demo.mp4',
      type: DriveItemType.file,
      size: 42 * 1024 * 1024,
      mimeType: 'video/mp4',
      createdAt: now,
      updatedAt: now,
    );

    tester.view.physicalSize = const Size(1280, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: VideoPlayerView(
            item: item,
            backend: backend,
            isStreaming: true,
            isFullscreen: false,
            onToggleFullscreen: () => fullscreenCalls++,
            positionService: posSvc,
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('0:30 / 5:00'), findsOneWidget);
    expect(find.text('1×'), findsOneWidget);

    final volumeButton = find.byTooltip('Mute (M)');
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(volumeButton));
    await mouse.moveTo(tester.getCenter(volumeButton));
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('video-volume-hover-slider')),
      findsOneWidget,
    );
    await tester.tap(find.byKey(const ValueKey('video-volume-hover-slider')));
    await tester.pump();
    expect(backend.volume, closeTo(0.5, 0.1));
    await mouse.moveTo(
      tester.getCenter(find.byTooltip('Forward 10s (L / →)').first),
    );
    await tester.pump(const Duration(milliseconds: 220));

    // Seek forward 10s.
    await tester.tap(find.byTooltip('Forward 10s (L / →)').first);
    await tester.pump();
    expect(backend.position, const Duration(seconds: 40));

    // Toggle loop.
    await tester.tap(find.byTooltip('Loop off'));
    await tester.pump();
    expect(find.byTooltip('Loop on'), findsOneWidget);

    // Cycle aspect ratio.
    await tester.tap(find.byTooltip('Aspect ratio: Fit (R)'));
    await tester.pump();
    expect(find.byTooltip('Aspect ratio: Fill (R)'), findsOneWidget);

    // Open Video Info popover.
    await tester.tap(find.byTooltip('Video info'));
    await tester.pump();
    expect(find.text('1920 × 1080'), findsOneWidget);
    expect(find.text('HTTP Range stream'), findsOneWidget);

    // Toggle fullscreen.
    await tester.tap(find.byTooltip('Fullscreen (F)'));
    await tester.pump();
    expect(fullscreenCalls, 1);

    // Unmount and settle timers cleanly.
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });

  testWidgets('VideoPlayerView keeps controls usable on phone widths', (
    tester,
  ) async {
    final now = DateTime.now().toUtc();
    final item = DriveItem(
      id: 'video-compact',
      name: 'Compact.mp4',
      type: DriveItemType.file,
      size: 12 * 1024 * 1024,
      mimeType: 'video/mp4',
      createdAt: now,
      updatedAt: now,
    );

    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        home: Scaffold(
          body: VideoPlayerView(
            item: item,
            backend: _FakeVideoBackend(),
            isStreaming: false,
            isFullscreen: false,
            onToggleFullscreen: () {},
            positionService: _InMemoryPositionService(),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byTooltip('More playback options'), findsOneWidget);
    expect(find.byTooltip('Playback speed ([ / ])'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('More playback options'));
    await tester.pumpAndSettle();
    expect(find.text('Aspect ratio: Fit'), findsOneWidget);
    expect(find.text('Loop video'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 2));
  });
}
