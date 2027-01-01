import 'dart:io';

import 'package:ferrogram/models/drive_item.dart';
import 'package:ferrogram/models/transfer_task.dart';
import 'package:ferrogram/screens/drive_home_screen.dart';
import 'package:ferrogram/screens/settings_screen.dart';
import 'package:ferrogram/screens/transfers_sheet.dart';
import 'package:ferrogram/state/drive_controller.dart';
import 'package:ferrogram/theme/app_theme.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

class _FakeDriveController extends DriveController {
  _FakeDriveController(
    this._mockItems, {
    this.mockTransfers = const [],
    List<DriveItem> mockContinueWatchingItems = const [],
  }) : mockContinueWatchingItems = List.of(mockContinueWatchingItems);

  final List<DriveItem> _mockItems;
  final List<TransferTask> mockTransfers;
  final List<DriveItem> mockContinueWatchingItems;
  bool requestedOffscreenThumbnail = false;

  @override
  bool get initializing => false;

  @override
  bool get isReady => true;

  @override
  List<DriveItem> get items => _mockItems;

  @override
  List<TransferTask> get transfers => mockTransfers;

  @override
  List<DriveItem> get continueWatchingItems => mockContinueWatchingItems;

  @override
  File? getCachedThumbnail(DriveItem item) => null;

  @override
  bool isThumbnailChecked(DriveItem item) => false;

  @override
  void ensureThumbnail(DriveItem item, {bool allowOffscreenFolder = false}) {
    requestedOffscreenThumbnail = allowOffscreenFolder;
  }

  @override
  Future<void> removeFromContinueWatching(String itemId) async {
    mockContinueWatchingItems.removeWhere((item) => item.id == itemId);
    notifyListeners();
  }
}

class _MoveRecordingController extends _FakeDriveController {
  _MoveRecordingController(super.mockItems);

  List<String> lastMovedIds = const [];
  String? lastMoveParentId;

  @override
  Future<void> moveItems(List<DriveItem> items, String? newParentId) async {
    lastMovedIds = items.map((e) => e.id).toList();
    lastMoveParentId = newParentId;
  }
}

void main() {
  List<DriveItem> buildMockItems(int count) {
    final now = DateTime.now().toUtc();
    return List.generate(
      count,
      (i) => DriveItem(
        id: 'item_$i',
        name: 'Document_${i + 1}.docx',
        type: DriveItemType.file,
        size: 1024 * (i + 1),
        createdAt: now,
        updatedAt: now,
      ),
    );
  }

  testWidgets(
    'Continue Watching requests thumbnails for videos outside the current folder',
    (tester) async {
      final now = DateTime.now().toUtc();
      final video = DriveItem(
        id: 'nested-video',
        parentId: 'nested-folder',
        name: 'Lecture.mp4',
        type: DriveItemType.file,
        mimeType: 'video/mp4',
        chunks: const [FileChunk(index: 0, messageId: 1, size: 10)],
        playbackPositionMs: 20_000,
        playbackDurationMs: 100_000,
        lastWatchedAtMs: now.millisecondsSinceEpoch,
        createdAt: now,
        updatedAt: now,
      );
      final controller = _FakeDriveController(
        buildMockItems(1),
        mockContinueWatchingItems: [video],
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<DriveController>.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const DriveHomeScreen(),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Continue Watching'), findsOneWidget);
      expect(controller.requestedOffscreenThumbnail, isTrue);
      expect(tester.takeException(), isNull);

      await tester.tap(find.byTooltip('Remove from Continue Watching'));
      await tester.pumpAndSettle();
      expect(find.text('The video file will not be deleted.'), findsOneWidget);

      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(controller.mockContinueWatchingItems, hasLength(1));

      await tester.tap(find.byTooltip('Remove from Continue Watching'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await tester.pumpAndSettle();

      expect(controller.mockContinueWatchingItems, isEmpty);
      expect(find.text('Continue Watching'), findsNothing);
    },
  );

  testWidgets(
    'Sync conflicts option is in Settings and not in Drive sidebar',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final controller = _FakeDriveController(const []);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<DriveController>.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const DriveHomeScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Sync conflicts'), findsNothing);

      await tester.pumpWidget(
        ChangeNotifierProvider<DriveController>.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const SettingsScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Sync conflicts'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('internal long-press drag moves item into a target folder tile',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final now = DateTime.now().toUtc();
      final folder = DriveItem(
        id: 'folder_1',
        name: 'TargetFolder',
        type: DriveItemType.folder,
        size: 0,
        createdAt: now,
        updatedAt: now,
      );
      final file = DriveItem(
        id: 'file_1',
        name: 'Notes.txt',
        type: DriveItemType.file,
        size: 512,
        createdAt: now,
        updatedAt: now,
      );
      final controller = _MoveRecordingController([folder, file]);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<DriveController>.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const DriveHomeScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final fileCenter = tester.getCenter(find.text('Notes.txt'));
      final folderCenter = tester.getCenter(find.text('TargetFolder'));

      final gesture = await tester.startGesture(
        fileCenter,
        kind: PointerDeviceKind.touch,
      );
      await tester.pump(const Duration(milliseconds: 600));
      await gesture.moveTo(folderCenter);
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();

      expect(controller.lastMovedIds, equals(['file_1']));
      expect(controller.lastMoveParentId, equals('folder_1'));
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mouse marquee keeps Continue Watching visible so grid does not jump',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final now = DateTime.now().toUtc();
      final video = DriveItem(
        id: 'cw-video',
        name: 'Lecture.mp4',
        type: DriveItemType.file,
        mimeType: 'video/mp4',
        chunks: const [FileChunk(index: 0, messageId: 1, size: 10)],
        playbackPositionMs: 20_000,
        playbackDurationMs: 100_000,
        lastWatchedAtMs: now.millisecondsSinceEpoch,
        createdAt: now,
        updatedAt: now,
      );
      final controller = _FakeDriveController(
        buildMockItems(4),
        mockContinueWatchingItems: [video],
      );
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<DriveController>.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const DriveHomeScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final beforeRect = tester.getRect(find.text('Document_1.docx'));
      final gesture = await tester.startGesture(
        Offset(beforeRect.left - 24, beforeRect.top),
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryMouseButton,
      );
      await gesture.moveTo(Offset(beforeRect.right + 40, beforeRect.bottom + 8));
      await tester.pump();

      expect(find.text('1 selected'), findsOneWidget);
      expect(find.text('Continue Watching'), findsOneWidget);
      expect(tester.getRect(find.text('Document_1.docx')).top, beforeRect.top);

      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 100));
      expect(find.text('Continue Watching'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('mouse drag selects multiple items and empty click clears selection',
    (tester) async {
      tester.view.physicalSize = const Size(1200, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final controller = _FakeDriveController(buildMockItems(5));
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<DriveController>.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const DriveHomeScreen(),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final firstRect = tester.getRect(find.text('Document_1.docx'));
      final thirdRect = tester.getRect(find.text('Document_3.docx'));

      // Start mouse drag from slightly left of Document_1 down past Document_3.
      final start = Offset(firstRect.left - 24, firstRect.top);
      final end = Offset(thirdRect.right + 40, thirdRect.bottom + 8);

      final gesture = await tester.startGesture(
        start,
        kind: PointerDeviceKind.mouse,
        buttons: kPrimaryMouseButton,
      );
      await gesture.moveTo(end);
      await tester.pump();

      expect(find.text('3 selected'), findsOneWidget);
      expect(find.text('3 files · 6.0 KB'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);
      expect(find.text('Move'), findsOneWidget);
      expect(
        find.text('Trash'),
        findsNWidgets(2),
      ); // Sidebar + selection bar pill

      // On wide desktop screens, the rightmost action button ("Trash" pill in app bar)
      // must be pinned near the right edge rather than floating in the middle.
      final trashPillRect = tester.getRect(find.text('Trash').last);
      expect(trashPillRect.right, greaterThan(1100));

      await gesture.up();
      await tester.pumpAndSettle(const Duration(milliseconds: 100));

      expect(find.text('3 selected'), findsOneWidget);

      // Clicking empty space below the list clears selection.
      await tester.tapAt(const Offset(600, 740), kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();

      expect(find.text('3 selected'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('selection bar fits cleanly on narrow mobile screen (360x720)', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final controller = _FakeDriveController(buildMockItems(3));
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<DriveController>.value(
        value: controller,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const DriveHomeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Long-press first item to enter selection mode on mobile.
    await tester.longPress(find.text('Document_1.docx'));
    await tester.pumpAndSettle();

    expect(find.text('1 selected'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('touch drag does not activate marquee selection', (tester) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final controller = _FakeDriveController(buildMockItems(4));
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<DriveController>.value(
        value: controller,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const DriveHomeScreen(),
        ),
      ),
    );
    await tester.pumpAndSettle();

    final firstRect = tester.getRect(find.text('Document_1.docx'));
    final thirdRect = tester.getRect(find.text('Document_3.docx'));

    final gesture = await tester.startGesture(
      Offset(firstRect.left - 24, firstRect.top),
      kind: PointerDeviceKind.touch,
    );
    await gesture.moveTo(Offset(thirdRect.right, thirdRect.bottom));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(find.textContaining('selected'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('floating live upload progress card displays on main screen', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1200, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });

    final task = TransferTask(
      id: 't1',
      fileName: 'vacation.mp4',
      direction: TransferDirection.upload,
      totalBytes: 10 * 1024 * 1024,
      transferredBytes: 4 * 1024 * 1024,
      status: TransferStatus.running,
      detail: 'Uploading…',
    )..bytesPerSecond = 2 * 1024 * 1024;

    final controller = _FakeDriveController(
      buildMockItems(2),
      mockTransfers: [task],
    );
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      ChangeNotifierProvider<DriveController>.value(
        value: controller,
        child: MaterialApp(
          theme: AppTheme.dark(),
          home: const DriveHomeScreen(),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Uploading vacation.mp4'), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'modern TransfersSheet renders active upload with badges and controls',
    (tester) async {
      tester.view.physicalSize = const Size(800, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final task = TransferTask(
        id: 't1',
        fileName: 'EdStatsData.xlsx',
        direction: TransferDirection.upload,
        totalBytes: 53100000,
        transferredBytes: 41000000,
        status: TransferStatus.running,
        detail: 'Uploading…',
      )..bytesPerSecond = 1400000;

      final controller = _FakeDriveController(const [], mockTransfers: [task]);
      addTearDown(controller.dispose);

      await tester.pumpWidget(
        ChangeNotifierProvider<DriveController>.value(
          value: controller,
          child: MaterialApp(
            theme: AppTheme.dark(),
            home: const Scaffold(body: TransfersSheet()),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('Transfers'), findsOneWidget);
      expect(find.text('1 active'), findsOneWidget);
      expect(find.text('EdStatsData.xlsx'), findsOneWidget);
      expect(find.text('77%'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
