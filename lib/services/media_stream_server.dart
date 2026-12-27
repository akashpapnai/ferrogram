import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:mime/mime.dart';

import '../models/drive_item.dart';
import '../models/telegram_session.dart';
import 'telegram_service.dart';

class _BlockSlice {
  const _BlockSlice({
    required this.messageId,
    required this.blockIndex,
    required this.sliceStart,
    required this.sliceEnd,
  });

  final int messageId;
  final int blockIndex;
  final int sliceStart;
  final int sliceEnd;
}

/// Local loopback HTTP server (`127.0.0.1`) that translates HTTP `Range`
/// requests (`206 Partial Content`) into 512 KB-aligned Telegram MTProto
/// `upload.getFile` block reads.
///
/// Key streaming properties:
/// - Open-ended `Range: bytes=start-` requests stream continuously to EOF
///   instead of forcing players to stall and reconnect every few MB.
/// - Continuous sliding-window parallel fetching keeps up to [_parallelBlocks]
///   MTProto requests in flight ahead of playback while flushing each block
///   immediately with socket backpressure so paused playback stops downloading.
/// - Allows player-side buffering (`Cache-Control: private, max-age=3600`) and
///   infers proper video MIME types for reliable demuxing.
/// - Retries transient block errors cleanly before aborting a stream.
class MediaStreamServer {
  MediaStreamServer({
    required this._telegram,
    required this._ensureConnected,
    required this._getChannel,
    this.maxOpenRangeBytes,
  });

  static const int _blockSize = TelegramService.partSize; // 512 KB
  // Keep smaller LRU & parallel window on Android to leave RAM for MediaCodec.
  static final int _maxBlocksInMemory = Platform.isAndroid ? 32 : 96; // 16 MB / 48 MB
  static final int _parallelBlocks = Platform.isAndroid ? 4 : 6; // Concurrent getFile calls
  static const int _prewarmHeadBlocks = 4; // 2 MB head prewarm on open
  static const int _maxBlockRetries = 2;

  final TelegramService _telegram;
  final Future<void> Function() _ensureConnected;
  final StorageChannel? Function() _getChannel;

  /// Optional cap for open-ended Range requests (defaults to full remaining
  /// file so video players never stall hitting artificial chunk boundaries).
  final int? maxOpenRangeBytes;

  HttpServer? _server;
  bool _disposed = false;
  final Map<String, DriveItem> _items = {};
  final LinkedHashMap<String, Uint8List> _blockCache =
      LinkedHashMap<String, Uint8List>();
  final Map<String, Future<Uint8List>> _inFlight = {};
  int _activeStreams = 0;
  DateTime? _lastStreamActivity;

  /// Returns `true` while a video stream request is open or recently active,
  /// allowing background sync polls to avoid interrupting MTProto throughput.
  bool get hasActiveStreams {
    if (_activeStreams > 0) return true;
    final last = _lastStreamActivity;
    if (last == null) return false;
    return DateTime.now().difference(last) < const Duration(seconds: 10);
  }

  /// Registers [item], starts non-blocking head/tail prewarming, and returns a
  /// loopback URL the video player can stream from.
  Future<Uri> registerAndGetStreamUri(DriveItem item) async {
    if (_disposed) {
      throw StateError('MediaStreamServer has been disposed.');
    }
    if (item.encrypted) {
      throw UnsupportedError('Encrypted media cannot be streamed directly.');
    }
    await _ensureStarted();
    final server = _server;
    if (_disposed || server == null) {
      throw StateError('MediaStreamServer has been disposed.');
    }
    _items[item.id] = item;
    _lastStreamActivity = DateTime.now();
    _prewarmItem(item);
    final encodedName = Uri.encodeComponent(item.name);
    return Uri.parse(
        'http://127.0.0.1:${server.port}/stream/${item.id}/$encodedName');
  }

  Future<void> _ensureStarted() async {
    if (_server != null || _disposed) return;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    if (_disposed) {
      await server.close(force: true);
      return;
    }
    _server = server;
    server.listen(_handleRequest, onError: (_) {});
  }

  String _resolveContentType(DriveItem item) {
    final mime = item.mimeType?.trim();
    if (mime != null &&
        mime.isNotEmpty &&
        mime != 'application/octet-stream') {
      return mime;
    }
    return lookupMimeType(item.name) ?? 'video/mp4';
  }

  /// Prewarms the first few blocks (and the last block for non-faststart
  /// MP4/MOV `moov` atom probes) while the native player initializes.
  void _prewarmItem(DriveItem item) {
    final channel = _getChannel();
    if (channel == null || item.chunks.isEmpty || item.size <= 0) return;

    final ordered = [...item.chunks]..sort((a, b) => a.index.compareTo(b.index));
    unawaited(
      _ensureConnected().then((_) {
        if (_disposed) return;
        final first = ordered.first;
        final firstBlockCount = min(
          _prewarmHeadBlocks,
          max(1, (first.size + _blockSize - 1) ~/ _blockSize),
        );
        for (var i = 0; i < firstBlockCount; i++) {
          _prefetchBlock(channel, first.messageId, i);
        }

        final last = ordered.last;
        if (last.size > 0) {
          final lastBlock = (last.size - 1) ~/ _blockSize;
          final alreadyQueued =
              last.messageId == first.messageId && lastBlock < firstBlockCount;
          if (!alreadyQueued) {
            _prefetchBlock(channel, last.messageId, lastBlock);
          }
        }
      }).catchError((Object _) {}),
    );
  }

  Future<void> _handleRequest(HttpRequest request) async {
    var headersSent = false;
    var countedActive = false;
    try {
      final segments = request.uri.pathSegments;
      if (segments.length < 2 || segments[0] != 'stream') {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }

      final item = _items[segments[1]];
      final channel = _getChannel();
      if (item == null || channel == null || item.size <= 0) {
        request.response.statusCode = HttpStatus.notFound;
        await request.response.close();
        return;
      }

      final totalSize = item.size;
      final contentType = _resolveContentType(item);

      request.response.headers
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set(HttpHeaders.contentTypeHeader, contentType)
        // Permit video players (ExoPlayer / AVPlayer / mpv / VLC) to buffer ahead.
        ..set(HttpHeaders.cacheControlHeader, 'private, max-age=3600')
        ..set('Connection', 'keep-alive');

      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      int start = 0;
      int end = maxOpenRangeBytes != null
          ? min(totalSize - 1, maxOpenRangeBytes! - 1)
          : totalSize - 1;
      var isPartial = false;

      if (rangeHeader != null &&
          rangeHeader.toLowerCase().startsWith('bytes=')) {
        isPartial = true;
        final spec = rangeHeader.substring('bytes='.length).split(',').first.trim();
        final parts = spec.split('-');
        final startStr = parts[0].trim();
        final endStr = parts.length > 1 ? parts[1].trim() : '';

        if (startStr.isEmpty && endStr.isNotEmpty) {
          final suffix = int.tryParse(endStr) ?? 0;
          start = max(0, totalSize - suffix);
          end = totalSize - 1;
        } else {
          start = int.tryParse(startStr) ?? 0;
          if (endStr.isNotEmpty) {
            end = min(totalSize - 1, int.tryParse(endStr) ?? (totalSize - 1));
          } else {
            end = maxOpenRangeBytes != null
                ? min(totalSize - 1, start + maxOpenRangeBytes! - 1)
                : totalSize - 1;
          }
        }
      }

      if (start < 0 || start >= totalSize || end < start) {
        request.response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes */$totalSize',
        );
        await request.response.close();
        return;
      }

      final length = end - start + 1;
      request.response.statusCode =
          isPartial ? HttpStatus.partialContent : HttpStatus.ok;
      request.response.headers.contentLength = length;
      if (isPartial) {
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes $start-$end/$totalSize',
        );
      }

      if (request.method.toUpperCase() == 'HEAD') {
        await request.response.close();
        return;
      }

      _activeStreams++;
      countedActive = true;
      _lastStreamActivity = DateTime.now();

      // Connect before committing response headers so failures can return 503.
      await _ensureConnected();

      // Deliver each block immediately as it completes with socket backpressure.
      request.response.bufferOutput = false;
      headersSent = true;

      var clientClosed = false;
      unawaited(
        request.response.done.then(
          (_) => clientClosed = true,
          onError: (_) => clientClosed = true,
        ),
      );

      // Build ordered block slices across FerroGram's ordered chunks.
      final ordered = [...item.chunks]..sort((a, b) => a.index.compareTo(b.index));
      final slices = <_BlockSlice>[];
      var chunkBaseOffset = 0;

      for (final chunk in ordered) {
        final chunkEnd = chunkBaseOffset + chunk.size - 1;
        if (chunkEnd < start) {
          chunkBaseOffset += chunk.size;
          continue;
        }
        if (chunkBaseOffset > end) break;

        final readFrom = max(start, chunkBaseOffset) - chunkBaseOffset;
        final readTo = min(end, chunkEnd) - chunkBaseOffset;

        final firstBlock = readFrom ~/ _blockSize;
        final lastBlock = readTo ~/ _blockSize;

        for (var blockIdx = firstBlock; blockIdx <= lastBlock; blockIdx++) {
          final blockStartInChunk = blockIdx * _blockSize;
          final sliceStart = max(0, readFrom - blockStartInChunk);
          final sliceEnd = readTo - blockStartInChunk + 1;
          slices.add(
            _BlockSlice(
              messageId: chunk.messageId,
              blockIndex: blockIdx,
              sliceStart: sliceStart,
              sliceEnd: sliceEnd,
            ),
          );
        }

        chunkBaseOffset += chunk.size;
      }

      if (slices.isNotEmpty) {
        // Keep a continuous sliding window of `_parallelBlocks` MTProto reads
        // in flight ahead of the write cursor, writing strictly in order.
        final pending = Queue<Future<Uint8List>>();
        var nextToSchedule = 0;
        var nextToWrite = 0;

        void fillWindow() {
          while (!clientClosed &&
              nextToSchedule < slices.length &&
              pending.length < _parallelBlocks) {
            final slice = slices[nextToSchedule++];
            pending.add(
              _getBlockWithRetry(channel, slice.messageId, slice.blockIndex),
            );
          }
        }

        void drainPending() {
          for (final f in pending) {
            unawaited(f.catchError((Object _) => Uint8List(0)));
          }
          pending.clear();
        }

        fillWindow();

        try {
          while (pending.isNotEmpty) {
            if (clientClosed || _disposed) {
              break;
            }

            final slice = slices[nextToWrite++];
            final blockBytes = await pending.removeFirst();
            _lastStreamActivity = DateTime.now();

            if (clientClosed || _disposed || blockBytes.isEmpty) {
              break;
            }

            final clampedEnd = min(blockBytes.length, slice.sliceEnd);
            if (clampedEnd > slice.sliceStart) {
              request.response.add(
                Uint8List.sublistView(blockBytes, slice.sliceStart, clampedEnd),
              );
              // Flush gives immediate delivery to the player and natural backpressure
              // when playback is paused (so we don't fetch endlessly in the background).
              await request.response.flush();
            }

            // Refill the sliding window AFTER flush returns so paused players
            // naturally pause Telegram reads once the kernel send buffer fills.
            fillWindow();
          }
        } finally {
          drainPending();
        }
      }

      if (!clientClosed) {
        await request.response.close();
      }
    } catch (_) {
      try {
        if (!headersSent) {
          request.response.statusCode = HttpStatus.internalServerError;
        }
        await request.response.close();
      } catch (_) {}
    } finally {
      if (countedActive) {
        _activeStreams = max(0, _activeStreams - 1);
        _lastStreamActivity = DateTime.now();
      }
    }
  }

  void _prefetchBlock(StorageChannel channel, int messageId, int blockIndex) {
    final key = '${channel.id}:$messageId:$blockIndex';
    if (_blockCache.containsKey(key) || _inFlight.containsKey(key)) return;
    unawaited(
      _getBlockWithRetry(channel, messageId, blockIndex)
          .catchError((Object _) => Uint8List(0)),
    );
  }

  Future<Uint8List> _getBlockWithRetry(
    StorageChannel channel,
    int messageId,
    int blockIndex,
  ) {
    final key = '${channel.id}:$messageId:$blockIndex';
    final cached = _blockCache.remove(key);
    if (cached != null) {
      _blockCache[key] = cached;
      return Future.value(cached);
    }

    final existing = _inFlight[key];
    if (existing != null) return existing;

    final future = () async {
      Object? lastErr;
      for (var attempt = 0; attempt <= _maxBlockRetries; attempt++) {
        if (_disposed) {
          throw StateError('MediaStreamServer has been disposed.');
        }
        try {
          if (attempt > 0) {
            await _ensureConnected();
            if (_disposed) {
              throw StateError('MediaStreamServer has been disposed.');
            }
            await Future<void>.delayed(Duration(milliseconds: 250 * attempt));
          }
          final bytes = await _telegram.downloadDocumentBlock(
            channel: channel,
            messageId: messageId,
            blockIndex: blockIndex,
          );
          if (bytes.isNotEmpty && !_disposed) {
            _blockCache[key] = bytes;
            while (_blockCache.length > _maxBlocksInMemory) {
              _blockCache.remove(_blockCache.keys.first);
            }
          }
          return bytes;
        } catch (err) {
          lastErr = err;
          // Do not retry permanent missing-message / non-document errors.
          if (err is TelegramAuthException &&
              (err.code == 404 ||
                  err.message.contains('does not contain a downloadable'))) {
            rethrow;
          }
        }
      }
      throw lastErr ?? StateError('Failed to download media block $blockIndex.');
    }()
        .whenComplete(() {
      _inFlight.remove(key);
    });

    _inFlight[key] = future;
    return future;
  }

  Future<void> dispose() async {
    _disposed = true;
    _blockCache.clear();
    _inFlight.clear();
    _items.clear();
    final server = _server;
    _server = null;
    await server?.close(force: true);
  }
}
