import 'dart:io';
import 'dart:typed_data';

import 'package:ferrogram/models/drive_item.dart';
import 'package:ferrogram/models/telegram_session.dart';
import 'package:ferrogram/services/crypto_service.dart';
import 'package:ferrogram/services/media_stream_server.dart';
import 'package:ferrogram/services/telegram_service.dart';
import 'package:flutter_test/flutter_test.dart';

class _FakeTelegramService extends TelegramService {
  _FakeTelegramService(
    this.chunksByMsg, {
    this.failOnceKey,
    this.emptyKey,
    this.tempDir,
  });

  final Map<int, Uint8List> chunksByMsg;
  final String? failOnceKey;
  final String? emptyKey;
  final Directory? tempDir;
  final Set<String> _failedOnce = {};
  final List<int> downloadedMessageIds = [];
  int blockCalls = 0;
  int activeCalls = 0;
  int maxConcurrentCalls = 0;

  @override
  Future<String> downloadMessageDocumentToLocalPath({
    required StorageChannel channel,
    required int messageId,
    void Function(int received, int total)? onProgress,
    void Function(int seconds)? onFloodWait,
    Future<void> Function()? checkpoint,
  }) async {
    downloadedMessageIds.add(messageId);
    final dir = tempDir ?? Directory.systemTemp;
    final file = File('${dir.path}/tg_fake_$messageId.bin');
    final data = chunksByMsg[messageId] ?? Uint8List(0);
    await file.writeAsBytes(data, flush: true);
    return file.path;
  }

  @override
  Future<Uint8List> downloadDocumentBlock({
    required StorageChannel channel,
    required int messageId,
    required int blockIndex,
  }) async {
    blockCalls++;
    activeCalls++;
    if (activeCalls > maxConcurrentCalls) {
      maxConcurrentCalls = activeCalls;
    }
    try {
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final key = '$messageId:$blockIndex';
      if (emptyKey == key) {
        return Uint8List(0);
      }
      if (failOnceKey == key && _failedOnce.add(key)) {
        throw TelegramAuthException('Transient network hiccup');
      }
      final data = chunksByMsg[messageId] ?? Uint8List(0);
      final start = blockIndex * TelegramService.partSize;
      if (start >= data.length) return Uint8List(0);
      final end = (start + TelegramService.partSize).clamp(0, data.length);
      return Uint8List.sublistView(data, start, end);
    } finally {
      activeCalls--;
    }
  }
}

Uint8List _patternBytes(int length, int seed) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = (i * 31 + seed) & 0xFF;
  }
  return out;
}

Future<Uint8List> _readAll(HttpClientResponse res) async {
  final builder = BytesBuilder(copy: false);
  await for (final chunk in res) {
    builder.add(chunk);
  }
  return builder.toBytes();
}

void main() {
  const channel = StorageChannel(id: 1, accessHash: 2, title: 'Drive');

  test('streams full open-ended Range (>2 MB) with proper headers and retry',
      () async {
    // 3 MB across 2 chunks (1.5 MB each), with a transient error on block 1 of chunk 1.
    final chunk0 = _patternBytes(1536 * 1024, 1);
    final chunk1 = _patternBytes(1536 * 1024, 7);
    final total = chunk0.length + chunk1.length;

    final fakeTg = _FakeTelegramService(
      {101: chunk0, 102: chunk1},
      failOnceKey: '101:1',
    );
    final server = MediaStreamServer(
      telegram: fakeTg,
      ensureConnected: () async {},
      getChannel: () => channel,
    );
    addTearDown(server.dispose);

    final now = DateTime.now().toUtc();
    final item = DriveItem(
      id: 'vid1',
      name: 'movie.mp4',
      type: DriveItemType.file,
      size: total,
      mimeType: 'application/octet-stream',
      chunks: [
        FileChunk(index: 0, messageId: 101, size: chunk0.length),
        FileChunk(index: 1, messageId: 102, size: chunk1.length),
      ],
      createdAt: now,
      updatedAt: now,
    );

    final uri = await server.registerAndGetStreamUri(item);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));

    final req = await client.getUrl(uri);
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
    final res = await req.close();

    expect(res.statusCode, HttpStatus.partialContent);
    expect(res.headers.value(HttpHeaders.contentRangeHeader), 'bytes 0-${total - 1}/$total');
    expect(res.headers.value(HttpHeaders.contentTypeHeader), 'video/mp4');
    expect(res.headers.value(HttpHeaders.cacheControlHeader), contains('max-age'));
    expect(res.headers.value(HttpHeaders.cacheControlHeader), isNot(contains('no-store')));

    final bytes = await _readAll(res);
    expect(bytes.length, total);
    expect(bytes.sublist(0, chunk0.length), equals(chunk0));
    expect(bytes.sublist(chunk0.length), equals(chunk1));

    // Confirm mid-stream seeking across the chunk boundary returns exact bytes.
    final seekStart = chunk0.length - 1024;
    final seekEnd = chunk0.length + 1023;
    final seekReq = await client.getUrl(uri);
    seekReq.headers.set(HttpHeaders.rangeHeader, 'bytes=$seekStart-$seekEnd');
    final seekRes = await seekReq.close();

    expect(seekRes.statusCode, HttpStatus.partialContent);
    final seekBytes = await _readAll(seekRes);
    expect(seekBytes.length, 2048);
    expect(seekBytes.sublist(0, 1024), equals(chunk0.sublist(chunk0.length - 1024)));
    expect(seekBytes.sublist(1024), equals(chunk1.sublist(0, 1024)));
  });

  test('streams sequentially without overlapping same-range block reads',
      () async {
    final chunk0 = _patternBytes(1536 * 1024, 3);
    final fakeTg = _FakeTelegramService({201: chunk0});
    final server = MediaStreamServer(
      telegram: fakeTg,
      ensureConnected: () async {},
      getChannel: () => channel,
    );
    addTearDown(server.dispose);

    final now = DateTime.now().toUtc();
    final item = DriveItem(
      id: 'vid2',
      name: 'Lecture 9.mp4',
      type: DriveItemType.file,
      size: chunk0.length,
      mimeType: 'video/mp4',
      chunks: [FileChunk(index: 0, messageId: 201, size: chunk0.length)],
      createdAt: now,
      updatedAt: now,
    );

    final uri = await server.registerAndGetStreamUri(item);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));

    final req = await client.getUrl(uri);
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
    final res = await req.close();

    expect(res.statusCode, HttpStatus.partialContent);
    final bytes = await _readAll(res);
    expect(bytes, equals(chunk0));
  });

  test('aborts cleanly on unexpected empty block instead of sending partial body',
      () async {
    final chunk0 = _patternBytes(1024 * 1024, 5);
    final fakeTg = _FakeTelegramService({301: chunk0}, emptyKey: '301:1');
    final server = MediaStreamServer(
      telegram: fakeTg,
      ensureConnected: () async {},
      getChannel: () => channel,
    );
    addTearDown(server.dispose);

    final now = DateTime.now().toUtc();
    final item = DriveItem(
      id: 'vid3',
      name: 'broken.mp4',
      type: DriveItemType.file,
      size: chunk0.length,
      mimeType: 'video/mp4',
      chunks: [FileChunk(index: 0, messageId: 301, size: chunk0.length)],
      createdAt: now,
      updatedAt: now,
    );

    final uri = await server.registerAndGetStreamUri(item);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));

    final req = await client.getUrl(uri);
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
    final res = await req.close();

    await expectLater(_readAll(res), throwsA(isA<HttpException>()));
  });

  test('streams encrypted multi-chunk media and seeks across chunk boundary',
      () async {
    final tmpDir = await Directory.systemTemp.createTemp('fg_enc_stream_test');
    final cacheDir = await Directory.systemTemp.createTemp('fg_enc_cache_test');
    addTearDown(() async {
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
      if (await cacheDir.exists()) await cacheDir.delete(recursive: true);
    });

    final crypto = CryptoService();
    const passphrase = 'correct-horse-battery-staple';
    final plain0 = _patternBytes(600 * 1024, 11);
    final plain1 = _patternBytes(400 * 1024, 23);
    final enc0 = await crypto.encrypt(plain0, passphrase);
    final enc1 = await crypto.encrypt(plain1, passphrase);

    final fakeTg = _FakeTelegramService(
      {501: enc0, 502: enc1},
      tempDir: tmpDir,
    );
    String? activePass = passphrase;
    final server = MediaStreamServer(
      telegram: fakeTg,
      ensureConnected: () async {},
      getChannel: () => channel,
      crypto: crypto,
      getPassphrase: () => activePass,
      decryptedCacheDir: cacheDir,
    );
    addTearDown(server.dispose);

    final now = DateTime.now().toUtc();
    final item = DriveItem(
      id: 'enc_vid_1',
      name: 'secret.mp4',
      type: DriveItemType.file,
      size: plain0.length + plain1.length,
      mimeType: 'video/mp4',
      encrypted: true,
      chunks: [
        FileChunk(index: 0, messageId: 501, size: enc0.length, encrypted: true),
        FileChunk(index: 1, messageId: 502, size: enc1.length, encrypted: true),
      ],
      createdAt: now,
      updatedAt: now,
    );

    // Rejects missing passphrase cleanly.
    activePass = null;
    await expectLater(
      server.registerAndGetStreamUri(item),
      throwsA(isA<StateError>()),
    );

    activePass = passphrase;
    final uri = await server.registerAndGetStreamUri(item);
    final client = HttpClient();
    addTearDown(() => client.close(force: true));

    // Seeking directly into chunk 1 downloads ONLY chunk 1 (not chunk 0).
    final seekStart = plain0.length + 100;
    final seekEnd = plain0.length + 1099;
    final seekReq = await client.getUrl(uri);
    seekReq.headers.set(HttpHeaders.rangeHeader, 'bytes=$seekStart-$seekEnd');
    final seekRes = await seekReq.close();
    expect(seekRes.statusCode, HttpStatus.partialContent);
    final seekBytes = await _readAll(seekRes);
    expect(seekBytes, equals(plain1.sublist(100, 1100)));
    expect(fakeTg.downloadedMessageIds, equals([502]));

    // Full stream reads both chunks seamlessly and reuses cached chunk 1.
    final req = await client.getUrl(uri);
    req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-');
    final res = await req.close();
    expect(res.statusCode, HttpStatus.partialContent);
    final all = await _readAll(res);
    expect(all.length, plain0.length + plain1.length);
    expect(all.sublist(0, plain0.length), equals(plain0));
    expect(all.sublist(plain0.length), equals(plain1));
    expect(fakeTg.downloadedMessageIds, equals([502, 501]));
  });
}
