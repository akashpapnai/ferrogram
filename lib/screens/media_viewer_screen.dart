import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';
import 'package:provider/provider.dart';
import 'package:video_player/video_player.dart';

import '../models/drive_item.dart';
import '../models/storage_breakdown.dart';
import '../models/transfer_task.dart';
import '../services/desktop_video_controller.dart';
import '../services/format_utils.dart';
import '../services/image_ocr_service.dart';
import '../services/media_session_service.dart';
import '../services/pdf_reading_position_service.dart';
import '../services/pip_service.dart';
import '../services/spreadsheet_parser.dart';
import '../services/subtitle_parser.dart';
import '../services/text_preview_service.dart';
import '../services/zip_service.dart';
import '../state/drive_controller.dart';
import '../widgets/audio_preview.dart';
import '../widgets/code_preview.dart';
import '../widgets/find_replace_bar.dart';
import '../widgets/spreadsheet_preview.dart';
import '../widgets/video_player_view.dart';
import '../widgets/zip_preview.dart';

class PdfTooLargeException implements Exception {
  const PdfTooLargeException(this.message);
  final String message;

  @override
  String toString() => message;
}

class MediaViewerScreen extends StatefulWidget {
  const MediaViewerScreen({
    super.key,
    required this.items,
    required this.initialIndex,
    required this.onDownload,
    required this.onShowDetails,
  });

  final List<DriveItem> items;
  final int initialIndex;
  final void Function(DriveItem item) onDownload;
  final void Function(DriveItem item) onShowDetails;

  /// Hard file-size cap for in-app PDF rendering so huge PDFs don't stall or
  /// exhaust memory (especially on Android). Larger PDFs prompt to download.
  static const int maxPdfPreviewBytes = 25 * 1024 * 1024; // 25 MB

  static void checkPdfSizeLimit(DriveItem item) {
    if (item.size > maxPdfPreviewBytes) {
      final sizeMb = (item.size / (1024 * 1024)).toStringAsFixed(1);
      final limitMb = (maxPdfPreviewBytes / (1024 * 1024)).toStringAsFixed(0);
      throw PdfTooLargeException(
        'This PDF ($sizeMb MB) is too large to open in-app. '
        'Preview supports PDFs up to $limitMb MB. '
        'Save it to your device to open it in a PDF reader.',
      );
    }
  }

  static bool isPdf(DriveItem item) {
    if (!item.isFile) return false;
    final mime = (item.mimeType ?? '').toLowerCase();
    final name = item.name.toLowerCase();
    return mime == 'application/pdf' || name.endsWith('.pdf');
  }

  static bool isSpreadsheet(DriveItem item) {
    if (!item.isFile) return false;
    final mime = (item.mimeType ?? '').toLowerCase();
    final name = item.name.toLowerCase();
    return name.endsWith('.xlsx') ||
        name.endsWith('.xlsm') ||
        name.endsWith('.csv') ||
        name.endsWith('.tsv') ||
        mime ==
            'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet' ||
        mime == 'text/csv' ||
        mime == 'text/tab-separated-values';
  }

  static bool isAudio(DriveItem item) {
    if (!item.isFile) return false;
    return StorageCategory.classify(
          mimeType: item.mimeType,
          fileName: item.name,
        ) ==
        StorageCategory.audio;
  }

  static bool isTextCode(DriveItem item) {
    if (!item.isFile) return false;
    return TextPreviewService.isTextOrCode(
      mimeType: item.mimeType,
      fileName: item.name,
    );
  }

  static bool isZip(DriveItem item) {
    if (!item.isFile) return false;
    return ZipService.isZipFile(mimeType: item.mimeType, fileName: item.name);
  }

  static bool canPreview(DriveItem item) {
    if (!item.isFile) return false;
    if (isPdf(item) || isSpreadsheet(item) || isZip(item) || isTextCode(item)) {
      return true;
    }
    final cat = StorageCategory.classify(
      mimeType: item.mimeType,
      fileName: item.name,
    );
    return cat == StorageCategory.images ||
        cat == StorageCategory.videos ||
        cat == StorageCategory.audio;
  }

  static bool isVideo(DriveItem item) {
    return StorageCategory.classify(
          mimeType: item.mimeType,
          fileName: item.name,
        ) ==
        StorageCategory.videos;
  }

  @override
  State<MediaViewerScreen> createState() => _MediaViewerScreenState();
}

class _MediaViewerScreenState extends State<MediaViewerScreen> {
  late final String _videoSessionOwner =
      'video-viewer-${identityHashCode(this)}';
  final TransformationController _zoomCtrl = TransformationController();
  final PdfViewerController _pdfCtrl = PdfViewerController();
  final GlobalKey<AudioPreviewState> _audioPreviewKey = GlobalKey();
  late final PdfTextSearcher _pdfSearcher = PdfTextSearcher(_pdfCtrl)
    ..addListener(_onPdfSearchChanged);
  final TextEditingController _pdfFindCtrl = TextEditingController();
  bool _showPdfSearch = false;
  bool _pdfSearchCaseSensitive = false;
  List<SubtitleCue> _videoSubtitles = const [];
  List<SubtitleTrackOption> _subtitleTracks = const [];
  final Map<String, List<SubtitleCue>> _loadedSubtitleCues = {};
  final Map<String, DriveItem> _sidecarSubtitleItems = {};
  String? _activeSubtitleTrackId;
  bool _inPipMode = false;
  bool _ocrRunning = false;
  OcrResult? _ocrResult;
  bool _showOcrOverlay = false;
  double? _ocrImageAspectRatio;
  Timer? _ocrHoldTimer;
  int? _ocrDownPointer;
  Offset? _ocrDownLocalPos;
  OcrTextBlock? _selectedOcrBlock;
  bool _suppressNextImageTap = false;
  final FocusNode _focusNode = FocusNode();

  late int _currentIndex;
  double _dragOffsetX = 0;
  bool _isDragging = false;
  bool _isZoomed = false;
  TransferControl _control = TransferControl();
  int _loadToken = 0;
  int _navToken = 0;

  File? _cachedFile;
  File? _previewThumb;
  Uri? _streamUri;
  SpreadsheetWorkbook? _workbook;
  TextPreviewResult? _textPreview;
  ZipListing? _zipListing;
  VideoPlayerController? _videoCtrl;
  DesktopVideoController? _desktopVideoCtrl;
  Future<void>? _disposingVideo;
  DriveController? _driveController;
  bool _loading = true;
  bool _isStreaming = false;
  bool _showControls = true;
  bool _isFullscreen = false;
  int? _pdfPage;
  int? _pdfPageCount;
  int? _resumedPdfPage;
  Timer? _pdfSaveTimer;
  Timer? _pdfResumePillTimer;
  bool _pdfResumeChecked = false;
  bool _pdfJumpInFlight = false;
  String _stage = 'Preparing…';
  int _received = 0;
  int _total = 0;
  String? _error;
  bool _tooLargeSpreadsheet = false;
  bool _tooLargePdf = false;
  bool _tooLargeZip = false;
  bool _binaryTextFile = false;
  Duration _audioPreviewPosition = Duration.zero;
  bool _audioPreviewPlaying = false;
  bool _audioHandoffInProgress = false;
  bool _audioStreamTransferred = false;

  DriveItem get _item => widget.items[_currentIndex];
  bool get _isVideo => MediaViewerScreen.isVideo(_item);
  bool get _isAudio => MediaViewerScreen.isAudio(_item);
  bool get _isPdf => MediaViewerScreen.isPdf(_item);
  bool get _isSpreadsheet => MediaViewerScreen.isSpreadsheet(_item);
  bool get _isTextCode => MediaViewerScreen.isTextCode(_item);
  bool get _isZip => MediaViewerScreen.isZip(_item);

  Future<void> _savePlaybackPosition(
    String itemId,
    Duration position,
    Duration duration,
    bool syncNow,
  ) async {
    final controller = _driveController;
    if (controller == null) return;
    await controller.savePlaybackPosition(
      itemId: itemId,
      position: position,
      duration: duration,
      syncNow: syncNow,
    );
  }
  bool get _isStandaloneDoc =>
      _isPdf || _isSpreadsheet || _isTextCode || _isZip;
  bool get _supportsMobileVideo =>
      Platform.isAndroid || Platform.isIOS || Platform.isMacOS;
  bool get _supportsDesktopVideo => DesktopVideoController.isSupported;
  bool get _canStreamPdf {
    if (!_isPdf || _item.chunks.isEmpty) return false;
    if (!_item.encrypted) return true;
    return _driveController?.hasPassphrase ?? false;
  }

  bool get _canStreamDirectly {
    if ((!_isVideo && !_isAudio) || _item.chunks.isEmpty) return false;
    if (!_item.encrypted) return true;
    return _driveController?.hasPassphrase ?? false;
  }

  bool get _hasPrev => !_isStandaloneDoc && _currentIndex > 0;
  bool get _hasNext =>
      !_isStandaloneDoc && _currentIndex < widget.items.length - 1;

  @override
  void initState() {
    super.initState();
    _currentIndex = widget.items.isEmpty
        ? 0
        : widget.initialIndex.clamp(0, widget.items.length - 1);
    _zoomCtrl.addListener(_onZoomChanged);
    _driveController = context.read<DriveController>()
      ..pauseBackgroundThumbnails();
    PipService.instance.attachAndroidListener((inPip) {
      if (mounted && _inPipMode != inPip) {
        setState(() {
          _inPipMode = inPip;
          if (inPip) _showControls = false;
        });
      }
    });
    if (widget.items.isNotEmpty) {
      _loadCurrentItem();
    }
  }

  void _onZoomChanged() {
    final zoomed = _zoomCtrl.value.getMaxScaleOnAxis() > 1.05;
    if (zoomed != _isZoomed && mounted) {
      setState(() => _isZoomed = zoomed);
    }
  }

  Future<void> _goToIndex(int index) async {
    if (index < 0 || index >= widget.items.length || index == _currentIndex) {
      return;
    }
    final navToken = ++_navToken;
    final prevItem = _item;
    final wasStreamingAudio = _isAudio && _isStreaming;
    _control.cancel();
    unawaited(MediaSessionService.instance.clear(_videoSessionOwner));
    _control = TransferControl();
    // Abort any active loopback HTTP stream for the outgoing item BEFORE
    // pausing or disposing GStreamer/mpv players so `GST_STATE_NULL` never
    // deadlocks the GTK/Dart main thread on Linux.
    _driveController?.abortMediaStreamsFor(prevItem.id);
    if (wasStreamingAudio) {
      if (Platform.isLinux) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
      }
      if (!mounted || navToken != _navToken) return;
      try {
        await _audioPreviewKey.currentState
            ?.pauseForHandoff()
            .timeout(const Duration(milliseconds: 250));
      } catch (_) {}
      if (!mounted || navToken != _navToken) return;
    }
    _videoCtrl?.removeListener(_onVideoTick);
    final prevVideo = _videoCtrl;
    _videoCtrl = null;
    if (prevVideo != null) {
      final priorDispose = _disposingVideo;
      _disposingVideo = () async {
        await priorDispose;
        try {
          await prevVideo.pause();
        } catch (_) {}
        try {
          await prevVideo.dispose();
        } catch (_) {}
      }();
    }
    _desktopVideoCtrl?.removeListener(_onDesktopVideoTick);
    _desktopVideoCtrl?.dispose();
    _desktopVideoCtrl = null;

    _lastVideoPlaying = false;
    _lastVideoBuffering = false;
    _lastVideoMuted = false;
    _lastVideoInitialized = false;
    _zoomCtrl.value = Matrix4.identity();

    setState(() {
      _dragOffsetX = 0;
      _isDragging = false;
      _currentIndex = index;
      _cachedFile = null;
      _audioPreviewPosition = Duration.zero;
      _audioPreviewPlaying = false;
      _audioHandoffInProgress = false;
      _streamUri = null;
      _workbook = null;
      _textPreview = null;
      _zipListing = null;
      _isStreaming = false;
      _pdfPage = null;
      _pdfPageCount = null;
      _received = 0;
      _total = _item.size;
      _error = null;
      _tooLargeSpreadsheet = false;
      _tooLargePdf = false;
      _tooLargeZip = false;
      _binaryTextFile = false;
      _isFullscreen = false;
      _showControls = true;
    });
    _loadCurrentItem();
  }

  Future<void> _loadCurrentItem() async {
    final token = ++_loadToken;
    final currentItem = _item;
    final currentControl = _control;
    final controller = context.read<DriveController>();

    if (_isAudio || _isVideo) {
      unawaited(controller.audioPlayback.pauseIfPlaying());
    }
    if (_isVideo) {
      unawaited(_discoverSidecarSubtitles(currentItem, token));
    }

    setState(() {
      _loading = true;
      _error = null;
      _tooLargeSpreadsheet = false;
      _tooLargePdf = false;
      _tooLargeZip = false;
      _binaryTextFile = false;
      _pdfPage = null;
      _pdfPageCount = null;
      _resumedPdfPage = null;
      _pdfResumeChecked = false;
      _pdfJumpInFlight = false;
      _pdfSaveTimer?.cancel();
      _pdfResumePillTimer?.cancel();
      _showPdfSearch = false;
      _pdfFindCtrl.clear();
      _pdfSearcher.resetTextSearch();
      _videoSubtitles = const [];
      _subtitleTracks = const [];
      _loadedSubtitleCues.clear();
      _sidecarSubtitleItems.clear();
      _activeSubtitleTrackId = null;
      _ocrRunning = false;
      _ocrResult = null;
      _showOcrOverlay = false;
      _ocrImageAspectRatio = null;
      _selectedOcrBlock = null;
      _ocrHoldTimer?.cancel();
      _ocrHoldTimer = null;
      _ocrDownPointer = null;
      _ocrDownLocalPos = null;
      _previewThumb = controller.getCachedThumbnail(currentItem);
      _total = currentItem.size;
      _stage = _canStreamDirectly
          ? (currentItem.encrypted
                ? 'Preparing encrypted stream…'
                : 'Starting stream…')
          : 'Connecting…';
    });

    try {
      // Fail fast for oversized spreadsheets, ZIP archives, and non-streamable PDFs.
      if (_isSpreadsheet) {
        SpreadsheetParser.checkSizeLimit(currentItem.name, currentItem.size);
      } else if (_isPdf && !_canStreamPdf) {
        MediaViewerScreen.checkPdfSizeLimit(currentItem);
      } else if (_isZip) {
        ZipService.checkPreviewSizeLimit(currentItem.size);
      }

      // Stream PDFs on demand via HTTP Range requests (unencrypted AND encrypted),
      // while using the instant local file fast path whenever already cached/offline.
      if (_isPdf) {
        final localFile = await controller.getLocalCachedFile(currentItem);
        if (!mounted || token != _loadToken) return;
        if (localFile != null) {
          setState(() {
            _cachedFile = localFile;
            _streamUri = null;
            _isStreaming = false;
            _loading = false;
          });
          return;
        }
        if (_canStreamPdf) {
          setState(
            () => _stage = currentItem.encrypted
                ? 'Preparing encrypted PDF stream…'
                : 'Opening PDF stream…',
          );
          final uri = await controller.getVideoStreamUri(currentItem);
          if (!mounted || token != _loadToken) return;
          setState(() {
            _cachedFile = null;
            _streamUri = uri;
            _isStreaming = true;
            _loading = false;
          });
          return;
        }
      }

      // Large text/code files (> 5 MB) fetch ONLY the first 256 KB via Range
      // request so previewing a 500 MB log never stalls or exhausts RAM.
      if (_isTextCode &&
          currentItem.size > TextPreviewService.maxFullDownloadBytes &&
          currentItem.chunks.isNotEmpty &&
          (!currentItem.encrypted || controller.hasPassphrase)) {
        setState(() => _stage = 'Loading preview slice…');
        final uri = await controller.getVideoStreamUri(currentItem);
        if (!mounted || token != _loadToken) return;
        final preview = await TextPreviewService.loadFromStreamUri(
          uri,
          fileName: currentItem.name,
          totalFileBytes: currentItem.size,
        );
        if (!mounted || token != _loadToken) return;
        setState(() {
          _textPreview = preview;
          _isStreaming = true;
          _loading = false;
        });
        return;
      }

      // Direct HTTP Range streaming for video & audio (unencrypted AND encrypted).
      if (_canStreamDirectly) {
        final uri = await controller.getVideoStreamUri(currentItem);
        if (!mounted || token != _loadToken) return;
        _streamUri = uri;
        _isStreaming = true;

        if (_isAudio) {
          setState(() => _loading = false);
          return;
        }

        if (_supportsMobileVideo) {
          // Wait for any previous MediaCodec decoder to release before opening
          // a new one (prevents native decoder exhaustion crashes on Android).
          await _disposingVideo;
          if (!mounted || token != _loadToken) return;

          final vp = VideoPlayerController.networkUrl(uri);
          try {
            await vp.initialize();
            if (!mounted || token != _loadToken) {
              await vp.dispose();
              return;
            }
            vp.addListener(_onVideoTick);
            await vp.play();
            if (!mounted || token != _loadToken) {
              vp.removeListener(_onVideoTick);
              await vp.dispose();
              return;
            }
            setState(() {
              _videoCtrl = vp;
              _loading = false;
            });
            unawaited(_syncVideoMediaSession());
          } catch (_) {
            vp.removeListener(_onVideoTick);
            await vp.dispose().catchError((Object _) {});
            rethrow;
          }
        } else if (_supportsDesktopVideo) {
          try {
            final dvc = await DesktopVideoController.openUri(uri);
            if (!mounted || token != _loadToken) {
              dvc.dispose();
              return;
            }
            dvc.addListener(_onDesktopVideoTick);
            setState(() {
              _desktopVideoCtrl = dvc;
              _loading = false;
            });
          } catch (_) {
            if (!mounted || token != _loadToken) return;
            setState(() => _loading = false);
          }
        } else {
          setState(() => _loading = false);
        }
        return;
      }

      // Images, docs, ZIPs, and fallback media use cached download.
      final file = await controller.downloadItemToCache(
        currentItem,
        control: currentControl,
        onProgress: (received, total, stage) {
          if (!mounted || token != _loadToken) return;
          setState(() {
            _received = received;
            _total = total > 0 ? total : currentItem.size;
            _stage = stage;
          });
        },
      );

      if (!mounted || token != _loadToken) return;
      _cachedFile = file;

      if (_isSpreadsheet) {
        setState(() => _stage = 'Parsing spreadsheet…');
        final parsed = await SpreadsheetParser.parseFile(file);
        if (!mounted || token != _loadToken) return;
        setState(() {
          _workbook = parsed;
          _loading = false;
        });
      } else if (_isTextCode) {
        setState(() => _stage = 'Reading text preview…');
        final preview = await TextPreviewService.loadFromFile(
          file,
          fileName: currentItem.name,
          totalFileBytes: currentItem.size,
        );
        if (!mounted || token != _loadToken) return;
        setState(() {
          _textPreview = preview;
          _loading = false;
        });
      } else if (_isZip) {
        setState(() => _stage = 'Reading archive index…');
        final listing = await ZipService.listEntries(file);
        if (!mounted || token != _loadToken) return;
        setState(() {
          _zipListing = listing;
          _loading = false;
        });
      } else if (_isPdf || _isAudio) {
        setState(() => _loading = false);
      } else if (_isVideo && _supportsMobileVideo) {
        await _disposingVideo;
        if (!mounted || token != _loadToken) return;

        setState(() => _stage = 'Opening video…');
        final vp = VideoPlayerController.file(file);
        try {
          await vp.initialize();
          if (!mounted || token != _loadToken) {
            await vp.dispose();
            return;
          }
          vp.addListener(_onVideoTick);
          await vp.play();
          if (!mounted || token != _loadToken) {
            vp.removeListener(_onVideoTick);
            await vp.dispose();
            return;
          }
          setState(() {
            _videoCtrl = vp;
            _loading = false;
          });
          unawaited(_syncVideoMediaSession());
        } catch (_) {
          vp.removeListener(_onVideoTick);
          await vp.dispose().catchError((Object _) {});
          rethrow;
        }
      } else if (_isVideo && _supportsDesktopVideo) {
        try {
          final dvc = await DesktopVideoController.openFile(file);
          if (!mounted || token != _loadToken) {
            dvc.dispose();
            return;
          }
          dvc.addListener(_onDesktopVideoTick);
          setState(() {
            _desktopVideoCtrl = dvc;
            _loading = false;
          });
        } catch (_) {
          if (!mounted || token != _loadToken) return;
          setState(() => _loading = false);
        }
      } else {
        setState(() => _loading = false);
      }
    } on TransferCancelledException {
      if (mounted && token == _loadToken) {
        setState(() {
          _loading = false;
          _error = 'Preview cancelled.';
        });
      }
    } on SpreadsheetTooLargeException catch (e) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _tooLargeSpreadsheet = true;
        _error = e.message;
        _loading = false;
      });
    } on PdfTooLargeException catch (e) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _tooLargePdf = true;
        _error = e.message;
        _loading = false;
      });
    } on ZipTooLargeException catch (e) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _tooLargeZip = true;
        _error = e.message;
        _loading = false;
      });
    } on BinaryPreviewException catch (e) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _binaryTextFile = true;
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted || token != _loadToken) return;
      setState(() {
        _error = e.toString();
        _loading = false;
      });
    }
  }

  Future<void> _openPdfTextSheet() async {
    if (!_pdfCtrl.isReady) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('PDF is still loading…')),
      );
      return;
    }
    final doc = _pdfCtrl.document;
    final pageCount = doc.pages.length;
    if (pageCount == 0) return;
    final initialPage = (_pdfPage ?? 1).clamp(1, pageCount);

    Future<String> loadPageText(int pageNumber) async {
      try {
        final raw = await doc.pages[pageNumber - 1].loadText();
        return (raw?.fullText ?? '').trim();
      } catch (_) {
        return '';
      }
    }

    Future<({String text, bool truncated})> loadAllPagesText() async {
      const maxPages = 100;
      const maxChars = 500 * 1024;
      final limit = pageCount < maxPages ? pageCount : maxPages;
      final buf = StringBuffer();
      var truncated = pageCount > maxPages;
      for (var p = 1; p <= limit; p++) {
        final pageText = await loadPageText(p);
        if (pageText.isNotEmpty) {
          if (buf.isNotEmpty) buf.write('\n\n--- Page $p ---\n\n');
          buf.write(pageText);
        }
        if (buf.length >= maxChars) {
          truncated = true;
          break;
        }
      }
      final result = buf.toString();
      return (
        text: result.length > maxChars ? result.substring(0, maxChars) : result,
        truncated: truncated,
      );
    }

    if (!mounted) return;
    var showAll = false;
    var loadingAll = false;
    var requestedInitial = false;
    String? pageText;
    String? allText;
    var allTruncated = false;

    final initialFuture = loadPageText(initialPage);

    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final theme = Theme.of(ctx);
          final activeText = showAll ? (allText ?? '') : (pageText ?? '');
          final isLoading = showAll ? loadingAll : pageText == null;

          if (!requestedInitial) {
            requestedInitial = true;
            initialFuture.then((value) {
              if (!ctx.mounted) return;
              setSheetState(() => pageText = value);
            });
          }

          return SafeArea(
            child: DraggableScrollableSheet(
              initialChildSize: 0.62,
              minChildSize: 0.35,
              maxChildSize: 0.92,
              expand: false,
              builder: (ctx, scrollCtrl) => Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 18),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Copy text from PDF',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        FilledButton.icon(
                          onPressed: isLoading || activeText.isEmpty
                              ? null
                              : () {
                                  Clipboard.setData(
                                    ClipboardData(text: activeText),
                                  );
                                  Navigator.pop(ctx);
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text(
                                        showAll
                                            ? 'Copied text from PDF.'
                                            : 'Copied page $initialPage text.',
                                      ),
                                    ),
                                  );
                                },
                          icon: const Icon(Icons.copy_rounded, size: 16),
                          label: Text(showAll ? 'Copy all' : 'Copy page'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        ChoiceChip(
                          label: Text('Page $initialPage'),
                          selected: !showAll,
                          onSelected: (_) =>
                              setSheetState(() => showAll = false),
                        ),
                        ChoiceChip(
                          label: Text(
                            pageCount == 1
                                ? 'All pages'
                                : 'All pages ($pageCount)',
                          ),
                          selected: showAll,
                          onSelected: (_) async {
                            setSheetState(() => showAll = true);
                            if (allText == null && !loadingAll) {
                              setSheetState(() => loadingAll = true);
                              final res = await loadAllPagesText();
                              if (!ctx.mounted) return;
                              setSheetState(() {
                                allText = res.text;
                                allTruncated = res.truncated;
                                loadingAll = false;
                              });
                            }
                          },
                        ),
                      ],
                    ),
                    if (showAll && allTruncated) ...[
                      const SizedBox(height: 6),
                      Text(
                        'Showing first portion of a large PDF (up to 100 pages / 500 KB).',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.onSurface.withValues(
                            alpha: 0.65,
                          ),
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest
                              .withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: theme.colorScheme.outline.withValues(
                              alpha: 0.25,
                            ),
                          ),
                        ),
                        child: isLoading
                            ? const Center(
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                ),
                              )
                            : activeText.isEmpty
                            ? Center(
                                child: Text(
                                  'No selectable text found on ${showAll ? 'this PDF' : 'page $initialPage'}.',
                                  textAlign: TextAlign.center,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    color: theme.colorScheme.onSurface
                                        .withValues(alpha: 0.65),
                                  ),
                                ),
                              )
                            : SingleChildScrollView(
                                controller: scrollCtrl,
                                child: SelectableText(
                                  activeText,
                                  style: theme.textTheme.bodyMedium?.copyWith(
                                    height: 1.5,
                                  ),
                                ),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  void _onPdfSearchChanged() {
    if (mounted) setState(() {});
  }

  int? get _nextVideoIndex {
    for (var i = _currentIndex + 1; i < widget.items.length; i++) {
      if (MediaViewerScreen.isVideo(widget.items[i])) return i;
    }
    return null;
  }

  int? get _previousVideoIndex {
    for (var i = _currentIndex - 1; i >= 0; i--) {
      if (MediaViewerScreen.isVideo(widget.items[i])) return i;
    }
    return null;
  }

  Future<void> _syncVideoMediaSession() async {
    final controller = _videoCtrl;
    if (controller == null || !_isVideo) return;
    final value = controller.value;
    final nextIndex = _nextVideoIndex;
    final previousIndex = _previousVideoIndex;
    await MediaSessionService.instance.update(
      owner: _videoSessionOwner,
      title: _item.name,
      position: value.position,
      duration: value.duration,
      playing: value.isPlaying,
      onPlay: () async {
        if (!controller.value.isPlaying) await controller.play();
      },
      onPause: () async {
        if (controller.value.isPlaying) await controller.pause();
      },
      onNext: nextIndex == null
          ? null
          : () async {
              _goToIndex(nextIndex);
            },
      onPrevious: previousIndex == null
          ? null
          : () async {
              _goToIndex(previousIndex);
            },
      onSeek: controller.seekTo,
    );
  }

  Future<void> _loadSubtitleFromPicker() async {
    try {
      final files = await FilePicker.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['srt', 'vtt'],
      );
      if (files.isEmpty) return;
      final path = files.first.path;
      if (path == null || path.isEmpty) return;
      final cues = await SubtitleParser.parseFile(File(path));
      if (!mounted) return;
      final trackId = 'local:${files.first.name}';
      setState(() {
        _loadedSubtitleCues[trackId] = cues;
        _subtitleTracks = [
          ..._subtitleTracks.where((t) => t.id != trackId),
          SubtitleTrackOption(id: trackId, label: files.first.name),
        ];
        _activeSubtitleTrackId = trackId;
        _videoSubtitles = cues;
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            cues.isEmpty
                ? 'No subtitle cues found in file.'
                : 'Loaded ${cues.length} subtitle cues.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not load subtitles: $e')));
    }
  }

  Future<void> _discoverSidecarSubtitles(DriveItem video, int token) async {
    final controller = _driveController;
    if (controller == null) return;
    try {
      final siblings = await controller.listSiblingItems(video.parentId);
      if (!mounted || token != _loadToken) return;
      final videoStem = SubtitleParser.stemOf(video.name);
      final matches = <DriveItem>[];
      for (final sibling in siblings) {
        if (!sibling.isFile || sibling.id == video.id) continue;
        if (!SubtitleParser.isSubtitleFileName(sibling.name)) continue;
        final subStem = SubtitleParser.stemOf(sibling.name);
        if (subStem == videoStem || subStem.startsWith('$videoStem.')) {
          matches.add(sibling);
        }
      }
      if (matches.isEmpty) return;

      // Prefer exact match (movie.srt), then alphabetical language variants.
      matches.sort((a, b) {
        final aExact = SubtitleParser.stemOf(a.name) == videoStem ? 0 : 1;
        final bExact = SubtitleParser.stemOf(b.name) == videoStem ? 0 : 1;
        if (aExact != bExact) return aExact.compareTo(bExact);
        return a.name.toLowerCase().compareTo(b.name.toLowerCase());
      });

      final tracks = <SubtitleTrackOption>[];
      for (final sub in matches) {
        final subStem = SubtitleParser.stemOf(sub.name);
        final suffix = subStem.length > videoStem.length + 1
            ? subStem.substring(videoStem.length + 1).toUpperCase()
            : 'Default';
        final ext = sub.name.contains('.')
            ? sub.name.split('.').last.toUpperCase()
            : 'SUB';
        final id = 'drive:${sub.id}';
        _sidecarSubtitleItems[id] = sub;
        tracks.add(SubtitleTrackOption(id: id, label: '$suffix ($ext)'));
      }

      if (!mounted || token != _loadToken) return;
      setState(() {
        _subtitleTracks = [
          ...tracks,
          ..._subtitleTracks.where((t) => t.id.startsWith('local:')),
        ];
      });

      // Automatically load the best matching sidecar track in the background.
      if (_activeSubtitleTrackId == null && tracks.isNotEmpty) {
        await _selectSubtitleTrack(tracks.first.id, token: token);
      }
    } catch (_) {}
  }

  Future<void> _selectSubtitleTrack(String? trackId, {int? token}) async {
    final activeToken = token ?? _loadToken;
    if (trackId == null) {
      if (mounted && activeToken == _loadToken) {
        setState(() {
          _activeSubtitleTrackId = null;
          _videoSubtitles = const [];
        });
      }
      return;
    }

    final cached = _loadedSubtitleCues[trackId];
    if (cached != null) {
      if (mounted && activeToken == _loadToken) {
        setState(() {
          _activeSubtitleTrackId = trackId;
          _videoSubtitles = cached;
        });
      }
      return;
    }

    final subItem = _sidecarSubtitleItems[trackId];
    final controller = _driveController;
    if (subItem == null || controller == null) return;
    try {
      final file = await controller.downloadItemToCache(subItem);
      final cues = await SubtitleParser.parseFile(file);
      if (!mounted || activeToken != _loadToken) return;
      setState(() {
        _loadedSubtitleCues[trackId] = cues;
        _activeSubtitleTrackId = trackId;
        _videoSubtitles = cues;
      });
    } catch (e) {
      if (!mounted || activeToken != _loadToken) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not load subtitle "${subItem.name}": $e')),
      );
    }
  }

  void _cancelOcrHoldTimer() {
    _ocrHoldTimer?.cancel();
    _ocrHoldTimer = null;
    _ocrDownPointer = null;
    _ocrDownLocalPos = null;
  }

  void _onImagePointerDown(
    PointerDownEvent event,
    Size viewportSize,
  ) {
    if (_isVideo || _isAudio || _isStandaloneDoc || _ocrRunning) return;
    if (_ocrDownPointer != null) {
      // Multi-touch (pinch zoom) cancels long-press OCR immediately.
      _cancelOcrHoldTimer();
      return;
    }
    if (event.buttons != 0 && (event.buttons & 1) == 0) return;

    _ocrDownPointer = event.pointer;
    _ocrDownLocalPos = event.localPosition;
    _ocrHoldTimer?.cancel();
    _ocrHoldTimer = Timer(const Duration(milliseconds: 750), () {
      if (!mounted || _ocrDownPointer != event.pointer) return;
      final pressPos = _ocrDownLocalPos;
      _ocrDownPointer = null;
      _ocrDownLocalPos = null;
      _suppressNextImageTap = true;
      unawaited(HapticFeedback.mediumImpact());
      unawaited(
        _runLongPressOcrAt(pressPos, viewportSize),
      );
    });
  }

  void _onImagePointerMove(PointerMoveEvent event) {
    if (event.pointer != _ocrDownPointer || _ocrDownLocalPos == null) return;
    if ((event.localPosition - _ocrDownLocalPos!).distance > 14.0) {
      _cancelOcrHoldTimer();
    }
  }

  void _onImagePointerUpOrCancel(PointerEvent event) {
    if (event.pointer == _ocrDownPointer) {
      _cancelOcrHoldTimer();
    }
  }

  Offset? _normalizedPointOnImage(
    Offset viewportPoint,
    Size viewportSize,
    double aspectRatio,
  ) {
    if (viewportSize.width <= 0 ||
        viewportSize.height <= 0 ||
        aspectRatio <= 0) {
      return null;
    }
    // Invert the InteractiveViewer transform first.
    final inverted = Matrix4.tryInvert(_zoomCtrl.value);
    final scenePoint = inverted == null
        ? viewportPoint
        : MatrixUtils.transformPoint(inverted, viewportPoint);

    // Compute the BoxFit.contain destination rect inside the viewport.
    final viewportRatio = viewportSize.width / viewportSize.height;
    final double imgW;
    final double imgH;
    if (aspectRatio > viewportRatio) {
      imgW = viewportSize.width;
      imgH = imgW / aspectRatio;
    } else {
      imgH = viewportSize.height;
      imgW = imgH * aspectRatio;
    }
    final left = (viewportSize.width - imgW) / 2;
    final top = (viewportSize.height - imgH) / 2;
    final nx = (scenePoint.dx - left) / imgW;
    final ny = (scenePoint.dy - top) / imgH;
    if (nx < -0.05 || nx > 1.05 || ny < -0.05 || ny > 1.05) return null;
    return Offset(nx.clamp(0.0, 1.0), ny.clamp(0.0, 1.0));
  }

  OcrTextBlock? _findBlockNear(List<OcrTextBlock> blocks, Offset? normalized) {
    if (normalized == null || blocks.isEmpty) return null;
    // Exact hit first.
    for (final block in blocks) {
      if (block.normalizedRect.contains(normalized)) return block;
    }
    // Slightly forgiving hit margin for finger/touch accuracy.
    const pad = 0.035;
    OcrTextBlock? closest;
    var bestDist = double.infinity;
    for (final block in blocks) {
      final inflated = Rect.fromLTRB(
        block.normalizedRect.left - pad,
        block.normalizedRect.top - pad,
        block.normalizedRect.right + pad,
        block.normalizedRect.bottom + pad,
      );
      if (inflated.contains(normalized)) {
        final d = (block.normalizedRect.center - normalized).distance;
        if (d < bestDist) {
          bestDist = d;
          closest = block;
        }
      }
    }
    return closest;
  }

  Future<void> _runLongPressOcrAt(
    Offset? viewportPoint,
    Size viewportSize,
  ) async {
    final file = _cachedFile;
    if (_ocrRunning ||
        file == null ||
        _isVideo ||
        _isAudio ||
        _isStandaloneDoc) {
      return;
    }

    OcrResult? result = _ocrResult;
    double? ratio = _ocrImageAspectRatio;

    if (result == null) {
      setState(() => _ocrRunning = true);
      try {
        if (ratio == null) {
          try {
            final bytes = await file.readAsBytes();
            final decoded = await decodeImageFromList(bytes);
            if (decoded.height > 0) {
              ratio = decoded.width / decoded.height;
            }
            decoded.dispose();
          } catch (_) {}
        }
        result = await ImageOcrService.recognizeFile(file);
        if (!mounted) return;
        if (result.isUnavailable) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(result.unavailableMessage!)),
          );
          return;
        }
        if (!result.hasText) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('No text detected in this image.')),
          );
          return;
        }
      } finally {
        if (mounted) setState(() => _ocrRunning = false);
      }
    }

    if (!mounted) return;
    final normPt = (viewportPoint != null && ratio != null)
        ? _normalizedPointOnImage(viewportPoint, viewportSize, ratio)
        : null;
    final hitBlock = _findBlockNear(result.blocks, normPt);

    setState(() {
      _ocrResult = result;
      _ocrImageAspectRatio = ratio;
      _showOcrOverlay = true;
      _selectedOcrBlock = hitBlock;
    });

    if (hitBlock == null) {
      _showExtractedTextSheet(result);
    }
  }

  void _showExtractedTextSheet(OcrResult result) {
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final theme = Theme.of(ctx);
          return SafeArea(
            child: DraggableScrollableSheet(
              initialChildSize: 0.45,
              minChildSize: 0.28,
              maxChildSize: 0.85,
              expand: false,
              builder: (ctx, scrollCtrl) => Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Text(
                          'Extracted text',
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        const Spacer(),
                        if (result.blocks.isNotEmpty)
                          IconButton(
                            tooltip: _showOcrOverlay
                                ? 'Hide highlights on image'
                                : 'Highlight text on image',
                            icon: Icon(
                              _showOcrOverlay
                                  ? Icons.visibility_rounded
                                  : Icons.visibility_off_outlined,
                              size: 20,
                            ),
                            onPressed: () {
                              setState(
                                () => _showOcrOverlay = !_showOcrOverlay,
                              );
                              setSheetState(() {});
                            },
                          ),
                        FilledButton.icon(
                          onPressed: () {
                            Clipboard.setData(
                              ClipboardData(text: result.fullText),
                            );
                            Navigator.pop(ctx);
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('Copied text from image.'),
                              ),
                            );
                          },
                          icon: const Icon(Icons.copy_rounded, size: 16),
                          label: const Text('Copy all'),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Select any text below, or tap highlighted lines directly on the image.',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurface.withValues(
                          alpha: 0.65,
                        ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    Expanded(
                      child: Container(
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surfaceContainerHighest
                              .withValues(alpha: 0.55),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: theme.colorScheme.outline.withValues(
                              alpha: 0.25,
                            ),
                          ),
                        ),
                        child: SingleChildScrollView(
                          controller: scrollCtrl,
                          child: SelectableText(
                            result.fullText,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              height: 1.5,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Future<void> _togglePip() async {
    double ratio = 16 / 9;
    final dvc = _desktopVideoCtrl;
    final vp = _videoCtrl;
    if (dvc != null && dvc.aspectRatio > 0) {
      ratio = dvc.aspectRatio;
    } else if (vp != null && vp.value.isInitialized && vp.value.aspectRatio > 0) {
      ratio = vp.value.aspectRatio;
    }
    await PipService.instance.toggle(
      aspectRatio: ratio,
      onDesktopPipChanged: (inPip) {
        if (mounted) {
          setState(() {
            _inPipMode = inPip;
            _showControls = !inPip;
          });
        }
      },
    );
  }

  Future<void> _playAudioInMiniPlayer() async {
    final controller = context.read<DriveController>();
    final navigator = Navigator.of(context);
    final messenger = ScaffoldMessenger.of(context);
    final preview = _audioPreviewKey.currentState;
    final audioItems = widget.items.where(MediaViewerScreen.isAudio).toList();
    if (audioItems.isEmpty) return;
    final startIdx = audioItems.indexWhere((a) => a.id == _item.id);
    try {
      if (preview != null) {
        await preview.pauseForHandoff();
        _audioPreviewPosition = preview.position;
      }

      await controller.audioPlayback.playQueue(
        playlist: audioItems,
        startIndex: startIdx < 0 ? 0 : startIdx,
        initialPosition: _audioPreviewPosition,
        initialStreamUri: _streamUri,
        initialFile: _cachedFile,
        onAbortStream: controller.abortMediaStreamsFor,
        resolver: (track) async {
          if (track.chunks.isNotEmpty &&
              (!track.encrypted || controller.hasPassphrase)) {
            final uri = await controller.getVideoStreamUri(track);
            return (streamUri: uri, file: null);
          }
          final cached = await controller.downloadItemToCache(track);
          return (streamUri: null, file: cached);
        },
      );
    } catch (error) {
      if (mounted) {
        setState(() => _audioHandoffInProgress = false);
        messenger.showSnackBar(
          SnackBar(content: Text('Could not continue playback: $error')),
        );
      }
      return;
    }

    if (mounted) {
      _audioStreamTransferred = true;
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) navigator.pop();
    }
  }

  void _onDesktopVideoTick() {
    final dvc = _desktopVideoCtrl;
    if (!mounted || dvc == null) return;
    if (dvc.error != null) {
      final message = dvc.error!;
      _desktopVideoCtrl = null;
      // Defer removeListener/dispose until after notifyListeners() finishes so
      // ChangeNotifier's listener list is never mutated mid-iteration.
      scheduleMicrotask(() {
        dvc.removeListener(_onDesktopVideoTick);
        dvc.dispose();
      });
      setState(() {
        _error = message;
        _loading = false;
      });
      return;
    }
    setState(() {});
  }

  bool _lastVideoPlaying = false;
  bool _lastVideoBuffering = false;
  bool _lastVideoMuted = false;
  bool _lastVideoInitialized = false;

  void _onVideoTick() {
    final vp = _videoCtrl;
    if (!mounted || vp == null) return;
    final v = vp.value;
    if (v.hasError) {
      final message = v.errorDescription ?? 'Video playback failed.';
      vp.removeListener(_onVideoTick);
      _videoCtrl = null;
      unawaited(vp.dispose().catchError((Object _) {}));
      setState(() {
        _error = message;
        _loading = false;
      });
      return;
    }
    unawaited(_syncVideoMediaSession());
    final muted = v.volume == 0;
    // Avoid rebuilding the entire MediaViewerScreen on every position tick;
    // only rebuild when playback state changes (progress bar updates locally).
    if (v.isPlaying != _lastVideoPlaying ||
        v.isBuffering != _lastVideoBuffering ||
        muted != _lastVideoMuted ||
        v.isInitialized != _lastVideoInitialized) {
      _lastVideoPlaying = v.isPlaying;
      _lastVideoBuffering = v.isBuffering;
      _lastVideoMuted = muted;
      _lastVideoInitialized = v.isInitialized;
      setState(() {});
    }
  }

  Future<void> _openInSystemPlayer() async {
    final target = _streamUri?.toString() ?? _cachedFile?.path;
    if (target == null) return;
    try {
      if (Platform.isLinux) {
        await Process.run('xdg-open', [target]);
      } else if (Platform.isWindows) {
        await Process.run('cmd', ['/c', 'start', '', target]);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Could not open external player: $e')),
      );
    }
  }

  void _toggleZoom() {
    final isZoomed = _zoomCtrl.value.getMaxScaleOnAxis() > 1.05;
    _zoomCtrl.value = isZoomed
        ? Matrix4.identity()
        : Matrix4.diagonal3Values(2.5, 2.5, 1.0);
  }

  void _adjustImageZoom(double factor) {
    final currentScale = _zoomCtrl.value.getMaxScaleOnAxis();
    final nextScale = (currentScale * factor).clamp(0.6, 5.0).toDouble();
    final adjustedMatrix = _zoomCtrl.value.clone()
      ..scaleByDouble(
        nextScale / currentScale,
        nextScale / currentScale,
        nextScale / currentScale,
        1,
      );
    _zoomCtrl.value = adjustedMatrix;
  }

  void _resetImageZoom() {
    _zoomCtrl.value = Matrix4.identity();
  }

  void _toggleFullscreen() {
    setState(() => _isFullscreen = !_isFullscreen);
    if (Platform.isAndroid || Platform.isIOS) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          _isFullscreen
              ? SystemUiMode.immersiveSticky
              : SystemUiMode.edgeToEdge,
        ),
      );
    }
  }

  void _scheduleSavePdfPage(int page, int pageCount) {
    final itemId = _item.id;
    _pdfSaveTimer?.cancel();
    _pdfSaveTimer = Timer(const Duration(milliseconds: 450), () {
      unawaited(
        PdfReadingPositionService.instance.savePage(
          itemId: itemId,
          page: page,
          pageCount: pageCount,
        ),
      );
    });
  }

  Future<void> _maybeRestorePdfPage(int pageCount) async {
    if (_pdfResumeChecked || pageCount < 2) return;
    _pdfResumeChecked = true;
    final itemId = _item.id;
    final saved = await PdfReadingPositionService.instance.getPage(
      itemId,
      pageCount: pageCount,
    );
    if (!mounted || saved == null || _item.id != itemId || !_pdfCtrl.isReady) {
      return;
    }
    _pdfJumpInFlight = true;
    try {
      await _pdfCtrl.goToPage(pageNumber: saved);
      if (!mounted) return;
      setState(() {
        _pdfPage = saved;
        _resumedPdfPage = saved;
      });
      _pdfResumePillTimer?.cancel();
      _pdfResumePillTimer = Timer(const Duration(seconds: 5), () {
        if (mounted && _resumedPdfPage == saved) {
          setState(() => _resumedPdfPage = null);
        }
      });
    } finally {
      _pdfJumpInFlight = false;
    }
  }

  @override
  void dispose() {
    _cancelOcrHoldTimer();
    _pdfSaveTimer?.cancel();
    _pdfResumePillTimer?.cancel();
    if (_isPdf && _pdfPage != null && _pdfPageCount != null) {
      unawaited(
        PdfReadingPositionService.instance.savePage(
          itemId: _item.id,
          page: _pdfPage!,
          pageCount: _pdfPageCount!,
        ),
      );
    }
    PipService.instance.detachAndroidListener();
    unawaited(PipService.instance.exitDesktopIfActive());
    unawaited(MediaSessionService.instance.clear(_videoSessionOwner));
    if (_isFullscreen && (Platform.isAndroid || Platform.isIOS)) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    _loadToken++;
    _control.cancel();
    if (widget.items.isNotEmpty && !_audioStreamTransferred) {
      _driveController?.abortMediaStreamsFor(_item.id);
    }
    _videoCtrl?.removeListener(_onVideoTick);
    final vp = _videoCtrl;
    _videoCtrl = null;
    if (vp != null) {
      unawaited(vp.dispose().catchError((Object _) {}));
    }
    _desktopVideoCtrl?.removeListener(_onDesktopVideoTick);
    _desktopVideoCtrl?.dispose();
    _desktopVideoCtrl = null;
    _zoomCtrl.removeListener(_onZoomChanged);
    _zoomCtrl.dispose();
    _pdfSearcher.removeListener(_onPdfSearchChanged);
    _pdfSearcher.dispose();
    _pdfFindCtrl.dispose();
    _focusNode.dispose();
    _driveController?.resumeBackgroundThumbnails();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final item = _item;
    final countText = widget.items.length > 1
        ? '${_currentIndex + 1} / ${widget.items.length} · '
        : '';

    return PopScope<Object?>(
      canPop: !_isAudio || !_audioPreviewPlaying || _audioHandoffInProgress,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop ||
            !_isAudio ||
            !_audioPreviewPlaying ||
            _audioHandoffInProgress) {
          return;
        }
        setState(() => _audioHandoffInProgress = true);
        unawaited(_playAudioInMiniPlayer());
      },
      child: KeyboardListener(
        focusNode: _focusNode,
        autofocus: true,
        onKeyEvent: (event) {
          if (event is! KeyDownEvent) return;
          if (event.logicalKey == LogicalKeyboardKey.escape) {
            if (_isFullscreen) {
              _toggleFullscreen();
            } else {
              Navigator.of(context).maybePop();
            }
          } else if (!_isVideo &&
              event.logicalKey == LogicalKeyboardKey.arrowRight &&
              _hasNext) {
            _goToIndex(_currentIndex + 1);
          } else if (!_isVideo &&
              event.logicalKey == LogicalKeyboardKey.arrowLeft &&
              _hasPrev) {
            _goToIndex(_currentIndex - 1);
          }
        },
        child: Scaffold(
          backgroundColor: const Color(0xFF090C10),
          extendBodyBehindAppBar:
              !_loading && _error == null && !_isStandaloneDoc,
          appBar: (_isFullscreen || _inPipMode)
              ? null
              : PreferredSize(
                  preferredSize: const Size.fromHeight(kToolbarHeight),
                  child: Builder(
                    builder: (context) {
                      final visible =
                          _isAudio ||
                          _isStandaloneDoc ||
                          _loading ||
                          _error != null ||
                          _showControls;
                      return IgnorePointer(
                        ignoring: !visible,
                        child: AnimatedSlide(
                          duration: const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          offset: visible ? Offset.zero : const Offset(0, -0.2),
                          child: AnimatedOpacity(
                            duration: const Duration(milliseconds: 220),
                            curve: Curves.easeOutCubic,
                            opacity: visible ? 1.0 : 0.0,
                            child: AppBar(
                              backgroundColor: const Color(0xB8090C10),
                              foregroundColor: Colors.white,
                              iconTheme: const IconThemeData(
                                color: Colors.white,
                              ),
                              title: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.name,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 17,
                                      fontWeight: FontWeight.w600,
                                      color: Colors.white,
                                    ),
                                  ),
                                  Text(
                                    '$countText${FormatUtils.formatBytes(item.size)}'
                                    '${_isStreaming ? ' · Streaming' : ''}'
                                    '${item.encrypted ? ' · AES-256-GCM' : ''}',
                                    style: TextStyle(
                                      fontSize: 12.5,
                                      color: Colors.white.withValues(
                                        alpha: 0.68,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              actions: [
                                IconButton(
                                  tooltip: 'Save to device',
                                  onPressed: () => widget.onDownload(item),
                                  icon: const Icon(Icons.download_rounded),
                                ),
                                IconButton(
                                  tooltip: 'Details',
                                  onPressed: () => widget.onShowDetails(item),
                                  icon: const Icon(Icons.info_outline_rounded),
                                ),
                                const SizedBox(width: 4),
                              ],
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
          body: GestureDetector(
            behavior: HitTestBehavior.translucent,
            onHorizontalDragStart: (_) {
              if (_isStandaloneDoc ||
                  _isAudio ||
                  _isVideo ||
                  widget.items.length <= 1 ||
                  _zoomCtrl.value.getMaxScaleOnAxis() > 1.05) {
                return;
              }
              setState(() => _isDragging = true);
            },
            onHorizontalDragUpdate: (details) {
              if (!_isDragging || _isStandaloneDoc || _isAudio || _isVideo) {
                return;
              }
              final delta = details.primaryDelta ?? 0;
              final atStartEdge =
                  _currentIndex == 0 && _dragOffsetX + delta > 0;
              final atEndEdge =
                  _currentIndex == widget.items.length - 1 &&
                  _dragOffsetX + delta < 0;
              final factor = (atStartEdge || atEndEdge) ? 0.25 : 1.0;
              final maxDrag = MediaQuery.of(context).size.width * 0.45;
              setState(() {
                _dragOffsetX = (_dragOffsetX + delta * factor).clamp(
                  -maxDrag,
                  maxDrag,
                );
              });
            },
            onHorizontalDragCancel: () {
              if (_isDragging || _dragOffsetX != 0) {
                setState(() {
                  _isDragging = false;
                  _dragOffsetX = 0;
                });
              }
            },
            onHorizontalDragEnd: (details) {
              if (_isStandaloneDoc ||
                  _isAudio ||
                  _isVideo ||
                  _zoomCtrl.value.getMaxScaleOnAxis() > 1.05) {
                if (_isDragging || _dragOffsetX != 0) {
                  setState(() {
                    _isDragging = false;
                    _dragOffsetX = 0;
                  });
                }
                return;
              }
              final velocity = details.primaryVelocity ?? 0;
              final threshold = MediaQuery.of(context).size.width * 0.2;
              if ((velocity < -300 || _dragOffsetX < -threshold) && _hasNext) {
                _goToIndex(_currentIndex + 1);
              } else if ((velocity > 300 || _dragOffsetX > threshold) &&
                  _hasPrev) {
                _goToIndex(_currentIndex - 1);
              } else {
                setState(() {
                  _isDragging = false;
                  _dragOffsetX = 0;
                });
              }
            },
            child: Stack(
              children: [
                Positioned.fill(
                  child: (_isAudio || _isVideo || _isStandaloneDoc)
                      ? AnimatedSwitcher(
                          duration: const Duration(milliseconds: 220),
                          switchInCurve: Curves.easeOutCubic,
                          switchOutCurve: Curves.easeInCubic,
                          transitionBuilder: (child, animation) =>
                              FadeTransition(opacity: animation, child: child),
                          child: KeyedSubtree(
                            key: ValueKey(_item.id),
                            child: Center(child: _buildBody()),
                          ),
                        )
                      : TweenAnimationBuilder<double>(
                          tween: Tween<double>(end: _dragOffsetX),
                          duration: _isDragging
                              ? Duration.zero
                              : const Duration(milliseconds: 220),
                          curve: Curves.easeOutCubic,
                          builder: (context, dx, child) {
                            final width = MediaQuery.of(context).size.width;
                            final progress = width > 0
                                ? (dx.abs() / width).clamp(0.0, 1.0)
                                : 0.0;
                            return Opacity(
                              opacity: (1.0 - progress * 0.3).clamp(0.7, 1.0),
                              child: Transform.translate(
                                offset: Offset(dx, 0),
                                child: Transform.scale(
                                  scale: 1.0 - progress * 0.07,
                                  child: child,
                                ),
                              ),
                            );
                          },
                          child: AnimatedSwitcher(
                            duration: const Duration(milliseconds: 240),
                            reverseDuration: const Duration(milliseconds: 200),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            transitionBuilder: (child, animation) =>
                                FadeTransition(
                                  opacity: animation,
                                  child: child,
                                ),
                            child: KeyedSubtree(
                              key: ValueKey(_item.id),
                              child: Center(child: _buildBody()),
                            ),
                          ),
                        ),
                ),
                if (_hasPrev && !_isFullscreen && !_inPipMode)
                  Positioned(
                    left: 12,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: IgnorePointer(
                        ignoring: !_showControls,
                        child: AnimatedOpacity(
                          opacity: _showControls ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 180),
                          child: _navButton(
                            icon: Icons.chevron_left_rounded,
                            tooltip: 'Previous',
                            onPressed: () => _goToIndex(_currentIndex - 1),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (_hasNext && !_isFullscreen && !_inPipMode)
                  Positioned(
                    right: 12,
                    top: 0,
                    bottom: 0,
                    child: Center(
                      child: IgnorePointer(
                        ignoring: !_showControls,
                        child: AnimatedOpacity(
                          opacity: _showControls ? 1.0 : 0.0,
                          duration: const Duration(milliseconds: 180),
                          child: _navButton(
                            icon: Icons.chevron_right_rounded,
                            tooltip: 'Next',
                            onPressed: () => _goToIndex(_currentIndex + 1),
                          ),
                        ),
                      ),
                    ),
                  ),
                if (!_isStandaloneDoc &&
                    !_isVideo &&
                    widget.items.length > 1 &&
                    _showControls &&
                    !_loading &&
                    _error == null)
                  Positioned(
                    bottom: 24,
                    left: 0,
                    right: 0,
                    child: IgnorePointer(
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 7,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.black.withValues(alpha: 0.62),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.16),
                            ),
                          ),
                          child: Text(
                            '${_currentIndex + 1} / ${widget.items.length}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _navButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
  }) {
    return Material(
      color: Colors.black.withValues(alpha: 0.55),
      shape: const CircleBorder(
        side: BorderSide(color: Colors.white24, width: 1),
      ),
      child: IconButton(
        tooltip: tooltip,
        iconSize: 32,
        color: Colors.white,
        padding: const EdgeInsets.all(8),
        icon: Icon(icon),
        onPressed: onPressed,
      ),
    );
  }

  Widget _buildBody() {
    if (_loading) {
      final progress = !_canStreamDirectly && _total > 0
          ? (_received / _total).clamp(0.0, 1.0)
          : null;

      // Show cached thumbnail immediately while the full image loads!
      if (!_isVideo && _previewThumb != null) {
        return Stack(
          alignment: Alignment.center,
          children: [
            Positioned.fill(
              child: Image.file(
                _previewThumb!,
                fit: BoxFit.contain,
                gaplessPlayback: true,
                cacheWidth: 1080,
                errorBuilder: (_, _, _) => const Center(
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
            Positioned(
              bottom: 32,
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 16,
                  vertical: 10,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.72),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 10),
                    Text(
                      _total > 0
                          ? '$_stage ${(_received / _total * 100).toStringAsFixed(0)}%'
                          : _stage,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      }

      return Padding(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 360),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 20),
              Text(
                _stage,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(6),
                child: LinearProgressIndicator(value: progress, minHeight: 6),
              ),
              if (!_canStreamDirectly) ...[
                const SizedBox(height: 8),
                Text(
                  _total > 0
                      ? '${FormatUtils.formatBytes(_received)} / ${FormatUtils.formatBytes(_total)}'
                      : FormatUtils.formatBytes(_received),
                  style: TextStyle(
                    color: Colors.white.withValues(alpha: 0.65),
                    fontSize: 13.5,
                  ),
                ),
              ],
            ],
          ),
        ),
      );
    }

    if (_error != null) {
      final isTooLarge = _tooLargeSpreadsheet || _tooLargePdf || _tooLargeZip;
      final isInfoNotice = isTooLarge || _binaryTextFile;
      return Padding(
        padding: const EdgeInsets.all(32),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                _tooLargeSpreadsheet
                    ? Icons.table_chart_outlined
                    : (_tooLargePdf
                          ? Icons.picture_as_pdf_outlined
                          : (_tooLargeZip
                                ? Icons.folder_zip_outlined
                                : (_binaryTextFile
                                      ? Icons.description_outlined
                                      : Icons.error_outline_rounded))),
                color: isInfoNotice ? Colors.amberAccent : Colors.redAccent,
                size: 56,
              ),
              const SizedBox(height: 14),
              Text(
                _tooLargeSpreadsheet
                    ? 'Spreadsheet is too large to open'
                    : (_tooLargePdf
                          ? 'PDF is too large to open'
                          : (_tooLargeZip
                                ? 'Archive is too large to browse'
                                : (_binaryTextFile
                                      ? 'Cannot preview binary file'
                                      : 'Could not preview media'))),
                textAlign: TextAlign.center,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 19,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 8),
              Text(
                _error!,
                textAlign: TextAlign.center,
                style: TextStyle(
                  color: Colors.white.withValues(alpha: 0.72),
                  height: 1.4,
                ),
              ),
              const SizedBox(height: 22),
              if (isInfoNotice)
                FilledButton.icon(
                  onPressed: () => widget.onDownload(_item),
                  icon: const Icon(Icons.download_rounded),
                  label: const Text('Save to device'),
                )
              else
                Wrap(
                  alignment: WrapAlignment.center,
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    FilledButton.icon(
                      onPressed: _loadCurrentItem,
                      icon: const Icon(Icons.refresh_rounded),
                      label: const Text('Retry'),
                    ),
                    OutlinedButton.icon(
                      onPressed: () => widget.onDownload(_item),
                      icon: const Icon(Icons.download_rounded),
                      label: const Text('Save to device'),
                    ),
                  ],
                ),
            ],
          ),
        ),
      );
    }

    if (_isAudio) {
      return SizedBox.expand(
        child: AudioPreview(
          key: _audioPreviewKey,
          item: _item,
          onPositionChanged: (position) {
            _audioPreviewPosition = position;
          },
          onPlayingChanged: (playing) {
            if (mounted && _audioPreviewPlaying != playing) {
              setState(() => _audioPreviewPlaying = playing);
            }
          },
          streamUri: _streamUri,
          file: _cachedFile,
          isStreaming: _isStreaming,
        ),
      );
    }

    if (_isTextCode) {
      final preview = _textPreview;
      if (preview == null) {
        return const Center(
          child: Text(
            'No text loaded.',
            style: TextStyle(color: Colors.white70),
          ),
        );
      }
      return CodePreview(
        result: preview,
        onDownload: () => widget.onDownload(_item),
      );
    }

    if (_isZip) {
      final file = _cachedFile;
      final listing = _zipListing;
      if (file == null || listing == null) {
        return const Center(
          child: Text(
            'No archive loaded.',
            style: TextStyle(color: Colors.white70),
          ),
        );
      }
      return ZipPreview(
        zipFile: file,
        listing: listing,
        archiveName: _item.name,
      );
    }

    if (_isSpreadsheet) {
      final workbook = _workbook;
      if (workbook == null) {
        return const Center(
          child: Text(
            'No spreadsheet loaded.',
            style: TextStyle(color: Colors.white70),
          ),
        );
      }
      return SpreadsheetPreview(workbook: workbook);
    }

    if (_isPdf) {
      final file = _cachedFile;
      final streamUri = _streamUri;
      if (file == null && streamUri == null) {
        return const Center(
          child: Text(
            'No PDF loaded.',
            style: TextStyle(color: Colors.white70),
          ),
        );
      }
      final pdfParams = PdfViewerParams(
        backgroundColor: const Color(0xFF141923),
        pagePaintCallbacks: [_pdfSearcher.pageTextMatchPaintCallback],
        loadingBannerBuilder: (context, bytesDownloaded, totalBytes) {
          final hasTotal = totalBytes != null && totalBytes > 0;
          final pct = hasTotal
              ? ' (${((bytesDownloaded / totalBytes) * 100).clamp(0, 100).toStringAsFixed(0)}%)'
              : '';
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CircularProgressIndicator(color: Colors.white),
                const SizedBox(height: 12),
                Text(
                  _isStreaming ? 'Streaming PDF…$pct' : 'Loading PDF…$pct',
                  style: const TextStyle(color: Colors.white70, fontSize: 13.5),
                ),
              ],
            ),
          );
        },
        onViewerReady: (doc, _) {
          if (mounted) {
            final count = doc.pages.length;
            setState(() {
              _pdfPageCount = count;
              _pdfPage = 1;
            });
            unawaited(_maybeRestorePdfPage(count));
          }
        },
        onPageChanged: (pageNumber) {
          if (mounted && pageNumber != null) {
            setState(() => _pdfPage = pageNumber);
            final count = _pdfPageCount;
            if (!_pdfJumpInFlight && count != null && count >= 2) {
              _scheduleSavePdfPage(pageNumber, count);
            }
          }
        },
      );
      return Stack(
        children: [
          if (file != null)
            PdfViewer.file(
              file.path,
              key: ValueKey(file.path),
              controller: _pdfCtrl,
              params: pdfParams,
            )
          else
            PdfViewer.uri(
              streamUri!,
              key: ValueKey(streamUri.toString()),
              controller: _pdfCtrl,
              preferRangeAccess: true,
              useProgressiveLoading: true,
              params: pdfParams,
            ),
          if (_showPdfSearch)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: FindReplaceBar(
                findController: _pdfFindCtrl,
                showReplace: false,
                matchCount: _pdfSearcher.matches.length,
                currentMatchIndex: _pdfSearcher.currentIndex ?? 0,
                caseSensitive: _pdfSearchCaseSensitive,
                onQueryChanged: (q) {
                  if (q.isEmpty) {
                    _pdfSearcher.resetTextSearch();
                  } else {
                    _pdfSearcher.startTextSearch(
                      q,
                      caseInsensitive: !_pdfSearchCaseSensitive,
                    );
                  }
                },
                onToggleCaseSensitive: () {
                  setState(
                    () => _pdfSearchCaseSensitive = !_pdfSearchCaseSensitive,
                  );
                  if (_pdfFindCtrl.text.isNotEmpty) {
                    _pdfSearcher.startTextSearch(
                      _pdfFindCtrl.text,
                      caseInsensitive: !_pdfSearchCaseSensitive,
                    );
                  }
                },
                onPrevious: () => _pdfSearcher.goToPrevMatch(),
                onNext: () => _pdfSearcher.goToNextMatch(),
                onClose: () {
                  setState(() => _showPdfSearch = false);
                  _pdfSearcher.resetTextSearch();
                },
              ),
            )
          else
            Positioned(
              top: 12,
              right: 12,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  FloatingActionButton.small(
                    heroTag: 'pdf_search_fab',
                    tooltip: 'Search PDF',
                    onPressed: () => setState(() => _showPdfSearch = true),
                    child: const Icon(Icons.search_rounded),
                  ),
                  const SizedBox(height: 8),
                  FloatingActionButton.small(
                    heroTag: 'pdf_copy_text_fab',
                    tooltip: 'Copy text from PDF',
                    onPressed: _openPdfTextSheet,
                    child: const Icon(Icons.text_snippet_outlined),
                  ),
                ],
              ),
            ),
          if (_resumedPdfPage != null)
            Positioned(
              bottom: 66,
              left: 0,
              right: 0,
              child: Center(
                child: Material(
                  color: const Color(0xEC131720),
                  borderRadius: BorderRadius.circular(20),
                  elevation: 6,
                  child: Container(
                    padding: const EdgeInsets.fromLTRB(14, 6, 8, 6),
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.bookmark_rounded,
                          size: 16,
                          color: Colors.white,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          'Resumed on page $_resumedPdfPage',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                            padding: const EdgeInsets.symmetric(horizontal: 8),
                            foregroundColor: Theme.of(
                              context,
                            ).colorScheme.primary,
                          ),
                          onPressed: () {
                            _pdfResumePillTimer?.cancel();
                            setState(() => _resumedPdfPage = null);
                            unawaited(
                              PdfReadingPositionService.instance.clearPage(
                                _item.id,
                              ),
                            );
                            if (_pdfCtrl.isReady) {
                              unawaited(_pdfCtrl.goToPage(pageNumber: 1));
                            }
                          },
                          child: const Text('Start over'),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (_pdfPage != null && _pdfPageCount != null)
            Positioned(
              bottom: 20,
              left: 0,
              right: 0,
              child: Center(
                child: IgnorePointer(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.72),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(color: Colors.white24),
                    ),
                    child: Text(
                      _isStreaming
                          ? 'Page $_pdfPage / $_pdfPageCount · Streaming'
                          : 'Page $_pdfPage / $_pdfPageCount',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 13.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      );
    }

    if (!_isVideo) {
      final file = _cachedFile;
      if (file == null) {
        return const Center(
          child: Text(
            'No image loaded.',
            style: TextStyle(color: Colors.white70),
          ),
        );
      }
      return LayoutBuilder(
        builder: (context, viewportConstraints) {
          final viewportSize = Size(
            viewportConstraints.maxWidth,
            viewportConstraints.maxHeight,
          );
          return Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (e) => _onImagePointerDown(e, viewportSize),
            onPointerMove: _onImagePointerMove,
            onPointerUp: _onImagePointerUpOrCancel,
            onPointerCancel: _onImagePointerUpOrCancel,
            child: GestureDetector(
              onTap: () {
                if (_suppressNextImageTap) {
                  _suppressNextImageTap = false;
                  return;
                }
                if (_selectedOcrBlock != null || _showOcrOverlay) {
                  setState(() {
                    _selectedOcrBlock = null;
                    _showOcrOverlay = false;
                  });
                  return;
                }
                setState(() => _showControls = !_showControls);
              },
              onDoubleTap: _toggleZoom,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  InteractiveViewer(
                    transformationController: _zoomCtrl,
                    panEnabled: _isZoomed,
                    minScale: 0.6,
                    maxScale: 5.0,
                    child: Center(
                      child:
                          (_showOcrOverlay &&
                              _ocrResult != null &&
                              _ocrResult!.blocks.isNotEmpty &&
                              _ocrImageAspectRatio != null)
                          ? AspectRatio(
                              aspectRatio: _ocrImageAspectRatio!,
                              child: LayoutBuilder(
                                builder: (context, constraints) {
                                  final w = constraints.maxWidth;
                                  final h = constraints.maxHeight;
                                  final accent = Theme.of(
                                    context,
                                  ).colorScheme.primary;
                                  return Stack(
                                    fit: StackFit.expand,
                                    children: [
                                      Image.file(
                                        file,
                                        fit: BoxFit.fill,
                                        gaplessPlayback: true,
                                        cacheWidth: Platform.isAndroid
                                            ? 1600
                                            : 2560,
                                        errorBuilder: (_, error, _) => Text(
                                          'Failed to render image: $error',
                                          style: const TextStyle(
                                            color: Colors.redAccent,
                                          ),
                                        ),
                                      ),
                                      for (final block in _ocrResult!.blocks)
                                        Positioned(
                                          left: block.normalizedRect.left * w,
                                          top: block.normalizedRect.top * h,
                                          width:
                                              (block.normalizedRect.width * w)
                                                  .clamp(8.0, w),
                                          height:
                                              (block.normalizedRect.height * h)
                                                  .clamp(8.0, h),
                                          child: GestureDetector(
                                            onTap: () {
                                              setState(
                                                () => _selectedOcrBlock = block,
                                              );
                                            },
                                            child: DecoratedBox(
                                              decoration: BoxDecoration(
                                                color: accent.withValues(
                                                  alpha:
                                                      _selectedOcrBlock == block
                                                      ? 0.36
                                                      : 0.16,
                                                ),
                                                borderRadius:
                                                    BorderRadius.circular(4),
                                                border: Border.all(
                                                  color: accent.withValues(
                                                    alpha:
                                                        _selectedOcrBlock ==
                                                            block
                                                        ? 0.95
                                                        : 0.55,
                                                  ),
                                                  width:
                                                      _selectedOcrBlock == block
                                                      ? 1.5
                                                      : 1,
                                                ),
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  );
                                },
                              ),
                            )
                          : Image.file(
                              file,
                              fit: BoxFit.contain,
                              gaplessPlayback: true,
                              cacheWidth: Platform.isAndroid ? 1600 : 2560,
                              errorBuilder: (_, error, _) => Text(
                                'Failed to render image: $error',
                                style: const TextStyle(color: Colors.redAccent),
                              ),
                            ),
                    ),
                  ),
                  if (_ocrRunning)
                    Positioned(
                      top:
                          MediaQuery.of(context).padding.top +
                          kToolbarHeight +
                          12,
                      left: 0,
                      right: 0,
                      child: Center(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xE610141A),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(color: Colors.white24),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              ),
                              SizedBox(width: 8),
                              Text(
                                'Reading text…',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 13,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (_selectedOcrBlock != null && _ocrResult != null)
                    Positioned(
                      left: 16,
                      right: 16,
                      bottom: 76 + MediaQuery.of(context).viewPadding.bottom,
                      child: Center(
                        child: Material(
                          color: const Color(0xF0151A22),
                          borderRadius: BorderRadius.circular(18),
                          elevation: 8,
                          child: Container(
                            constraints: const BoxConstraints(maxWidth: 460),
                            padding: const EdgeInsets.symmetric(
                              horizontal: 10,
                              vertical: 6,
                            ),
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(18),
                              border: Border.all(color: Colors.white24),
                            ),
                            child: Wrap(
                              alignment: WrapAlignment.center,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 4,
                              children: [
                                TextButton.icon(
                                  onPressed: () {
                                    final text = _selectedOcrBlock!.text;
                                    Clipboard.setData(
                                      ClipboardData(text: text),
                                    );
                                    setState(() {
                                      _selectedOcrBlock = null;
                                      _showOcrOverlay = false;
                                    });
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      SnackBar(
                                        content: Text('Copied: "$text"'),
                                        duration: const Duration(seconds: 2),
                                      ),
                                    );
                                  },
                                  icon: const Icon(
                                    Icons.copy_rounded,
                                    size: 16,
                                    color: Colors.white,
                                  ),
                                  label: const Text(
                                    'Copy',
                                    style: TextStyle(color: Colors.white),
                                  ),
                                ),
                                TextButton.icon(
                                  onPressed: () {
                                    final all = _ocrResult!.fullText;
                                    Clipboard.setData(ClipboardData(text: all));
                                    setState(() {
                                      _selectedOcrBlock = null;
                                      _showOcrOverlay = false;
                                    });
                                    ScaffoldMessenger.of(context).showSnackBar(
                                      const SnackBar(
                                        content: Text(
                                          'Copied all text from image.',
                                        ),
                                      ),
                                    );
                                  },
                                  icon: const Icon(
                                    Icons.select_all_rounded,
                                    size: 16,
                                    color: Colors.white,
                                  ),
                                  label: const Text(
                                    'Copy all',
                                    style: TextStyle(color: Colors.white),
                                  ),
                                ),
                                TextButton.icon(
                                  onPressed: () =>
                                      _showExtractedTextSheet(_ocrResult!),
                                  icon: const Icon(
                                    Icons.text_fields_rounded,
                                    size: 16,
                                    color: Colors.white,
                                  ),
                                  label: const Text(
                                    'Select',
                                    style: TextStyle(color: Colors.white),
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'Dismiss',
                                  visualDensity: VisualDensity.compact,
                                  onPressed: () => setState(() {
                                    _selectedOcrBlock = null;
                                    _showOcrOverlay = false;
                                  }),
                                  icon: const Icon(
                                    Icons.close_rounded,
                                    size: 18,
                                    color: Colors.white70,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  Positioned(
                    right: 16,
                    bottom: 16 + MediaQuery.of(context).viewPadding.bottom,
                    child: AnimatedOpacity(
                      opacity: _showControls ? 1 : 0,
                      duration: const Duration(milliseconds: 180),
                      child: IgnorePointer(
                        ignoring: !_showControls,
                        child: ValueListenableBuilder<Matrix4>(
                          valueListenable: _zoomCtrl,
                          builder: (context, transform, _) {
                            final scale = transform.getMaxScaleOnAxis();
                            return Container(
                              decoration: BoxDecoration(
                                color: const Color(0xE610141A),
                                borderRadius: BorderRadius.circular(24),
                                border: Border.all(color: Colors.white24),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  IconButton(
                                    tooltip: 'Zoom out',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: scale > 0.6
                                        ? () => _adjustImageZoom(0.8)
                                        : null,
                                    icon: const Icon(Icons.remove_rounded),
                                  ),
                                  Tooltip(
                                    message: 'Reset zoom',
                                    child: InkWell(
                                      borderRadius: BorderRadius.circular(16),
                                      onTap: _resetImageZoom,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 4,
                                          vertical: 10,
                                        ),
                                        child: Text(
                                          '${(scale * 100).round()}%',
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                  IconButton(
                                    tooltip: 'Zoom in',
                                    visualDensity: VisualDensity.compact,
                                    onPressed: scale < 5
                                        ? () => _adjustImageZoom(1.25)
                                        : null,
                                    icon: const Icon(Icons.add_rounded),
                                  ),
                                ],
                              ),
                            );
                          },
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      );
    }

    final dvc = _desktopVideoCtrl;
    if (dvc != null) {
      final nextIdx = _nextVideoIndex;
      return VideoPlayerView(
        item: _item,
        backend: DesktopVideoBackend(dvc),
        isStreaming: _isStreaming,
        isFullscreen: _isFullscreen,
        onToggleFullscreen: _toggleFullscreen,
        onPlaybackPositionChanged: _savePlaybackPosition,
        subtitles: _videoSubtitles,
        subtitleTracks: _subtitleTracks,
        activeSubtitleTrackId: _activeSubtitleTrackId,
        onSelectSubtitleTrack: (id) => _selectSubtitleTrack(id),
        onLoadSubtitle: _loadSubtitleFromPicker,
        onNextVideo: nextIdx != null ? () => _goToIndex(nextIdx) : null,
        nextVideoTitle: nextIdx != null ? widget.items[nextIdx].name : null,
        onTogglePip: PipService.instance.isSupported ? _togglePip : null,
        inPipMode: _inPipMode,
        onControlsVisibilityChanged: (v) {
          if (mounted && _showControls != v) setState(() => _showControls = v);
        },
        onOpenExternal: _openInSystemPlayer,
      );
    }

    final vp = _videoCtrl;
    if (vp != null && vp.value.isInitialized) {
      final nextIdx = _nextVideoIndex;
      return VideoPlayerView(
        item: _item,
        backend: MobileVideoBackend(vp),
        isStreaming: _isStreaming,
        isFullscreen: _isFullscreen,
        onToggleFullscreen: _toggleFullscreen,
        onPlaybackPositionChanged: _savePlaybackPosition,
        subtitles: _videoSubtitles,
        subtitleTracks: _subtitleTracks,
        activeSubtitleTrackId: _activeSubtitleTrackId,
        onSelectSubtitleTrack: (id) => _selectSubtitleTrack(id),
        onLoadSubtitle: _loadSubtitleFromPicker,
        onNextVideo: nextIdx != null ? () => _goToIndex(nextIdx) : null,
        nextVideoTitle: nextIdx != null ? widget.items[nextIdx].name : null,
        onTogglePip: PipService.instance.isSupported ? _togglePip : null,
        inPipMode: _inPipMode,
        onControlsVisibilityChanged: (v) {
          if (mounted && _showControls != v) setState(() => _showControls = v);
        },
        onOpenExternal: (Platform.isLinux || Platform.isWindows)
            ? _openInSystemPlayer
            : null,
      );
    }

    // Windows fallback (or Linux if GStreamer plugin cannot decode this codec).
    return Padding(
      padding: const EdgeInsets.all(32),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 440),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 84,
              height: 84,
              decoration: BoxDecoration(
                color: const Color(0xFFA371F7).withValues(alpha: 0.18),
                borderRadius: BorderRadius.circular(24),
              ),
              child: const Icon(
                Icons.movie_rounded,
                color: Color(0xFFA371F7),
                size: 44,
              ),
            ),
            const SizedBox(height: 18),
            Text(
              _item.name,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 18,
                fontWeight: FontWeight.w700,
              ),
            ),
            const SizedBox(height: 8),
            Text(
              _isStreaming
                  ? 'Ready to stream directly from Telegram without downloading the whole file first. Open it in your system video player (e.g., VLC / mpv).'
                  : 'Video is ready in cache. Open it in your system video player.',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.white.withValues(alpha: 0.7)),
            ),
            const SizedBox(height: 22),
            FilledButton.icon(
              onPressed: _openInSystemPlayer,
              icon: const Icon(Icons.play_arrow_rounded),
              label: Text(
                _isStreaming
                    ? 'Stream in system player'
                    : 'Open in system player',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
