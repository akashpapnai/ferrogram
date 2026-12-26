import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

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
/// Uses background head/tail prewarming, bounded parallel block fetching,
/// immediate unbuffered flushing, and sliding-window lookahead prefetching so
/// unencrypted videos start almost immediately and scrub smoothly.
class MediaStreamServer {
  MediaStreamServer({
    required this._telegram,
    required this._ensureConnected,
    required this._getChannel,
  });

  static const int _blockSize = TelegramService.partSize; // 512 KB
  static const int _maxBlocksInMemory = 64; // ~32 MB LRU cache
  static const int _maxOpenRangeBytes = 2 * 1024 * 1024; // 2 MB per open Range
  static const int _parallelBlocks = 4; // Concurrent MTProto getFile calls
  static const int _prewarmHeadBlocks = 3; // 1.5 MB head prewarm on open
  static const int _prefetchAheadBlocks = 4; // 2 MB lookahead behind active range

  final TelegramService _telegram;
  final Future<void> Function() _ensureConnected;
  final StorageChannel? Function() _getChannel;

  HttpServer? _server;
  final Map<String, DriveItem> _items = {};
  final LinkedHashMap<String, Uint8List> _blockCache =
      LinkedHashMap<String, Uint8List>();
  final Map<String, Future<Uint8List>> _inFlight = {};

  /// Registers [item], starts non-blocking head/tail prewarming, and returns a
  /// loopback URL the video player can stream from.
  Future<Uri> registerAndGetStreamUri(DriveItem item) async {
    await _ensureStarted();
    _items[item.id] = item;
    _prewarmItem(item);
    final port = _server!.port;
    final encodedName = Uri.encodeComponent(item.name);
    return Uri.parse('http://127.0.0.1:$port/stream/${item.id}/$encodedName');
  }

  Future<void> _ensureStarted() async {
    if (_server != null) return;
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    _server = server;
    server.listen(_handleRequest, onError: (_) {});
  }

  /// Prewarms the first few blocks (and the last block for non-faststart
  /// MP4/MOV `moov` atom probes) while the native player initializes.
  void _prewarmItem(DriveItem item) {
    final channel = _getChannel();
    if (channel == null || item.chunks.isEmpty || item.size <= 0) return;

    final ordered = [...item.chunks]..sort((a, b) => a.index.compareTo(b.index));
    unawaited(
      _ensureConnected().then((_) {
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
      final contentType = item.mimeType ?? 'video/mp4';

      request.response.headers
        ..set(HttpHeaders.acceptRangesHeader, 'bytes')
        ..set(HttpHeaders.contentTypeHeader, contentType)
        ..set(HttpHeaders.cacheControlHeader, 'no-store');

      final rangeHeader = request.headers.value(HttpHeaders.rangeHeader);
      int start = 0;
      int end = min(totalSize - 1, _maxOpenRangeBytes - 1);
      var isPartial = false;

      if (rangeHeader != null && rangeHeader.startsWith('bytes=')) {
        isPartial = true;
        final spec = rangeHeader.substring('bytes='.length).split(',').first.trim();
        final parts = spec.split('-');
        final startStr = parts[0].trim();
        final endStr = parts.length > 1 ? parts[1].trim() : '';

        if (startStr.isEmpty && endStr.isNotEmpty) {
          // Suffix byte range: bytes=-500
          final suffix = int.tryParse(endStr) ?? 0;
          start = max(0, totalSize - suffix);
          end = totalSize - 1;
        } else {
          start = int.tryParse(startStr) ?? 0;
          if (endStr.isNotEmpty) {
            end = min(totalSize - 1, int.tryParse(endStr) ?? (totalSize - 1));
          } else {
            end = min(totalSize - 1, start + _maxOpenRangeBytes - 1);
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

      // Stream each block directly to the loopback socket as soon as it arrives
      // instead of buffering the entire Range response before sending.
      request.response.bufferOutput = false;
      headersSent = true;

      var clientClosed = false;
      unawaited(
        request.response.done.then(
          (_) => clientClosed = true,
          onError: (_) => clientClosed = true,
        ),
      );

      await _ensureConnected();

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
        // Keep up to `_parallelBlocks` MTProto reads in flight simultaneously,
        // while writing each completed block strictly in order.
        final pending = Queue<Future<Uint8List>>();
        var nextToSchedule = 0;
        var nextToWrite = 0;

        void fillWindow() {
          while (!clientClosed &&
              nextToSchedule < slices.length &&
              pending.length < _parallelBlocks) {
            final slice = slices[nextToSchedule++];
            pending.add(_getBlock(channel, slice.messageId, slice.blockIndex));
          }
        }

        var prefetchTriggered = false;

        void maybePrefetchAhead() {
          if (!prefetchTriggered &&
              !clientClosed &&
              nextToSchedule == slices.length &&
              end < totalSize - 1) {
            prefetchTriggered = true;
            _prefetchAhead(channel, ordered, end + 1);
          }
        }

        fillWindow();
        maybePrefetchAhead();

        while (pending.isNotEmpty) {
          if (clientClosed) {
            // Drain any remaining futures so errors don't go unhandled.
            for (final f in pending) {
              unawaited(f.catchError((Object _) => Uint8List(0)));
            }
            break;
          }

          final slice = slices[nextToWrite++];
          final blockBytes = await pending.removeFirst();
          fillWindow();
          maybePrefetchAhead();

          if (blockBytes.isEmpty) break;
          if (clientClosed) {
            for (final f in pending) {
              unawaited(f.catchError((Object _) => Uint8List(0)));
            }
            break;
          }

          final clampedEnd = min(blockBytes.length, slice.sliceEnd);
          if (clampedEnd > slice.sliceStart) {
            request.response.add(
              Uint8List.sublistView(blockBytes, slice.sliceStart, clampedEnd),
            );
          }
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
    }
  }

  /// Schedules background prefetch of up to [_prefetchAheadBlocks] starting at
  /// byte offset [byteOffset] across [orderedChunks].
  void _prefetchAhead(
    StorageChannel channel,
    List<FileChunk> orderedChunks,
    int byteOffset,
  ) {
    var chunkBaseOffset = 0;
    var scheduled = 0;

    for (final chunk in orderedChunks) {
      if (scheduled >= _prefetchAheadBlocks) break;
      final chunkEnd = chunkBaseOffset + chunk.size - 1;
      if (chunkEnd < byteOffset) {
        chunkBaseOffset += chunk.size;
        continue;
      }

      final startInChunk = max(0, byteOffset - chunkBaseOffset);
      final firstBlock = startInChunk ~/ _blockSize;
      final totalBlocks = (chunk.size + _blockSize - 1) ~/ _blockSize;

      for (var b = firstBlock;
          b < totalBlocks && scheduled < _prefetchAheadBlocks;
          b++) {
        _prefetchBlock(channel, chunk.messageId, b);
        scheduled++;
      }

      chunkBaseOffset += chunk.size;
    }
  }

  void _prefetchBlock(StorageChannel channel, int messageId, int blockIndex) {
    final key = '${channel.id}:$messageId:$blockIndex';
    if (_blockCache.containsKey(key) || _inFlight.containsKey(key)) return;
    unawaited(_getBlock(channel, messageId, blockIndex).catchError((Object _) => Uint8List(0)));
  }

  Future<Uint8List> _getBlock(
    StorageChannel channel,
    int messageId,
    int blockIndex,
  ) {
    final key = '${channel.id}:$messageId:$blockIndex';
    final cached = _blockCache.remove(key);
    if (cached != null) {
      // Refresh LRU position.
      _blockCache[key] = cached;
      return Future.value(cached);
    }

    final existing = _inFlight[key];
    if (existing != null) return existing;

    final future = _telegram
        .downloadDocumentBlock(
          channel: channel,
          messageId: messageId,
          blockIndex: blockIndex,
        )
        .then((bytes) {
          _inFlight.remove(key);
          if (bytes.isNotEmpty) {
            _blockCache[key] = bytes;
            while (_blockCache.length > _maxBlocksInMemory) {
              _blockCache.remove(_blockCache.keys.first);
            }
          }
          return bytes;
        })
        .catchError((Object err) {
          _inFlight.remove(key);
          throw err;
        });

    _inFlight[key] = future;
    return future;
  }

  Future<void> dispose() async {
    _blockCache.clear();
    _inFlight.clear();
    _items.clear();
    await _server?.close(force: true);
    _server = null;
  }
}
