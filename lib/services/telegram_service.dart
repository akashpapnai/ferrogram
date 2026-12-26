import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:t/t.dart' as t;
import 'package:tg/tg.dart' as tg;

import '../models/drive_item.dart';
import '../models/telegram_session.dart';
import 'crypto_service.dart';
import 'telegram_socket.dart';

class TelegramAuthException implements Exception {
  TelegramAuthException(this.message, {this.code, this.rawMessage});

  final String message;
  final int? code;
  final String? rawMessage;

  @override
  String toString() => message;
}

class TelegramTwoFactorRequiredException implements Exception {
  TelegramTwoFactorRequiredException({this.hint});
  final String? hint;
}

class TelegramUploadedChunk {
  const TelegramUploadedChunk({
    required this.messageId,
    required this.size,
  });

  final int messageId;
  final int size;
}

/// Pure-Dart MTProto client service built on `tg` + `t` (Layer 237).
///
/// Connects directly from the user's device to Telegram's servers with no
/// intermediate backend server required.
class TelegramService {
  TelegramService({CryptoService? cryptoService})
      : _crypto = cryptoService ?? CryptoService();

  /// Telegram's production DC list used for initial bootstrap and fallback.
  static const Map<int, String> defaultDcIps = {
    1: '149.154.175.53',
    2: '149.154.167.50',
    3: '149.154.175.100',
    4: '149.154.167.91',
    5: '91.108.56.130',
  };

  /// Telegram MTProto upload/download part size (512 KB, divisible by 4096).
  static const int partSize = 512 * 1024;

  /// Telegram MTProto `upload.getFile` supports up to 1 MB on 1 MB-aligned offsets.
  static const int downloadPartSize = 1024 * 1024;

  /// Number of concurrent 512 KB parts pipelined per uploaded file.
  static const int uploadPartConcurrency = 6;

  /// Number of concurrent 1 MB parts pipelined per downloaded file.
  static const int downloadPartConcurrency = 6;

  /// Hard global cap on concurrent upload/download part RPCs across ALL active
  /// transfers so uploading dozens of large files never multiplies memory or
  /// socket buffer pressure (1 file still gets all 6 pipelined parts).
  static const int maxGlobalUploadPartsInFlight = 6;
  static const int maxGlobalDownloadPartsInFlight = 6;

  /// Telegram requires `saveBigFilePart` for files > 10 MB.
  static const int bigFileThreshold = 10 * 1024 * 1024;

  /// Logical chunk size for FerroGram unencrypted multi-part uploads (100 MB).
  /// Unencrypted chunks stream directly from disk in 512 KB slices, so memory
  /// stays flat at a few MB regardless of chunk size.
  static const int defaultChunkSize = 100 * 1024 * 1024;

  /// Logical chunk size for encrypted uploads (32 MB). Keeps peak RAM low
  /// while remaining fully compatible with existing `FileChunk` records.
  static const int encryptedChunkSize = 32 * 1024 * 1024;

  static const String indexMagicCaption = '[FERROGRAM_INDEX_V1]';
  static const String indexFileName = 'ferrogram_index_v1.json';

  final CryptoService _crypto;
  final Random _random = Random.secure();

  int _uploadPartsInFlight = 0;
  final Queue<Completer<void>> _uploadPartWaiters = Queue<Completer<void>>();
  int _downloadPartsInFlight = 0;
  final Queue<Completer<void>> _downloadPartWaiters = Queue<Completer<void>>();

  Future<void> _acquireUploadPartSlot() async {
    if (_uploadPartsInFlight < maxGlobalUploadPartsInFlight) {
      _uploadPartsInFlight++;
      return;
    }
    final waiter = Completer<void>();
    _uploadPartWaiters.add(waiter);
    await waiter.future;
  }

  void _releaseUploadPartSlot() {
    if (_uploadPartWaiters.isNotEmpty) {
      _uploadPartWaiters.removeFirst().complete();
      return;
    }
    if (_uploadPartsInFlight > 0) _uploadPartsInFlight--;
  }

  Future<void> _acquireDownloadPartSlot() async {
    if (_downloadPartsInFlight < maxGlobalDownloadPartsInFlight) {
      _downloadPartsInFlight++;
      return;
    }
    final waiter = Completer<void>();
    _downloadPartWaiters.add(waiter);
    await waiter.future;
  }

  void _releaseDownloadPartSlot() {
    if (_downloadPartWaiters.isNotEmpty) {
      _downloadPartWaiters.removeFirst().complete();
      return;
    }
    if (_downloadPartsInFlight > 0) _downloadPartsInFlight--;
  }

  TelegramIoSocket? _socket;
  tg.Client? _client;
  StreamSubscription<t.UpdatesBase>? _updatesSub;
  TelegramSessionData? _session;
  final List<t.DcOption> _dcOptions = [];

  /// Invoked when Telegram pushes a new/pinned FerroGram index update in real time.
  void Function(int? hintMessageId)? onRemoteIndexUpdated;

  t.AuthSentCode? _pendingSentCode;
  String? _pendingPhone;
  t.AccountPassword? _pendingPassword;

  bool get isConnected => _client != null;
  TelegramSessionData? get currentSession => _session;

  Future<void> disconnect() async {
    final sub = _updatesSub;
    _updatesSub = null;
    if (sub != null) {
      unawaited(sub.cancel());
    }
    final sock = _socket;
    _socket = null;
    _client = null;
    if (sock != null) {
      unawaited(sock.close());
    }
  }

  void _listenToRealtimeUpdates(tg.Client client) {
    _updatesSub?.cancel();
    _updatesSub = client.stream.listen(
      _handleRealtimeUpdate,
      onError: (_) {},
    );
  }

  void _handleRealtimeUpdate(t.UpdatesBase event) {
    final channelId = _session?.channel?.id;
    if (channelId == null) return;

    List<t.UpdateBase> updates = const [];
    if (event is t.Updates) {
      updates = event.updates;
    } else if (event is t.UpdatesCombined) {
      updates = event.updates;
    } else if (event is t.UpdateShort) {
      updates = [event.update];
    }

    for (final u in updates) {
      if (u is t.UpdatePinnedChannelMessages && u.channelId == channelId) {
        if (u.pinned && u.messages.isNotEmpty) {
          onRemoteIndexUpdated?.call(u.messages.reduce(max));
        }
        return;
      }
      if (u is t.UpdateNewChannelMessage && u.message is t.Message) {
        final msg = u.message as t.Message;
        final peer = msg.peerId;
        if (peer is t.PeerChannel &&
            peer.channelId == channelId &&
            msg.message.startsWith(indexMagicCaption)) {
          onRemoteIndexUpdated?.call(msg.id);
          return;
        }
      }
      if (u is t.UpdateEditChannelMessage && u.message is t.Message) {
        final msg = u.message as t.Message;
        final peer = msg.peerId;
        if (peer is t.PeerChannel &&
            peer.channelId == channelId &&
            msg.message.startsWith(indexMagicCaption)) {
          onRemoteIndexUpdated?.call(msg.id);
          return;
        }
      }
    }
  }

  /// Connects (or reconnects) to the DC stored in [session].
  /// Automatically performs Diffie-Hellman auth key exchange if none exists yet.
  Future<TelegramSessionData> connect(TelegramSessionData session) async {
    await disconnect();
    _session = session;

    final rawSocket = await Socket.connect(
      session.dcIp,
      session.dcPort,
      timeout: const Duration(seconds: 20),
    );
    // Avoid Nagle delays on small pipelined MTProto RPCs (e.g. upload.getFile).
    try {
      rawSocket.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {}
    late final TelegramIoSocket ioSocket;
    ioSocket = TelegramIoSocket(
      rawSocket,
      onDisconnected: () {
        if (identical(_socket, ioSocket)) {
          _socket = null;
          _client = null;
        }
      },
    );
    _socket = ioSocket;

    try {
      final obfuscation = tg.Obfuscation.random(false, session.dcId);
      final idGenerator = tg.MessageIdGenerator();
      await ioSocket.send(obfuscation.preamble);

      tg.AuthorizationKey authKey;
      if (session.authKeyJson != null && session.authKeyJson!.isNotEmpty) {
        authKey = tg.AuthorizationKey.fromJson(
          jsonDecode(session.authKeyJson!) as Map<String, dynamic>,
        );
      } else {
        authKey = await tg.Client.authorize(ioSocket, obfuscation, idGenerator)
            .timeout(const Duration(seconds: 25));
      }

      final client = tg.Client(
        socket: ioSocket,
        obfuscation: obfuscation,
        authorizationKey: authKey,
        idGenerator: idGenerator,
      );

      final initResult = await client
          .initConnection<t.Config>(
            apiId: session.apiId,
            deviceModel: Platform.operatingSystem,
            systemVersion: Platform.operatingSystemVersion,
            appVersion: '0.1.0',
            systemLangCode: 'en',
            langPack: '',
            langCode: 'en',
            query: const t.HelpGetConfig(),
          )
          .timeout(const Duration(seconds: 25));

      if (initResult.error != null) {
        final err = initResult.error!;
        throw TelegramAuthException(
          'Failed to initialize Telegram connection: ${err.errorMessage}',
          code: err.errorCode,
          rawMessage: err.errorMessage,
        );
      }

      final config = initResult.result;
      if (config != null) {
        _dcOptions
          ..clear()
          ..addAll(config.dcOptions.whereType<t.DcOption>());
      }

      _client = client;
      _listenToRealtimeUpdates(client);
      final updated = session.copyWith(authKeyJson: authKey.toString());
      _session = updated;
      return updated;
    } catch (_) {
      if (identical(_socket, ioSocket)) {
        _socket = null;
        _client = null;
      }
      await ioSocket.close();
      rethrow;
    }
  }

  String _resolveDcIp(int dcId) {
    final match = _dcOptions.where(
      (dc) => dc.id == dcId && !dc.ipv6 && !dc.cdn && !dc.mediaOnly,
    );
    if (match.isNotEmpty) return match.first.ipAddress;
    return defaultDcIps[dcId] ?? defaultDcIps[2]!;
  }

  int _resolveDcPort(int dcId) {
    final match = _dcOptions.where(
      (dc) => dc.id == dcId && !dc.ipv6 && !dc.cdn && !dc.mediaOnly,
    );
    if (match.isNotEmpty) return match.first.port;
    return 443;
  }

  int? _extractMigrationDc(String errorMessage) {
    final regex = RegExp(r'(?:PHONE|NETWORK|USER|FILE)_MIGRATE_(\d+)');
    final match = regex.firstMatch(errorMessage);
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  int? _extractFloodWaitSeconds(String errorMessage) {
    final regex = RegExp(r'FLOOD_(?:PREMIUM_)?WAIT_(\d+)');
    final match = regex.firstMatch(errorMessage);
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  Future<t.Result<T>> _callWithRetry<T extends t.TlObject>(
    Future<t.Result<T>> Function(tg.Client client) action, {
    int maxRetries = 4,
    Duration timeout = const Duration(seconds: 25),
    void Function(int seconds)? onFloodWait,
  }) async {
    for (var attempt = 0; attempt <= maxRetries; attempt++) {
      final client = _client;
      if (client == null) {
        throw TelegramAuthException('Not connected to Telegram.');
      }
      t.Result<T> res;
      try {
        res = await action(client).timeout(timeout);
      } on TimeoutException {
        if (identical(client, _client)) {
          await disconnect();
        }
        throw TelegramAuthException(
          'Telegram request timed out. Please try again.',
        );
      }
      final err = res.error;
      if (err == null) return res;

      final waitSeconds = _extractFloodWaitSeconds(err.errorMessage);
      if (waitSeconds != null && attempt < maxRetries) {
        if (waitSeconds > 120) {
          throw TelegramAuthException(
            'Telegram rate limited for ${waitSeconds}s. Please try again later.',
            code: err.errorCode,
            rawMessage: err.errorMessage,
          );
        }
        onFloodWait?.call(waitSeconds);
        await Future<void>.delayed(Duration(seconds: waitSeconds + 1));
        continue;
      }
      return res;
    }
    throw TelegramAuthException('Exceeded retry attempts on Telegram API.');
  }

  final Map<String, String> _loginAuthKeyCache = {};
  Future<TelegramSessionData?>? _prewarmFuture;
  String? _prewarmKey;
  int _prewarmGeneration = 0;

  /// Picks a likely initial Telegram DC from the device timezone offset so
  /// prewarming usually lands on the user's home DC without a redirect.
  static int inferDcFromTimezone() {
    final offsetHours = DateTime.now().timeZoneOffset.inMinutes / 60.0;
    if (offsetHours >= 5.0 && offsetHours <= 12.0) return 5; // Asia / Oceania
    if (offsetHours <= -3.0 && offsetHours >= -10.0) return 1; // Americas
    return 2; // Europe / Africa / Middle East
  }

  /// Picks a likely initial Telegram DC from an international phone number.
  /// Telegram still redirects transparently via `PHONE_MIGRATE_X` if needed.
  static int inferDcForPhone(String phone, {int? fallbackDc}) {
    final digits = phone.replaceAll(RegExp(r'[^0-9]'), '');
    if (digits.isNotEmpty) {
      const asiaPrefixes = [
        '880', '886', '852', '853', '855', '856', '977', '976', '975', '960',
        '91', '60', '61', '62', '63', '64', '65', '66', '81', '82', '84', '86',
        '92', '94', '95',
      ];
      for (final prefix in asiaPrefixes) {
        if (digits.startsWith(prefix)) return 5;
      }
      if (digits.startsWith('1')) return 1;
    }
    return fallbackDc ?? inferDcFromTimezone();
  }

  /// Starts TCP + DH authorization in the background while the user is typing
  /// their phone number so tapping "Send Code" avoids waiting for the handshake.
  void prewarmForLogin({
    required int apiId,
    required String apiHash,
    int? dcId,
  }) {
    final targetDc = dcId ?? inferDcFromTimezone();
    final key = '$apiId:$apiHash:$targetDc';
    if (_client != null &&
        _session?.apiId == apiId &&
        _session?.apiHash == apiHash &&
        _session?.dcId == targetDc) {
      return;
    }
    if (_prewarmKey == key && _prewarmFuture != null) return;

    final cachedKey = _loginAuthKeyCache['$apiId:$targetDc'];
    final session = TelegramSessionData(
      apiId: apiId,
      apiHash: apiHash,
      dcId: targetDc,
      dcIp: _resolveDcIp(targetDc),
      dcPort: _resolveDcPort(targetDc),
      authKeyJson: cachedKey,
    );

    _prewarmKey = key;
    final gen = ++_prewarmGeneration;
    late final Future<TelegramSessionData?> future;
    future = _connectWithInitQuery<t.Config>(
      session: session,
      query: const t.HelpGetConfig(),
      abortIf: () => gen != _prewarmGeneration,
    ).then<TelegramSessionData?>((res) {
      if (gen != _prewarmGeneration) return null;
      final config = res.result.result;
      if (config != null) {
        _dcOptions
          ..clear()
          ..addAll(config.dcOptions.whereType<t.DcOption>());
      }
      return res.session;
    }).catchError((Object _) {
      return null;
    });
    future.whenComplete(() {
      if (identical(_prewarmFuture, future)) {
        _prewarmFuture = null;
        _prewarmKey = null;
      }
    });
    _prewarmFuture = future;
  }

  /// Connects (or reuses an existing live session) and executes [query]
  /// directly inside `initConnection` to save an extra round-trip.
  Future<({TelegramSessionData session, t.Result<T> result})>
      _connectWithInitQuery<T extends t.TlObject>({
    required TelegramSessionData session,
    required t.TlMethod query,
    bool Function()? abortIf,
  }) async {
    if (abortIf?.call() ?? false) {
      throw StateError('Connection attempt superseded.');
    }
    await disconnect();
    if (abortIf?.call() ?? false) {
      throw StateError('Connection attempt superseded.');
    }
    _session = session;

    final rawSocket = await Socket.connect(
      session.dcIp,
      session.dcPort,
      timeout: const Duration(seconds: 20),
    );
    if (abortIf?.call() ?? false) {
      rawSocket.destroy();
      throw StateError('Connection attempt superseded.');
    }
    try {
      rawSocket.setOption(SocketOption.tcpNoDelay, true);
    } catch (_) {}

    late final TelegramIoSocket ioSocket;
    ioSocket = TelegramIoSocket(
      rawSocket,
      onDisconnected: () {
        if (identical(_socket, ioSocket)) {
          _socket = null;
          _client = null;
        }
      },
    );
    _socket = ioSocket;

    try {
      final obfuscation = tg.Obfuscation.random(false, session.dcId);
      final idGenerator = tg.MessageIdGenerator();
      await ioSocket.send(obfuscation.preamble);

      final cacheKey = '${session.apiId}:${session.dcId}';
      final authKeyStr = session.authKeyJson ?? _loginAuthKeyCache[cacheKey];
      tg.AuthorizationKey authKey;
      if (authKeyStr != null && authKeyStr.isNotEmpty) {
        authKey = tg.AuthorizationKey.fromJson(
          jsonDecode(authKeyStr) as Map<String, dynamic>,
        );
      } else {
        authKey = await tg.Client.authorize(ioSocket, obfuscation, idGenerator)
            .timeout(const Duration(seconds: 25));
        _loginAuthKeyCache[cacheKey] = authKey.toString();
      }
      if (abortIf?.call() ?? false) {
        throw StateError('Connection attempt superseded.');
      }

      final client = tg.Client(
        socket: ioSocket,
        obfuscation: obfuscation,
        authorizationKey: authKey,
        idGenerator: idGenerator,
      );

      final initResult = await client
          .initConnection<T>(
            apiId: session.apiId,
            deviceModel: Platform.operatingSystem,
            systemVersion: Platform.operatingSystemVersion,
            appVersion: '0.1.0',
            systemLangCode: 'en',
            langPack: '',
            langCode: 'en',
            query: query,
          )
          .timeout(const Duration(seconds: 25));

      if (abortIf?.call() ?? false) {
        throw StateError('Connection attempt superseded.');
      }

      _client = client;
      _listenToRealtimeUpdates(client);
      final updated = session.copyWith(authKeyJson: authKey.toString());
      _session = updated;
      return (session: updated, result: initResult);
    } catch (_) {
      if (identical(_socket, ioSocket)) {
        _socket = null;
        _client = null;
      }
      await ioSocket.close();
      rethrow;
    }
  }

  /// Step 1 of Telegram login: sends an OTP code to [phoneNumber].
  /// Reuses a prewarmed DC connection when available and combines
  /// `initConnection` + `auth.sendCode` on fresh/migrated DCs to save RTTs.
  Future<TelegramSessionData> sendLoginCode({
    required TelegramSessionData session,
    required String phoneNumber,
  }) async {
    final normalizedPhone = phoneNumber.trim();
    final initialDc = inferDcForPhone(
      normalizedPhone,
      fallbackDc: session.dcId,
    );
    final prewarmKey = '${session.apiId}:${session.apiHash}:$initialDc';

    if (_prewarmFuture != null && _prewarmKey == prewarmKey) {
      await _prewarmFuture;
    } else {
      // Cancel any in-flight prewarm for a different DC so it cannot replace
      // the active login connection.
      _prewarmGeneration++;
      _prewarmFuture = null;
      _prewarmKey = null;
    }

    var activeSession = session.copyWith(
      dcId: initialDc,
      dcIp: _resolveDcIp(initialDc),
      dcPort: _resolveDcPort(initialDc),
      authKeyJson: _loginAuthKeyCache['${session.apiId}:$initialDc'] ??
          (initialDc == session.dcId ? session.authKeyJson : null),
    );

    final sendCodeQuery = t.AuthSendCode(
      phoneNumber: normalizedPhone,
      apiId: activeSession.apiId,
      apiHash: activeSession.apiHash,
      settings: const t.CodeSettings(
        allowFlashcall: false,
        currentNumber: false,
        allowAppHash: false,
        allowMissedCall: false,
        allowFirebase: false,
        unknownNumber: false,
      ),
    );

    for (var hop = 0; hop < 3; hop++) {
      t.Result<t.AuthSentCodeBase> res;
      final canReuse = _client != null &&
          _session?.apiId == activeSession.apiId &&
          _session?.apiHash == activeSession.apiHash &&
          _session?.dcId == activeSession.dcId;

      if (canReuse) {
        res = await _callWithRetry(
          (c) => c.auth.sendCode(
            phoneNumber: normalizedPhone,
            apiId: activeSession.apiId,
            apiHash: activeSession.apiHash,
            settings: sendCodeQuery.settings,
          ),
        );
      } else {
        final combined = await _connectWithInitQuery<t.AuthSentCodeBase>(
          session: activeSession,
          query: sendCodeQuery,
        );
        activeSession = combined.session;
        res = combined.result;
      }

      final err = res.error;
      if (err != null) {
        final targetDc = _extractMigrationDc(err.errorMessage);
        if (targetDc != null && targetDc != activeSession.dcId) {
          activeSession = activeSession.copyWith(
            dcId: targetDc,
            dcIp: _resolveDcIp(targetDc),
            dcPort: _resolveDcPort(targetDc),
            clearAuthKey: true,
          );
          continue;
        }
        throw TelegramAuthException(
          'Could not send login code: ${err.errorMessage}',
          code: err.errorCode,
          rawMessage: err.errorMessage,
        );
      }

      final result = res.result;
      if (result is t.AuthSentCode) {
        _pendingSentCode = result;
        _pendingPhone = normalizedPhone;
        _session = activeSession.copyWith(userPhone: normalizedPhone);
        return _session!;
      }

      throw TelegramAuthException(
        'Unexpected response from Telegram when sending code: ${result.runtimeType}',
      );
    }

    throw TelegramAuthException('Too many data center redirects during login.');
  }

  /// Step 2 of Telegram login: verifies [code].
  /// Throws [TelegramTwoFactorRequiredException] if 2FA cloud password is enabled.
  Future<TelegramSessionData> verifyLoginCode(String code) async {
    final sent = _pendingSentCode;
    final phone = _pendingPhone;
    final client = _client;
    if (sent == null || phone == null || client == null) {
      throw TelegramAuthException('Please request a login code first.');
    }

    final res = await client.auth.signIn(
      phoneNumber: phone,
      phoneCodeHash: sent.phoneCodeHash,
      phoneCode: code.trim(),
    );

    final err = res.error;
    if (err != null) {
      if (err.errorMessage.contains('SESSION_PASSWORD_NEEDED')) {
        final pwRes = await client.account.getPassword();
        if (pwRes.error != null || pwRes.result is! t.AccountPassword) {
          throw TelegramAuthException(
            '2FA is enabled, but failed to fetch password parameters.',
            code: pwRes.error?.errorCode,
            rawMessage: pwRes.error?.errorMessage,
          );
        }
        _pendingPassword = pwRes.result as t.AccountPassword;
        throw TelegramTwoFactorRequiredException(hint: _pendingPassword!.hint);
      }
      throw TelegramAuthException(
        'Sign-in failed: ${err.errorMessage}',
        code: err.errorCode,
        rawMessage: err.errorMessage,
      );
    }

    return _finalizeAuth(res.result, client: client, phone: phone);
  }

  /// Step 3 (optional) of Telegram login: verifies Telegram 2FA cloud password.
  Future<TelegramSessionData> verifyTwoFactorPassword(String password) async {
    final client = _client;
    final pwState = _pendingPassword;
    if (client == null || pwState == null) {
      throw TelegramAuthException('No 2FA verification in progress.');
    }

    final srp = await tg.check2FA(pwState, password);
    final res = await client.auth.checkPassword(password: srp);
    if (res.error != null) {
      throw TelegramAuthException(
        '2FA password rejected: ${res.error!.errorMessage}',
        code: res.error!.errorCode,
        rawMessage: res.error!.errorMessage,
      );
    }
    return _finalizeAuth(res.result, client: client, phone: _pendingPhone);
  }

  TelegramSessionData _finalizeAuth(
    t.AuthAuthorizationBase? auth, {
    required tg.Client client,
    String? phone,
  }) {
    final current = _session;
    if (current == null) {
      throw TelegramAuthException('Login session was cleared. Please try again.');
    }
    String? displayName;
    String? resolvedPhone = phone;

    if (auth is t.AuthAuthorization && auth.user is t.User) {
      final user = auth.user as t.User;
      final parts = [user.firstName, user.lastName]
          .whereType<String>()
          .where((s) => s.trim().isNotEmpty);
      displayName = parts.isEmpty ? user.username : parts.join(' ');
      resolvedPhone ??= user.phone;
    } else if (auth is t.AuthAuthorizationSignUpRequired) {
      throw TelegramAuthException(
        'This phone number is not registered on Telegram yet.',
      );
    }

    _pendingSentCode = null;
    _pendingPassword = null;

    final updated = current.copyWith(
      authKeyJson: client.authorizationKey.toString(),
      userDisplayName: displayName,
      userPhone: resolvedPhone,
    );
    _session = updated;
    return updated;
  }

  /// Lists channels where the signed-in user can store FerroGram files.
  Future<List<StorageChannel>> listChannels() async {
    final res = await _callWithRetry(
      (c) => c.messages.getDialogs(
        excludePinned: false,
        offsetDate: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        offsetId: 0,
        offsetPeer: const t.InputPeerEmpty(),
        limit: 100,
        hash: 0,
      ),
    );
    if (res.error != null) {
      throw TelegramAuthException(
        'Failed to load channels: ${res.error!.errorMessage}',
        code: res.error!.errorCode,
        rawMessage: res.error!.errorMessage,
      );
    }

    final result = res.result;
    List<t.ChatBase> chats = const [];
    if (result is t.MessagesDialogs) {
      chats = result.chats;
    } else if (result is t.MessagesDialogsSlice) {
      chats = result.chats;
    }

    final channels = <StorageChannel>[];
    for (final chat in chats) {
      if (chat is t.Channel && !chat.left && chat.accessHash != null) {
        channels.add(
          StorageChannel(
            id: chat.id,
            accessHash: chat.accessHash!,
            title: chat.title,
            username: chat.username,
            isBroadcast: chat.broadcast,
          ),
        );
      }
    }
    return channels;
  }

  static const String defaultStorageChannelTitle = 'FerroGramDrive';

  /// Finds the existing private `FerroGramDrive` channel, or creates it if missing.
  Future<StorageChannel> ensureDefaultStorageChannel() async {
    final channels = await listChannels();
    final targetLower = defaultStorageChannelTitle.toLowerCase();

    final matches = channels
        .where((c) => c.title.trim().toLowerCase() == targetLower)
        .toList();

    if (matches.isNotEmpty) {
      final privateMatch = matches.where((c) => c.isPrivate);
      return privateMatch.isNotEmpty ? privateMatch.first : matches.first;
    }

    return createPrivateStorageChannel(title: defaultStorageChannelTitle);
  }

  /// Creates a new private broadcast channel dedicated to FerroGram storage.
  Future<StorageChannel> createPrivateStorageChannel({
    String title = defaultStorageChannelTitle,
    String about = 'Private cloud storage channel managed by FerroGram.',
  }) async {
    final res = await _callWithRetry(
      (c) => c.channels.createChannel(
        broadcast: true,
        megagroup: false,
        forImport: false,
        forum: false,
        title: title,
        about: about,
      ),
    );
    if (res.error != null) {
      throw TelegramAuthException(
        'Failed to create storage channel: ${res.error!.errorMessage}',
        code: res.error!.errorCode,
        rawMessage: res.error!.errorMessage,
      );
    }

    final updates = res.result;
    List<t.ChatBase> chats = const [];
    if (updates is t.Updates) {
      chats = updates.chats;
    } else if (updates is t.UpdatesCombined) {
      chats = updates.chats;
    }

    for (final chat in chats) {
      if (chat is t.Channel && chat.accessHash != null) {
        return StorageChannel(
          id: chat.id,
          accessHash: chat.accessHash!,
          title: chat.title,
          username: chat.username,
          isBroadcast: chat.broadcast,
        );
      }
    }
    throw TelegramAuthException('Channel was created, but no channel handle returned.');
  }

  Future<void> logOut() async {
    final client = _client;
    if (client != null) {
      try {
        await client.auth.logOut().timeout(const Duration(seconds: 5));
      } catch (_) {
        // Proceed with local disconnect even if remote logout fails.
      }
    }
    await disconnect();
    _session = null;
  }

  t.InputPeerChannel _peerFor(StorageChannel channel) => t.InputPeerChannel(
        channelId: channel.id,
        accessHash: channel.accessHash,
      );

  t.InputChannel _inputChannelFor(StorageChannel channel) => t.InputChannel(
        channelId: channel.id,
        accessHash: channel.accessHash,
      );

  int _randomId() {
    // 63-bit positive integer safe on Dart 64-bit VM.
    final high = _random.nextInt(0x7FFFFFFF);
    final low = _random.nextInt(0xFFFFFFFF);
    return (high << 32) | low;
  }

  /// Uploads raw bytes as a single Telegram document into [channel].
  /// Automatically uses `saveBigFilePart` when payload exceeds 10 MB.
  Future<TelegramUploadedChunk> uploadBytesToChannel({
    required StorageChannel channel,
    required Uint8List data,
    required String fileName,
    String mimeType = 'application/octet-stream',
    String caption = '',
    bool pin = false,
    void Function(int sent, int total)? onProgress,
    void Function(int seconds)? onFloodWait,
    Future<void> Function()? checkpoint,
  }) async {
    final totalBytes = data.length;
    final isBig = totalBytes > bigFileThreshold;

    // For non-big files (<= 10 MB), overlap MD5 hashing with part uploads.
    final md5Future = isBig ? null : CryptoService.md5HexAsync(data);
    md5Future?.ignore();

    return _uploadPartStream(
      channel: channel,
      totalBytes: totalBytes,
      isBig: isBig,
      fileName: fileName,
      mimeType: mimeType,
      caption: caption,
      pin: pin,
      md5Future: md5Future,
      readPart: (start, end) async => totalBytes == 0
          ? Uint8List(0)
          : Uint8List.sublistView(data, start, end),
      onProgress: onProgress,
      onFloodWait: onFloodWait,
      checkpoint: checkpoint,
    );
  }

  /// Streams byte range `[offset, offset + length)` directly from [raf] into
  /// [channel] in 512 KB parts without loading the entire chunk into RAM.
  Future<TelegramUploadedChunk> uploadFileSliceToChannel({
    required StorageChannel channel,
    required RandomAccessFile raf,
    required int offset,
    required int length,
    required String fileName,
    String mimeType = 'application/octet-stream',
    String caption = '',
    bool pin = false,
    void Function(int sent, int total)? onProgress,
    void Function(int seconds)? onFloodWait,
    Future<void> Function()? checkpoint,
  }) async {
    if (length <= bigFileThreshold) {
      await raf.setPosition(offset);
      final data = length == 0 ? Uint8List(0) : await raf.read(length);
      return uploadBytesToChannel(
        channel: channel,
        data: data,
        fileName: fileName,
        mimeType: mimeType,
        caption: caption,
        pin: pin,
        onProgress: onProgress,
        onFloodWait: onFloodWait,
        checkpoint: checkpoint,
      );
    }

    // Serialize RandomAccessFile seek+read across pipelined workers.
    Future<void> readLock = Future.value();
    Future<Uint8List> readSlice(int start, int end) {
      final completer = Completer<Uint8List>();
      final next = readLock.then((_) async {
        try {
          final expected = end - start;
          await raf.setPosition(offset + start);
          final bytes = await raf.read(expected);
          if (bytes.length != expected) {
            throw TelegramAuthException(
              'File changed or was truncated while uploading.',
            );
          }
          completer.complete(bytes);
        } catch (e, st) {
          completer.completeError(e, st);
        }
      });
      readLock = next.catchError((Object _) {});
      return completer.future;
    }

    return _uploadPartStream(
      channel: channel,
      totalBytes: length,
      isBig: true,
      fileName: fileName,
      mimeType: mimeType,
      caption: caption,
      pin: pin,
      md5Future: null,
      readPart: readSlice,
      onProgress: onProgress,
      onFloodWait: onFloodWait,
      checkpoint: checkpoint,
    );
  }

  Future<TelegramUploadedChunk> _uploadPartStream({
    required StorageChannel channel,
    required int totalBytes,
    required bool isBig,
    required String fileName,
    required String mimeType,
    required String caption,
    required bool pin,
    required Future<String>? md5Future,
    required Future<Uint8List> Function(int start, int end) readPart,
    void Function(int sent, int total)? onProgress,
    void Function(int seconds)? onFloodWait,
    Future<void> Function()? checkpoint,
  }) async {
    final fileId = _randomId();
    final rawTotalParts = totalBytes == 0 ? 1 : (totalBytes / partSize).ceil();
    if (rawTotalParts > 4000) {
      throw TelegramAuthException(
        'Chunk exceeds Telegram limit (4000 parts / ~2 GB per document).',
      );
    }
    final totalParts = rawTotalParts;

    var sentBytes = 0;
    var nextPart = 0;
    Object? firstError;
    StackTrace? firstStackTrace;

    final workerCount = min(uploadPartConcurrency, totalParts);
    Future<void> runUploadWorker() async {
      while (firstError == null) {
        final part = nextPart++;
        if (part >= totalParts) return;

        try {
          await checkpoint?.call();
          if (firstError != null) return;

          await _acquireUploadPartSlot();
          try {
            if (firstError != null) return;

            final start = part * partSize;
            final end = min(start + partSize, totalBytes);
            final chunk = await readPart(start, end);
            if (firstError != null) return;

            final res = await _callWithRetry(
              (c) => isBig
                  ? c.upload.saveBigFilePart(
                      fileId: fileId,
                      filePart: part,
                      fileTotalParts: totalParts,
                      bytes: chunk,
                    )
                  : c.upload.saveFilePart(
                      fileId: fileId,
                      filePart: part,
                      bytes: chunk,
                    ),
              onFloodWait: onFloodWait,
            );

            if (res.error != null) {
              throw TelegramAuthException(
                'Upload failed on part ${part + 1}/$totalParts: ${res.error!.errorMessage}',
                code: res.error!.errorCode,
                rawMessage: res.error!.errorMessage,
              );
            }
            if (res.result?.value != true) {
              throw TelegramAuthException(
                'Telegram rejected upload part ${part + 1}/$totalParts.',
              );
            }

            sentBytes += chunk.length;
            if (firstError == null) {
              onProgress?.call(sentBytes, totalBytes);
            }
          } finally {
            _releaseUploadPartSlot();
          }
        } catch (error, stackTrace) {
          if (firstError == null) {
            firstError = error;
            firstStackTrace = stackTrace;
          }
          return;
        }
      }
    }

    await Future.wait(
      List.generate(workerCount, (_) => runUploadWorker(), growable: false),
    );
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStackTrace!);
    }

    await checkpoint?.call();

    final t.InputFileBase inputFile = isBig
        ? t.InputFileBig(id: fileId, parts: totalParts, name: fileName)
        : t.InputFile(
            id: fileId,
            parts: totalParts,
            name: fileName,
            md5Checksum: await md5Future!,
          );

    final mediaRes = await _callWithRetry(
      (c) => c.messages.sendMedia(
        silent: true,
        background: false,
        clearDraft: false,
        noforwards: false,
        updateStickersetsOrder: false,
        invertMedia: false,
        allowPaidFloodskip: false,
        peer: _peerFor(channel),
        media: t.InputMediaUploadedDocument(
          nosoundVideo: false,
          forceFile: true,
          spoiler: false,
          file: inputFile,
          mimeType: mimeType,
          attributes: [t.DocumentAttributeFilename(fileName: fileName)],
        ),
        message: caption,
        randomId: _randomId(),
      ),
      onFloodWait: onFloodWait,
    );

    if (mediaRes.error != null) {
      throw TelegramAuthException(
        'Failed to commit uploaded file: ${mediaRes.error!.errorMessage}',
        code: mediaRes.error!.errorCode,
        rawMessage: mediaRes.error!.errorMessage,
      );
    }

    final messageId = _extractMessageId(mediaRes.result);
    if (messageId == null) {
      throw TelegramAuthException(
        'File uploaded, but Telegram did not return a message ID.',
      );
    }

    if (pin) {
      final pinRes = await _callWithRetry(
        (c) => c.messages.updatePinnedMessage(
          silent: true,
          unpin: false,
          pmOneside: false,
          peer: _peerFor(channel),
          id: messageId,
        ),
        onFloodWait: onFloodWait,
      );
      if (pinRes.error != null) {
        throw TelegramAuthException(
          'Uploaded file, but failed to pin message: ${pinRes.error!.errorMessage}',
          code: pinRes.error!.errorCode,
          rawMessage: pinRes.error!.errorMessage,
        );
      }
    }

    return TelegramUploadedChunk(messageId: messageId, size: totalBytes);
  }

  int? _extractMessageId(t.UpdatesBase? updates) {
    if (updates == null) return null;
    if (updates is t.UpdateShortSentMessage) {
      return updates.id;
    }
    List<t.UpdateBase> list = const [];
    if (updates is t.Updates) {
      list = updates.updates;
    } else if (updates is t.UpdatesCombined) {
      list = updates.updates;
    }
    for (final u in list) {
      if (u is t.UpdateMessageID) return u.id;
      if (u is t.UpdateNewChannelMessage && u.message is t.Message) {
        return (u.message as t.Message).id;
      }
      if (u is t.UpdateNewMessage && u.message is t.Message) {
        return (u.message as t.Message).id;
      }
    }
    return null;
  }

  /// Downloads the document attached to [messageId] in [channel].
  Future<Uint8List> downloadMessageDocument({
    required StorageChannel channel,
    required int messageId,
    void Function(int received, int total)? onProgress,
    void Function(int seconds)? onFloodWait,
    Future<void> Function()? checkpoint,
  }) async {
    final msgRes = await _callWithRetry(
      (c) => c.channels.getMessages(
        channel: _inputChannelFor(channel),
        id: [t.InputMessageID(id: messageId)],
      ),
      onFloodWait: onFloodWait,
    );
    if (msgRes.error != null) {
      throw TelegramAuthException(
        'Failed to fetch file metadata: ${msgRes.error!.errorMessage}',
        code: msgRes.error!.errorCode,
        rawMessage: msgRes.error!.errorMessage,
      );
    }

    t.Document? doc;
    final payload = msgRes.result;
    List<t.MessageBase> messages = const [];
    if (payload is t.MessagesChannelMessages) {
      messages = payload.messages;
    } else if (payload is t.MessagesMessages) {
      messages = payload.messages;
    } else if (payload is t.MessagesMessagesSlice) {
      messages = payload.messages;
    }

    for (final m in messages) {
      if (m is t.Message &&
          m.id == messageId &&
          m.media is t.MessageMediaDocument) {
        final media = m.media as t.MessageMediaDocument;
        if (media.document is t.Document) {
          doc = media.document as t.Document;
          break;
        }
      }
    }

    if (doc == null) {
      throw TelegramAuthException(
        'Message #$messageId does not contain a downloadable document.',
      );
    }

    final location = t.InputDocumentFileLocation(
      id: doc.id,
      accessHash: doc.accessHash,
      fileReference: doc.fileReference,
      thumbSize: '',
    );

    final total = doc.size;
    if (total <= 0) return Uint8List(0);

    final totalParts = (total / downloadPartSize).ceil();
    final parts = List<Uint8List?>.filled(totalParts, null);
    var receivedBytes = 0;
    var nextPart = 0;
    Object? firstError;
    StackTrace? firstStackTrace;

    final workerCount = min(downloadPartConcurrency, totalParts);
    Future<void> runDownloadWorker() async {
      while (firstError == null) {
        final part = nextPart++;
        if (part >= totalParts) return;

        final start = part * downloadPartSize;
        final partEnd = min(start + downloadPartSize, total);
        final expectedLen = partEnd - start;

        try {
          await checkpoint?.call();
          if (firstError != null) return;

          await _acquireDownloadPartSlot();
          try {
            if (firstError != null) return;

            var activeLocation = location;
            final firstLimit =
                expectedLen <= partSize ? partSize : downloadPartSize;
            var firstRes = await _callWithRetry(
              (c) => c.upload.getFile(
                precise: true,
                cdnSupported: false,
                location: activeLocation,
                offset: start,
                limit: firstLimit,
              ),
              onFloodWait: onFloodWait,
            );

            if (firstRes.error != null &&
                firstRes.error!.errorMessage.contains('FILE_REFERENCE')) {
              final refreshed = await _resolveDocument(
                channel: channel,
                messageId: messageId,
                forceRefresh: true,
              );
              activeLocation = t.InputDocumentFileLocation(
                id: refreshed.id,
                accessHash: refreshed.accessHash,
                fileReference: refreshed.fileReference,
                thumbSize: '',
              );
              firstRes = await _callWithRetry(
                (c) => c.upload.getFile(
                  precise: true,
                  cdnSupported: false,
                  location: activeLocation,
                  offset: start,
                  limit: firstLimit,
                ),
                onFloodWait: onFloodWait,
              );
            }

            if (firstRes.error != null) {
              final err = firstRes.error!;
              throw TelegramAuthException(
                'Download failed at byte $start: ${err.errorMessage}',
                code: err.errorCode,
                rawMessage: err.errorMessage,
              );
            }

            final firstFile = firstRes.result;
            if (firstFile is! t.UploadFile) {
              throw TelegramAuthException(
                'Unexpected download response type: ${firstFile.runtimeType}',
              );
            }

            final firstBytes = firstFile.bytes;
            receivedBytes += firstBytes.length;
            if (firstError == null && firstBytes.isNotEmpty) {
              onProgress?.call(min(receivedBytes, total), total);
            }

            if (firstBytes.length >= expectedLen || firstBytes.isEmpty) {
              parts[part] = firstBytes;
            } else {
              // Handle rare short responses by reading the remainder of this
              // 1 MB slot with 4096-byte-aligned offsets inside the 1 MB window.
              final partBuilder = BytesBuilder(copy: false)..add(firstBytes);
              var partOffset = start + firstBytes.length;
              while (partOffset < partEnd) {
                await checkpoint?.call();
                if (firstError != null) return;

                final alignedOffset = (partOffset ~/ 4096) * 4096;
                final skip = partOffset - alignedOffset;
                final windowRemain = downloadPartSize - (alignedOffset % downloadPartSize);
                final safeLimit = min(partSize, (windowRemain ~/ 4096) * 4096);
                final requestLimit = safeLimit < 4096 ? 4096 : safeLimit;

                final res = await _callWithRetry(
                  (c) => c.upload.getFile(
                    precise: true,
                    cdnSupported: false,
                    location: activeLocation,
                    offset: alignedOffset,
                    limit: requestLimit,
                  ),
                  onFloodWait: onFloodWait,
                );

                if (res.error != null) {
                  final err = res.error!;
                  throw TelegramAuthException(
                    'Download failed at byte $alignedOffset: ${err.errorMessage}',
                    code: err.errorCode,
                    rawMessage: err.errorMessage,
                  );
                }

                final file = res.result;
                if (file is! t.UploadFile) {
                  throw TelegramAuthException(
                    'Unexpected download response type: ${file.runtimeType}',
                  );
                }
                if (file.bytes.length <= skip) break;
                final usableEnd = min(file.bytes.length, skip + (partEnd - partOffset));
                final slice = skip == 0 && usableEnd == file.bytes.length
                    ? file.bytes
                    : Uint8List.sublistView(file.bytes, skip, usableEnd);
                if (slice.isEmpty) break;

                partBuilder.add(slice);
                partOffset += slice.length;
                receivedBytes += slice.length;
                if (firstError == null) {
                  onProgress?.call(min(receivedBytes, total), total);
                }
              }
              parts[part] = partBuilder.toBytes();
            }
          } finally {
            _releaseDownloadPartSlot();
          }
        } catch (error, stackTrace) {
          if (firstError == null) {
            firstError = error;
            firstStackTrace = stackTrace;
          }
          return;
        }
      }
    }

    await Future.wait(
      List.generate(workerCount, (_) => runDownloadWorker(), growable: false),
    );
    if (firstError != null) {
      Error.throwWithStackTrace(firstError!, firstStackTrace!);
    }

    final builder = BytesBuilder(copy: false);
    for (var i = 0; i < totalParts; i++) {
      final chunk = parts[i];
      if (chunk != null && chunk.isNotEmpty) {
        builder.add(chunk);
      }
    }
    return builder.toBytes();
  }

  /// Fetches Telegram's server-generated thumbnail for a document (if any),
  /// avoiding downloading the full video or large image file.
  Future<Uint8List?> downloadDocumentThumbnail({
    required StorageChannel channel,
    required int messageId,
  }) async {
    final msgRes = await _callWithRetry(
      (c) => c.channels.getMessages(
        channel: _inputChannelFor(channel),
        id: [t.InputMessageID(id: messageId)],
      ),
    );
    if (msgRes.error != null) return null;

    t.Document? doc;
    final payload = msgRes.result;
    List<t.MessageBase> messages = const [];
    if (payload is t.MessagesChannelMessages) {
      messages = payload.messages;
    } else if (payload is t.MessagesMessages) {
      messages = payload.messages;
    } else if (payload is t.MessagesMessagesSlice) {
      messages = payload.messages;
    }

    for (final m in messages) {
      if (m is t.Message &&
          m.id == messageId &&
          m.media is t.MessageMediaDocument) {
        final media = m.media as t.MessageMediaDocument;
        if (media.document is t.Document) {
          doc = media.document as t.Document;
          break;
        }
      }
    }

    final thumbs = doc?.thumbs;
    if (doc == null || thumbs == null || thumbs.isEmpty) return null;

    String? bestType;
    int bestWidth = 0;
    for (final thumb in thumbs) {
      if (thumb is t.PhotoSize) {
        if (bestType == null || (thumb.w >= 120 && (bestWidth < 120 || thumb.w < bestWidth))) {
          bestType = thumb.type;
          bestWidth = thumb.w;
        }
      } else if (thumb is t.PhotoSizeProgressive) {
        if (bestType == null || (thumb.w >= 120 && (bestWidth < 120 || thumb.w < bestWidth))) {
          bestType = thumb.type;
          bestWidth = thumb.w;
        }
      }
    }
    if (bestType == null) return null;

    final location = t.InputDocumentFileLocation(
      id: doc.id,
      accessHash: doc.accessHash,
      fileReference: doc.fileReference,
      thumbSize: bestType,
    );

    final res = await _callWithRetry(
      (c) => c.upload.getFile(
        precise: true,
        cdnSupported: false,
        location: location,
        offset: 0,
        limit: partSize,
      ),
    );
    if (res.error != null || res.result is! t.UploadFile) return null;
    final bytes = (res.result as t.UploadFile).bytes;
    return bytes.isEmpty ? null : bytes;
  }

  final Map<String, t.Document> _documentCache = {};
  final Map<String, Future<t.Document>> _documentInFlight = {};

  /// Fetches and caches the [t.Document] handle for [messageId] in [channel].
  /// Deduplicates concurrent lookups for the same message so parallel block
  /// requests share a single `channels.getMessages` round-trip.
  Future<t.Document> _resolveDocument({
    required StorageChannel channel,
    required int messageId,
    bool forceRefresh = false,
  }) {
    final key = '${channel.id}:$messageId';
    if (!forceRefresh) {
      final cached = _documentCache[key];
      if (cached != null) return Future.value(cached);
      final existing = _documentInFlight[key];
      if (existing != null) return existing;
    }

    late final Future<t.Document> future;
    future = _fetchDocument(channel: channel, messageId: messageId, key: key);
    if (!forceRefresh) {
      _documentInFlight[key] = future;
      future.whenComplete(() {
        if (identical(_documentInFlight[key], future)) {
          _documentInFlight.remove(key);
        }
      });
    }
    return future;
  }

  Future<t.Document> _fetchDocument({
    required StorageChannel channel,
    required int messageId,
    required String key,
  }) async {
    final msgRes = await _callWithRetry(
      (c) => c.channels.getMessages(
        channel: _inputChannelFor(channel),
        id: [t.InputMessageID(id: messageId)],
      ),
    );
    if (msgRes.error != null) {
      throw TelegramAuthException(
        'Failed to fetch file metadata: ${msgRes.error!.errorMessage}',
        code: msgRes.error!.errorCode,
        rawMessage: msgRes.error!.errorMessage,
      );
    }

    t.Document? doc;
    final payload = msgRes.result;
    List<t.MessageBase> messages = const [];
    if (payload is t.MessagesChannelMessages) {
      messages = payload.messages;
    } else if (payload is t.MessagesMessages) {
      messages = payload.messages;
    } else if (payload is t.MessagesMessagesSlice) {
      messages = payload.messages;
    }

    for (final m in messages) {
      if (m is t.Message &&
          m.id == messageId &&
          m.media is t.MessageMediaDocument) {
        final media = m.media as t.MessageMediaDocument;
        if (media.document is t.Document) {
          doc = media.document as t.Document;
          break;
        }
      }
    }

    if (doc == null) {
      throw TelegramAuthException(
        'Message #$messageId does not contain a downloadable document.',
      );
    }
    if (_documentCache.length >= 256) {
      _documentCache.remove(_documentCache.keys.first);
    }
    _documentCache[key] = doc;
    return doc;
  }

  /// Downloads a single 512 KB-aligned block [blockIndex] from [messageId].
  /// Used by the local HTTP Range-streaming server for instant video playback
  /// and seeking without downloading multi-GB files upfront.
  Future<Uint8List> downloadDocumentBlock({
    required StorageChannel channel,
    required int messageId,
    required int blockIndex,
  }) async {
    if (blockIndex < 0) return Uint8List(0);
    final offset = blockIndex * partSize;
    for (var attempt = 0; attempt < 2; attempt++) {
      if (attempt > 0) {
        _documentCache.remove('${channel.id}:$messageId');
      }
      final doc = await _resolveDocument(
        channel: channel,
        messageId: messageId,
        forceRefresh: attempt > 0,
      );
      if (offset >= doc.size) return Uint8List(0);

      final location = t.InputDocumentFileLocation(
        id: doc.id,
        accessHash: doc.accessHash,
        fileReference: doc.fileReference,
        thumbSize: '',
      );

      final res = await _callWithRetry(
        (c) => c.upload.getFile(
          precise: true,
          cdnSupported: false,
          location: location,
          offset: offset,
          limit: partSize,
        ),
        maxRetries: 2,
        timeout: const Duration(seconds: 15),
      );

      final err = res.error;
      if (err != null) {
        if (attempt == 0 && err.errorMessage.contains('FILE_REFERENCE')) {
          continue;
        }
        throw TelegramAuthException(
          'Stream read failed at byte $offset: ${err.errorMessage}',
          code: err.errorCode,
          rawMessage: err.errorMessage,
        );
      }

      final file = res.result;
      if (file is! t.UploadFile) {
        throw TelegramAuthException(
          'Unexpected stream response type: ${file.runtimeType}',
        );
      }
      return file.bytes;
    }
    throw TelegramAuthException('Could not read block $blockIndex.');
  }

  Future<void> deleteChannelMessages({
    required StorageChannel channel,
    required List<int> messageIds,
  }) async {
    if (messageIds.isEmpty) return;

    // Telegram limits channels.deleteMessages to 100 IDs per request.
    const batchSize = 100;
    final uniqueIds = messageIds.toSet().toList();
    for (var i = 0; i < uniqueIds.length; i += batchSize) {
      final end = min(i + batchSize, uniqueIds.length);
      final batch = uniqueIds.sublist(i, end);
      final res = await _callWithRetry(
        (c) => c.channels.deleteMessages(
          channel: _inputChannelFor(channel),
          id: batch,
        ),
      );
      if (res.error != null) {
        throw TelegramAuthException(
          'Failed to delete Telegram messages: ${res.error!.errorMessage}',
          code: res.error!.errorCode,
          rawMessage: res.error!.errorMessage,
        );
      }
      for (final id in batch) {
        _documentCache.remove('${channel.id}:$id');
      }
    }
  }

  /// Pushes the entire FerroGram metadata index as a pinned JSON document
  /// (encrypted with AES-256-GCM if [passphrase] is supplied).
  Future<int> pushIndexSnapshot({
    required StorageChannel channel,
    required List<DriveItem> items,
    String? passphrase,
    int? previousIndexMessageId,
  }) async {
    final payload = jsonEncode({
      'schema': 1,
      'updatedAt': DateTime.now().toUtc().toIso8601String(),
      'encrypted': passphrase != null && passphrase.isNotEmpty,
      'items': items.map((e) => e.toJson()).toList(),
    });

    var bytes = Uint8List.fromList(utf8.encode(payload));
    if (passphrase != null && passphrase.isNotEmpty) {
      bytes = await _crypto.encrypt(bytes, passphrase);
    }

    final uploaded = await uploadBytesToChannel(
      channel: channel,
      data: bytes,
      fileName: indexFileName,
      mimeType: passphrase != null && passphrase.isNotEmpty
          ? 'application/octet-stream'
          : 'application/json',
      caption: indexMagicCaption,
      pin: true,
    );

    if (previousIndexMessageId != null &&
        previousIndexMessageId != uploaded.messageId) {
      try {
        await deleteChannelMessages(
          channel: channel,
          messageIds: [previousIndexMessageId],
        );
      } catch (_) {
        // Non-fatal: new pinned index is already safely committed.
      }
    }

    return uploaded.messageId;
  }

  /// Finds the message ID of the latest pinned FerroGram index snapshot
  /// without downloading the snapshot file itself.
  Future<int?> findLatestIndexMessageId({
    required StorageChannel channel,
  }) async {
    final res = await _callWithRetry(
      (c) => c.messages.search(
        peer: _peerFor(channel),
        q: '',
        filter: const t.InputMessagesFilterPinned(),
        minDate: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        maxDate: DateTime.fromMillisecondsSinceEpoch(0, isUtc: true),
        offsetId: 0,
        addOffset: 0,
        limit: 50,
        maxId: 0,
        minId: 0,
        hash: 0,
      ),
    );

    if (res.error != null) {
      throw TelegramAuthException(
        'Failed to search pinned index: ${res.error!.errorMessage}',
        code: res.error!.errorCode,
        rawMessage: res.error!.errorMessage,
      );
    }

    List<t.MessageBase> messages = const [];
    final data = res.result;
    if (data is t.MessagesChannelMessages) {
      messages = data.messages;
    } else if (data is t.MessagesMessages) {
      messages = data.messages;
    } else if (data is t.MessagesMessagesSlice) {
      messages = data.messages;
    }

    int? latestId;
    for (final m in messages) {
      if (m is t.Message &&
          m.message.startsWith(indexMagicCaption) &&
          m.media is t.MessageMediaDocument) {
        if (latestId == null || m.id > latestId) {
          latestId = m.id;
        }
      }
    }
    return latestId;
  }

  /// Finds and downloads the latest pinned FerroGram index snapshot from [channel].
  /// If [knownMessageId] vanished concurrently (replaced by another device),
  /// re-queries the latest pinned snapshot ID once and retries.
  Future<({List<DriveItem> items, int messageId})?> pullLatestIndexSnapshot({
    required StorageChannel channel,
    String? passphrase,
    int? knownMessageId,
  }) async {
    var messageId =
        knownMessageId ?? await findLatestIndexMessageId(channel: channel);
    if (messageId == null) return null;

    Uint8List bytes;
    try {
      bytes = await downloadMessageDocument(
        channel: channel,
        messageId: messageId,
      );
    } on TelegramAuthException catch (e) {
      final vanished = knownMessageId != null &&
          (e.message.contains('does not contain a downloadable document') ||
              (e.rawMessage?.contains('MESSAGE_ID_INVALID') ?? false));
      if (!vanished) rethrow;
      final freshId = await findLatestIndexMessageId(channel: channel);
      if (freshId == null || freshId == messageId) return null;
      messageId = freshId;
      bytes = await downloadMessageDocument(
        channel: channel,
        messageId: messageId,
      );
    }

    if (_crypto.isEncryptedBlob(bytes)) {
      if (passphrase == null || passphrase.isEmpty) {
        throw TelegramAuthException(
          'Your synced index is encrypted. Set your encryption passphrase in Settings first.',
        );
      }
      bytes = await _crypto.decrypt(bytes, passphrase);
    }

    final decoded = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final rawItems = (decoded['items'] as List<dynamic>? ?? const []);
    final items = rawItems
        .map((e) => DriveItem.fromJson(e as Map<String, dynamic>))
        .toList();

    return (items: items, messageId: messageId);
  }
}
