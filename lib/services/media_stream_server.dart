import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show debugPrint;
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../models/drive_item.dart';
import '../models/telegram_session.dart';
import 'crypto_service.dart';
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

class _EncryptedChunkSpan {
  const _EncryptedChunkSpan({
    required this.chunk,
    required this.plainStart,
    required this.plainLength,
  });

  final FileChunk chunk;
  final int plainStart;
  final int plainLength;
}

class _DecryptedChunkEntry {
  _DecryptedChunkEntry({required this.file, required this.plainLength});

  final File file;
  final int plainLength;
}

/// Local loopback HTTP server (`127.0.0.1`) that translates HTTP `Range`
/// requests (`206 Partial Content`) into 512 KB-aligned Telegram MTProto
/// `upload.getFile` block reads (unencrypted) or on-demand, AES-256-GCM
/// authenticated chunk reads backed by a small LRU disk cache (encrypted).
///
/// Key streaming properties:
/// - Open-ended `Range: bytes=start-` requests stream continuously to EOF
///   instead of forcing players to stall and reconnect every few MB.
/// - Continuous sliding-window parallel fetching keeps up to [_parallelBlocks]
///   MTProto requests in flight ahead of playback while flushing each block
///   immediately with socket backpressure so paused playback stops downloading.
/// - Encrypted streams authenticate each 32 MB chunk before emitting a single
///   plaintext byte, store at most [_maxDecryptedChunksOnDisk] chunks on disk
///   (LRU evicted), and wipe that temp cache on [dispose].
/// - Allows player-side buffering (`Cache-Control: private, max-age=3600`) and
///   infers proper media MIME types for reliable demuxing.
/// - Retries transient block errors cleanly before aborting a stream.
class MediaStreamServer {
  MediaStreamServer({
    required this._telegram,
    required this._ensureConnected,
    required this._getChannel,
    this.maxOpenRangeBytes,
    CryptoService? crypto,
    this._getPassphrase,
    Directory? decryptedCacheDir,
  })  : _crypto = crypto ?? CryptoService(),
        _decryptedCacheDirOverride = decryptedCacheDir;

  static const int _blockSize = TelegramService.partSize; // 512 KB
  // Keep smaller LRU on Android to leave RAM for MediaCodec.
  static final int _maxBlocksInMemory = Platform.isAndroid ? 32 : 96; // 16 MB / 48 MB
  // Keep at most 3 decrypted 32 MB chunks on disk (~96 MB cap, LRU evicted).
  static const int _maxDecryptedChunksOnDisk = 3;
  // TDLib manages parallel MTProto connections internally per fileId; sending
  // multiple concurrent offset/limit calls cancels the active download window.
  static const int _parallelBlocks = 1;
  static const int _maxBlockRetries = 2;

  final TelegramService _telegram;
  final Future<void> Function() _ensureConnected;
  final StorageChannel? Function() _getChannel;
  final CryptoService _crypto;
  final String? Function()? _getPassphrase;
  final Directory? _decryptedCacheDirOverride;

  /// Optional cap for open-ended Range requests (defaults to full remaining
  /// file so video players never stall hitting artificial chunk boundaries).
  final int? maxOpenRangeBytes;

  HttpServer? _server;
  bool _disposed = false;
  Directory? _decryptedCacheDir;
  final Map<String, DriveItem> _items = {};
  final LinkedHashMap<String, Uint8List> _blockCache =
      LinkedHashMap<String, Uint8List>();
  final Map<String, Future<Uint8List>> _inFlight = {};
  final LinkedHashMap<String, _DecryptedChunkEntry> _decryptedChunkCache =
      LinkedHashMap<String, _DecryptedChunkEntry>();
  final Map<String, Future<_DecryptedChunkEntry>> _decryptedInFlight = {};
  final Map<String, Set<void Function()>> _activeAbortHooks = {};
  int _activeStreams = 0;
  DateTime? _lastStreamActivity;

  /// Immediately aborts any open HTTP stream responses for [itemId] by closing
  /// their underlying sockets. Crucial before tearing down GStreamer/mpv players
  /// on Linux where `GST_STATE_NULL` blocks the GTK/Dart main thread waiting for
  /// `souphttpsrc` to observe EOF/RST.
  void abortStreamsFor(String itemId) {
    final hooks = _activeAbortHooks.remove(itemId);
    if (hooks == null || hooks.isEmpty) return;
    for (final abort in List<void Function()>.from(hooks)) {
      try {
        abort();
      } catch (_) {}
    }
  }

  /// Aborts every currently active stream response across all items.
  void abortAllStreams() {
    final ids = List<String>.from(_activeAbortHooks.keys);
    for (final id in ids) {
      abortStreamsFor(id);
    }
  }

  /// Returns `true` while a media stream request is open or recently active,
  /// allowing background sync polls to avoid interrupting MTProto throughput.
  bool get hasActiveStreams {
    if (_activeStreams > 0) return true;
    final last = _lastStreamActivity;
    if (last == null) return false;
    return DateTime.now().difference(last) < const Duration(seconds: 10);
  }

  /// Registers [item], starts non-blocking head prewarming, and returns a
  /// loopback URL the media player can stream from.
  Future<Uri> registerAndGetStreamUri(DriveItem item) async {
    if (_disposed) {
      throw StateError('MediaStreamServer has been disposed.');
    }
    final hasEncrypted = item.encrypted || item.chunks.any((c) => c.encrypted);
    if (hasEncrypted) {
      final pass = _getPassphrase?.call();
      if (pass == null || pass.isEmpty) {
        throw StateError(
          'This file is AES-256-GCM encrypted. Set your passphrase in Settings before streaming.',
        );
      }
    }
    await _ensureStarted();
    final server = _server;
    if (_disposed || server == null) {
      throw StateError('MediaStreamServer has been disposed.');
    }
    _items[item.id] = item;
    _lastStreamActivity = DateTime.now();
    if (!hasEncrypted) {
      _prewarmItem(item);
    }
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

  /// Prewarms the first block while the native player initializes without
  /// issuing competing tail probes that would interrupt TDLib's download window.
  void _prewarmItem(DriveItem item) {
    final channel = _getChannel();
    if (channel == null || item.chunks.isEmpty || item.size <= 0) return;

    final ordered = [...item.chunks]..sort((a, b) => a.index.compareTo(b.index));
    unawaited(
      _ensureConnected().then((_) {
        if (_disposed) return;
        _prefetchBlock(channel, ordered.first.messageId, 0);
      }).catchError((Object _) {}),
    );
  }

  Future<void> _handleRequest(HttpRequest request) async {
    var headersSent = false;
    var countedActive = false;
    String? activeItemId;
    void Function()? abortHook;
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

      var clientClosed = false;
      activeItemId = item.id;
      abortHook = () {
        clientClosed = true;
        try {
          unawaited(
            request.response
                .detachSocket(writeHeaders: false)
                .then((socket) => socket.destroy())
                .catchError((Object _) {}),
          );
        } catch (_) {}
      };
      _activeAbortHooks.putIfAbsent(item.id, () => <void Function()>{}).add(
        abortHook,
      );

      // Connect before committing response headers so failures can return 503.
      await _ensureConnected();
      if (clientClosed || _disposed) return;

      // Deliver each block immediately as it completes with socket backpressure.
      request.response.bufferOutput = false;
      headersSent = true;

      unawaited(
        request.response.done.then(
          (_) => clientClosed = true,
          onError: (_) => clientClosed = true,
        ),
      );

      final hasEncrypted = item.encrypted || item.chunks.any((c) => c.encrypted);
      if (hasEncrypted) {
        await _streamEncryptedRange(
          request: request,
          item: item,
          channel: channel,
          start: start,
          end: end,
          isClientClosed: () => clientClosed,
        );
        if (!clientClosed) {
          await request.response.close();
        }
        return;
      }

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

            if (clientClosed || _disposed) {
              break;
            }
            if (blockBytes.isEmpty) {
              throw StateError(
                'Unexpected empty media block ${slice.blockIndex} for message ${slice.messageId}.',
              );
            }

            final clampedEnd = min(blockBytes.length, slice.sliceEnd);
            if (clampedEnd <= slice.sliceStart) {
              throw StateError(
                'Unexpected short media block ${slice.blockIndex} (${blockBytes.length} bytes) for message ${slice.messageId}.',
              );
            }
            request.response.add(
              Uint8List.sublistView(blockBytes, slice.sliceStart, clampedEnd),
            );
            // Flush gives immediate delivery to the player and natural backpressure
            // when playback is paused (so we don't fetch endlessly in the background).
            await request.response.flush();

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
    } catch (e, st) {
      debugPrint('[MediaStreamServer] Stream error for ${request.uri}: $e\n$st');
      try {
        if (!headersSent) {
          request.response.statusCode = HttpStatus.internalServerError;
        }
        await request.response.close();
      } catch (_) {}
    } finally {
      if (activeItemId != null && abortHook != null) {
        final hooks = _activeAbortHooks[activeItemId];
        hooks?.remove(abortHook);
        if (hooks != null && hooks.isEmpty) {
          _activeAbortHooks.remove(activeItemId);
        }
      }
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

  List<_EncryptedChunkSpan> _buildEncryptedSpans(DriveItem item) {
    final ordered = [...item.chunks]..sort((a, b) => a.index.compareTo(b.index));
    final totalRaw = ordered.fold<int>(0, (s, c) => s + c.size);
    final encCount = ordered.where((c) => c.encrypted || item.encrypted).length;
    final hasHeaderOverhead =
        encCount > 0 && totalRaw >= item.size + encCount * CryptoService.headerLength;

    final spans = <_EncryptedChunkSpan>[];
    var cursor = 0;
    for (final chunk in ordered) {
      final isEnc = chunk.encrypted || item.encrypted;
      final plainLen = (isEnc && hasHeaderOverhead)
          ? max(0, chunk.size - CryptoService.headerLength)
          : chunk.size;
      spans.add(
        _EncryptedChunkSpan(
          chunk: chunk,
          plainStart: cursor,
          plainLength: plainLen,
        ),
      );
      cursor += plainLen;
    }
    return spans;
  }

  Future<void> _streamEncryptedRange({
    required HttpRequest request,
    required DriveItem item,
    required StorageChannel channel,
    required int start,
    required int end,
    required bool Function() isClientClosed,
  }) async {
    final passphrase = _getPassphrase?.call();
    if (passphrase == null || passphrase.isEmpty) {
      throw StateError('Missing encryption passphrase for streaming.');
    }

    final spans = _buildEncryptedSpans(item);
    for (final span in spans) {
      if (isClientClosed() || _disposed) return;
      final spanEnd = span.plainStart + span.plainLength - 1;
      if (spanEnd < start) continue;
      if (span.plainStart > end) break;

      final entry = await _getDecryptedChunkFile(
        item: item,
        channel: channel,
        chunk: span.chunk,
        passphrase: passphrase,
      );
      _lastStreamActivity = DateTime.now();
      if (isClientClosed() || _disposed) return;

      final readFrom = max(start, span.plainStart) - span.plainStart;
      final readToExclusive =
          min(end, spanEnd) - span.plainStart + 1;
      final clampedEnd = min(entry.plainLength, readToExclusive);
      if (clampedEnd <= readFrom) continue;

      await for (final bytes in entry.file.openRead(readFrom, clampedEnd)) {
        if (isClientClosed() || _disposed) return;
        request.response.add(bytes);
        await request.response.flush();
        _lastStreamActivity = DateTime.now();
      }
    }
  }

  Future<Directory> _ensureDecryptedCacheDir() async {
    final existing = _decryptedCacheDir;
    if (existing != null) return existing;
    final base = _decryptedCacheDirOverride ??
        Directory(p.join(
            (await getTemporaryDirectory()).path, 'ferrogram_stream_cache'));
    await base.create(recursive: true);
    _decryptedCacheDir = base;
    return base;
  }

  Future<_DecryptedChunkEntry> _getDecryptedChunkFile({
    required DriveItem item,
    required StorageChannel channel,
    required FileChunk chunk,
    required String passphrase,
  }) {
    final key = '${channel.id}:${item.id}:${chunk.messageId}';
    final cached = _decryptedChunkCache.remove(key);
    if (cached != null) {
      if (cached.file.existsSync()) {
        _decryptedChunkCache[key] = cached;
        return Future.value(cached);
      }
    }

    final existing = _decryptedInFlight[key];
    if (existing != null) return existing;

    final future = () async {
      final cacheDir = await _ensureDecryptedCacheDir();
      final localPath = await _telegram.downloadMessageDocumentToLocalPath(
        channel: channel,
        messageId: chunk.messageId,
      );
      if (_disposed) {
        throw StateError('MediaStreamServer has been disposed.');
      }
      final rawFile = File(localPath);
      final rawBytes = await rawFile.readAsBytes();
      final needsDecrypt =
          chunk.encrypted || item.encrypted || _crypto.isEncryptedBlob(rawBytes);
      final plainBytes =
          needsDecrypt ? await _crypto.decrypt(rawBytes, passphrase) : rawBytes;

      final safeId = item.id.replaceAll(RegExp(r'[^a-zA-Z0-9_-]'), '_');
      final outFile =
          File(p.join(cacheDir.path, '${safeId}_${chunk.messageId}.dec'));
      final tmpFile = File('${outFile.path}.part');
      await tmpFile.writeAsBytes(plainBytes, flush: true);
      if (_disposed) {
        await tmpFile.delete().catchError((Object _) => tmpFile);
        throw StateError('MediaStreamServer has been disposed.');
      }
      await tmpFile.rename(outFile.path);

      final entry = _DecryptedChunkEntry(
        file: outFile,
        plainLength: plainBytes.length,
      );
      _decryptedChunkCache[key] = entry;
      while (_decryptedChunkCache.length > _maxDecryptedChunksOnDisk) {
        final oldestKey = _decryptedChunkCache.keys.first;
        final oldest = _decryptedChunkCache.remove(oldestKey);
        if (oldest != null) {
          unawaited(oldest.file.delete().catchError((Object _) => oldest.file));
        }
      }
      return entry;
    }()
        .whenComplete(() {
      _decryptedInFlight.remove(key);
    });

    _decryptedInFlight[key] = future;
    return future;
  }

  Future<void> dispose() async {
    _disposed = true;
    _blockCache.clear();
    _inFlight.clear();
    final entries = _decryptedChunkCache.values.toList();
    _decryptedChunkCache.clear();
    _decryptedInFlight.clear();
    _items.clear();
    final server = _server;
    _server = null;
    await server?.close(force: true);
    for (final e in entries) {
      try {
        if (await e.file.exists()) await e.file.delete();
      } catch (_) {}
    }
    final cacheDir = _decryptedCacheDir;
    _decryptedCacheDir = null;
    if (cacheDir != null && _decryptedCacheDirOverride == null) {
      try {
        if (await cacheDir.exists()) await cacheDir.delete(recursive: true);
      } catch (_) {}
    }
  }
}
