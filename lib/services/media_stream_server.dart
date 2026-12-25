import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../models/drive_item.dart';
import '../models/telegram_session.dart';
import 'telegram_service.dart';

/// Local loopback HTTP server (`127.0.0.1`) that translates HTTP `Range`
/// requests (`206 Partial Content`) into 512 KB-aligned Telegram MTProto
/// `upload.getFile` block reads.
///
/// This enables **instant playback and scrubbing/seeking** on multi-GB
/// unencrypted videos without downloading the whole file upfront.
class MediaStreamServer {
  MediaStreamServer({
    required this._telegram,
    required this._ensureConnected,
    required this._getChannel,
  });

  static const int _blockSize = TelegramService.partSize; // 512 KB
  static const int _maxBlocksInMemory = 48; // ~24 MB LRU cache
  static const int _maxOpenRangeBytes = 4 * 1024 * 1024; // 4 MB per open Range

  final TelegramService _telegram;
  final Future<void> Function() _ensureConnected;
  final StorageChannel? Function() _getChannel;

  HttpServer? _server;
  final Map<String, DriveItem> _items = {};
  final LinkedHashMap<String, Uint8List> _blockCache =
      LinkedHashMap<String, Uint8List>();
  final Map<String, Future<Uint8List>> _inFlight = {};

  /// Registers [item] and returns a loopback URL the video player can stream from.
  Future<Uri> registerAndGetStreamUri(DriveItem item) async {
    await _ensureStarted();
    _items[item.id] = item;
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

  Future<void> _handleRequest(HttpRequest request) async {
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

      await _ensureConnected();

      // Stream requested bytes chunk-by-chunk across FerroGram's ordered chunks.
      final ordered = [...item.chunks]..sort((a, b) => a.index.compareTo(b.index));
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
          final blockBytes = await _getBlock(channel, chunk.messageId, blockIdx);
          if (blockBytes.isEmpty) break;

          final blockStartInChunk = blockIdx * _blockSize;
          final sliceStart = max(0, readFrom - blockStartInChunk);
          final sliceEnd = min(blockBytes.length, readTo - blockStartInChunk + 1);
          if (sliceEnd > sliceStart) {
            request.response.add(
              Uint8List.sublistView(blockBytes, sliceStart, sliceEnd),
            );
          }
        }

        chunkBaseOffset += chunk.size;
      }

      await request.response.flush();
      await request.response.close();
    } catch (_) {
      try {
        request.response.statusCode = HttpStatus.internalServerError;
        await request.response.close();
      } catch (_) {}
    }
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
