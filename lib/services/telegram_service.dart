import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:tdlib/td_lifecycle.dart';
import 'package:tdlib/tdlib.dart' as td;

import '../models/drive_item.dart';
import '../models/telegram_session.dart';
import 'crypto_service.dart';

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

/// Native C++ TDLib client service powered by `tdlib` (`libtdjson` v1.8.72).
///
/// Runs all MTProto encryption (hardware-accelerated OpenSSL/BoringSSL AES),
/// multi-connection DC pooling, resumable chunked uploads/downloads, and
/// partial byte-range streaming entirely on TDLib's native background threads
/// — keeping Flutter's UI isolate completely free of crypto and network work.
class TelegramService {
  TelegramService({CryptoService? cryptoService})
      : _crypto = cryptoService ?? CryptoService();

  /// Kept for compatibility with legacy callers and `OnboardingScreen`.
  static const Map<int, String> defaultDcIps = {
    1: '149.154.175.53',
    2: '149.154.167.50',
    3: '149.154.175.100',
    4: '149.154.167.91',
    5: '91.108.56.130',
  };

  /// Block size used by `MediaStreamServer` for ranged video streaming (512 KB).
  static const int partSize = 512 * 1024;
  static const int _streamReadAheadBlocks = 4; // 2 MB read-ahead per TDLib call
  static const int _maxBlockSyncAttempts = 3;

  /// Kept for compatibility with existing chunk sizing logic.
  static const int bigFileThreshold = 10 * 1024 * 1024;

  /// Logical chunk size for unencrypted uploads (100 MB).
  /// Kept for multi-chunk files exceeding [singleDocumentMaxSize].
  static const int defaultChunkSize = 100 * 1024 * 1024;

  /// Max size for a single unencrypted document uploaded natively via TDLib
  /// (~1.9 GiB, safely under Telegram Free's 2,000 MB per-document limit).
  static const int singleDocumentMaxSize = 1950 * 1024 * 1024;

  /// Logical chunk size for encrypted uploads (32 MB).
  static const int encryptedChunkSize = 32 * 1024 * 1024;

  /// Marker stored in `TelegramSessionData.authKeyJson` for TDLib-backed sessions.
  static const String tdlibSessionMarker = 'tdlib';

  static const String indexMagicCaption = '[FERROGRAM_INDEX_V1]';
  static const String indexFileName = 'ferrogram_index_v1.json';

  /// Supergroup/channel chat ID offset used by TDLib.
  static const int _supergroupChatIdOffset = 1000000000000;

  static td.Tdlib? _sharedTdlib;
  static Future<td.Tdlib>? _tdlibInitFuture;
  static TdLifecycle? _sharedLifecycle;
  static AppLifecycleListener? _sharedExitListener;

  final CryptoService _crypto;
  final Random _random = Random.secure();

  td.TdClient? _client;
  StreamSubscription<td.AuthorizationState>? _authSub;
  StreamSubscription<td.Update>? _updateSub;
  TelegramSessionData? _session;
  td.AuthorizationState? _authState;
  String? _pendingPhone;
  String? _passwordHint;

  Completer<td.AuthorizationState>? _authWaiter;
  final Map<int, Completer<td.Message>> _pendingSends = {};
  final Map<int, List<void Function(td.File file)>> _fileListeners = {};
  final Map<String, ({int fileId, int size})> _fileCache = {};
  final Map<String, Future<({int fileId, int size})>> _fileInFlight = {};
  final Map<int, Future<void>> _fileDownloadLocks = {};
  final Set<int> _loadedChatIds = {};
  bool _parametersSent = false;
  int _tempFileCounter = 0;

  /// Invoked when Telegram pushes a new/pinned FerroGram index update in real time.
  void Function(int? hintMessageId)? onRemoteIndexUpdated;

  bool get isConnected =>
      _client != null && _authState is td.AuthorizationStateReady;

  TelegramSessionData? get currentSession => _session;

  static bool isLegacyMtprotoSession(TelegramSessionData? session) {
    final auth = session?.authKeyJson;
    if (auth == null || auth.isEmpty) return false;
    return auth != tdlibSessionMarker;
  }

  static int inferDcFromTimezone() {
    final offsetHours = DateTime.now().timeZoneOffset.inMinutes / 60.0;
    if (offsetHours >= 5.0 && offsetHours <= 12.0) return 5;
    if (offsetHours <= -3.0 && offsetHours >= -10.0) return 1;
    return 2;
  }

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

  /// No-op with TDLib (kept for API compatibility with `OnboardingScreen`).
  void prewarmForLogin({
    required int apiId,
    required String apiHash,
    int? dcId,
  }) {}

  Future<td.Tdlib> _ensureTdlibStarted() {
    final existing = _sharedTdlib;
    if (existing != null) return Future.value(existing);
    final inFlight = _tdlibInitFuture;
    if (inFlight != null) return inFlight;

    final future = () async {
      final runtime = await td.Tdlib.start();
      try {
        runtime.execute(
          const td.SetLogVerbosityLevel(newVerbosityLevel: 1),
        );
      } catch (_) {}
      // Disable TdLifecycle's built-in closeOnExit because TdFfiTransport.close()
      // blocks waiting for the idle receive isolate's td_receive(1.0) timeout
      // (~1s lag on Linux/macOS/Windows close button). Instead, flush every
      // active TDLib client cleanly here and exit immediately once closed.
      _sharedLifecycle ??= TdLifecycle(runtime, closeOnExit: false);
      _sharedExitListener ??= AppLifecycleListener(
        onExitRequested: () async {
          try {
            final clients = runtime.clients.toList();
            if (clients.isNotEmpty) {
              await Future.wait(clients.map((c) => c.close()))
                  .timeout(const Duration(milliseconds: 500));
            }
          } catch (_) {}
          return AppExitResponse.exit;
        },
      );
      _sharedTdlib = runtime;
      return runtime;
    }();
    _tdlibInitFuture = future.catchError((Object e) {
      _tdlibInitFuture = null;
      throw e;
    });
    return future;
  }

  Future<td.TdClient> _ensureClientInitialized(
    TelegramSessionData session,
  ) async {
    final existing = _client;
    if (existing != null &&
        _session?.apiId == session.apiId &&
        _session?.apiHash == session.apiHash &&
        _authState != null &&
        _authState is! td.AuthorizationStateClosed &&
        _authState is! td.AuthorizationStateClosing) {
      if (_authState is td.AuthorizationStateWaitTdlibParameters &&
          !_parametersSent) {
        await _sendParameters(existing, session);
      }
      return existing;
    }

    await disconnect();
    _session = session;
    _parametersSent = false;

    final runtime = await _ensureTdlibStarted();
    final client = runtime.createClient();
    _client = client;

    final readyCompleter = Completer<td.AuthorizationState>();
    _authWaiter = readyCompleter;

    _authSub = client.authorizationStates.listen(
      (state) {
        if (!identical(_client, client)) return;
        _authState = state;
        if (state is td.AuthorizationStateWaitTdlibParameters &&
            !_parametersSent) {
          unawaited(_sendParameters(client, session));
          return;
        }
        if (state is td.AuthorizationStateWaitPassword) {
          _passwordHint = state.passwordHint.isEmpty ? null : state.passwordHint;
        }
        final waiter = _authWaiter;
        if (waiter != null &&
            !waiter.isCompleted &&
            (state is td.AuthorizationStateWaitPhoneNumber ||
                state is td.AuthorizationStateWaitCode ||
                state is td.AuthorizationStateWaitPassword ||
                state is td.AuthorizationStateReady ||
                state is td.AuthorizationStateClosed)) {
          waiter.complete(state);
        }
      },
      onError: (_) {},
    );

    _updateSub = client.updates.listen(
      _handleUpdate,
      onError: (_) {},
    );

    // Kick off client state delivery by sending a benign request if needed.
    final state = await readyCompleter.future.timeout(
      const Duration(seconds: 25),
      onTimeout: () => throw TelegramAuthException(
        'Timed out initializing Telegram native engine (TDLib).',
      ),
    );
    _authState = state;
    return client;
  }

  Future<void> _sendParameters(
    td.TdClient client,
    TelegramSessionData session,
  ) async {
    _parametersSent = true;
    try {
      final supportDir = await getApplicationSupportDirectory();
      final dbDir = Directory(p.join(supportDir.path, 'tdlib'));
      final filesDir = Directory(p.join(supportDir.path, 'tdlib_files'));
      await dbDir.create(recursive: true);
      await filesDir.create(recursive: true);

      await client.api.setTdlibParameters(
        databaseDirectory: dbDir.path,
        filesDirectory: filesDir.path,
        databaseEncryptionKey: '',
        useFileDatabase: true,
        useChatInfoDatabase: true,
        useMessageDatabase: true,
        useSecretChats: false,
        apiId: session.apiId,
        apiHash: session.apiHash,
        systemLanguageCode: 'en',
        deviceModel: Platform.operatingSystem,
        systemVersion: Platform.operatingSystemVersion,
        applicationVersion: '1.0.0',
      );
    } on td.TdException catch (e) {
      _parametersSent = false;
      final waiter = _authWaiter;
      if (waiter != null && !waiter.isCompleted) {
        waiter.completeError(
          TelegramAuthException(
            'TDLib initialization failed: ${e.message}',
            code: e.code,
            rawMessage: e.message,
          ),
        );
      }
    } catch (e) {
      _parametersSent = false;
      final waiter = _authWaiter;
      if (waiter != null && !waiter.isCompleted) {
        waiter.completeError(
          TelegramAuthException('TDLib initialization failed: $e'),
        );
      }
    }
  }

  Future<td.AuthorizationState> _waitForNextAuthState({
    Duration timeout = const Duration(seconds: 25),
  }) {
    final waiter = Completer<td.AuthorizationState>();
    _authWaiter = waiter;
    return waiter.future.timeout(
      timeout,
      onTimeout: () => throw TelegramAuthException(
        'Telegram request timed out. Please try again.',
      ),
    );
  }

  void _handleUpdate(td.Update update) {
    if (update is td.UpdateFile) {
      final listeners = _fileListeners[update.file.id];
      if (listeners != null && listeners.isNotEmpty) {
        for (final cb in List<void Function(td.File)>.from(listeners)) {
          try {
            cb(update.file);
          } catch (_) {}
        }
      }
      return;
    }

    if (update is td.UpdateMessageSendSucceeded) {
      final completer = _pendingSends.remove(update.oldMessageId);
      if (completer != null && !completer.isCompleted) {
        completer.complete(update.message);
      }
      return;
    }

    if (update is td.UpdateMessageSendFailed) {
      final completer = _pendingSends.remove(update.oldMessageId);
      if (completer != null && !completer.isCompleted) {
        completer.completeError(
          TelegramAuthException(
            'Upload failed: ${update.error.message}',
            code: update.error.code,
            rawMessage: update.error.message,
          ),
        );
      }
      return;
    }

    // Real-time index update detection.
    final channel = _session?.channel;
    if (channel == null) return;
    final targetChatId = _chatIdFor(channel);

    if (update is td.UpdateNewMessage && update.message.chatId == targetChatId) {
      final content = update.message.content;
      if (content is td.MessageDocument &&
          content.caption.text.startsWith(indexMagicCaption)) {
        onRemoteIndexUpdated?.call(_toServerMessageId(update.message.id));
      }
    } else if (update is td.UpdateMessageIsPinned &&
        update.chatId == targetChatId &&
        update.isPinned) {
      onRemoteIndexUpdated?.call(_toServerMessageId(update.messageId));
    }
  }

  Future<void> disconnect() async {
    final authSub = _authSub;
    _authSub = null;
    final updateSub = _updateSub;
    _updateSub = null;
    final client = _client;
    _client = null;
    _authState = null;
    _parametersSent = false;

    final waiter = _authWaiter;
    _authWaiter = null;
    if (waiter != null && !waiter.isCompleted) {
      waiter.completeError(TelegramAuthException('Disconnected from Telegram.'));
    }
    for (final entry in _pendingSends.entries) {
      if (!entry.value.isCompleted) {
        entry.value.completeError(
          TelegramAuthException('Disconnected from Telegram.'),
        );
      }
    }
    _pendingSends.clear();
    _fileListeners.clear();
    _loadedChatIds.clear();

    if (authSub != null) unawaited(authSub.cancel().catchError((Object _) {}));
    if (updateSub != null) {
      unawaited(updateSub.cancel().catchError((Object _) {}));
    }
    if (client != null) {
      try {
        await client.api.close().timeout(const Duration(seconds: 3));
      } catch (_) {}
    }
  }

  td.TdClient _requireReadyClient() {
    final client = _client;
    if (client == null || _authState is! td.AuthorizationStateReady) {
      throw TelegramAuthException('Not connected to Telegram.');
    }
    return client;
  }

  int _chatIdFor(StorageChannel channel) =>
      channel.id < 0 ? channel.id : -(_supergroupChatIdOffset + channel.id);

  /// Ensures TDLib has loaded [channel] into its local chat registry so
  /// `getMessage`, `searchChatMessages`, and `deleteMessages` don't return 404
  /// on a freshly restored session.
  Future<int> _ensureChatLoaded(
    td.TdClient client,
    StorageChannel channel,
  ) async {
    final chatId = _chatIdFor(channel);
    if (_loadedChatIds.contains(chatId)) return chatId;

    try {
      if (channel.id > 0) {
        final chat = await client.api.createSupergroupChat(
          supergroupId: channel.id,
          force: false,
        );
        _loadedChatIds.add(chat.id);
        return chat.id;
      }
      final chat = await client.api.getChat(chatId: chatId);
      _loadedChatIds.add(chat.id);
      return chat.id;
    } on td.TdException {
      try {
        final chat = await client.api.getChat(chatId: chatId);
        _loadedChatIds.add(chat.id);
        return chat.id;
      } catch (_) {
        return chatId;
      }
    } catch (_) {
      return chatId;
    }
  }

  /// Extracts the primary downloadable TDLib file metadata from any supported
  /// media message content type.
  @visibleForTesting
  static ({int fileId, int size})? extractFileFromContent(
    td.MessageContent content,
  ) {
    td.File? file;
    if (content is td.MessageDocument) {
      file = content.document.document;
    } else if (content is td.MessageVideo) {
      file = content.video.video;
    } else if (content is td.MessagePhoto) {
      final sizes = content.photo.sizes;
      if (sizes.isNotEmpty) {
        td.PhotoSize best = sizes.last;
        var bestSize = best.photo.size > 0
            ? best.photo.size
            : best.photo.expectedSize;
        for (final s in sizes) {
          final sz = s.photo.size > 0 ? s.photo.size : s.photo.expectedSize;
          if (sz > bestSize) {
            best = s;
            bestSize = sz;
          }
        }
        file = best.photo;
      }
    } else if (content is td.MessageAudio) {
      file = content.audio.audio;
    } else if (content is td.MessageAnimation) {
      file = content.animation.animation;
    } else if (content is td.MessageVoiceNote) {
      file = content.voiceNote.voice;
    } else if (content is td.MessageVideoNote) {
      file = content.videoNote.video;
    }

    if (file == null) return null;
    final size = file.size > 0 ? file.size : file.expectedSize;
    return (fileId: file.id, size: size);
  }

  int? _extractThumbnailFileId(td.MessageContent content) {
    if (content is td.MessageDocument) {
      return content.document.thumbnail?.file.id;
    } else if (content is td.MessageVideo) {
      return content.video.thumbnail?.file.id;
    } else if (content is td.MessageAudio) {
      return content.audio.albumCoverThumbnail?.file.id;
    } else if (content is td.MessageAnimation) {
      return content.animation.thumbnail?.file.id;
    } else if (content is td.MessageVideoNote) {
      return content.videoNote.thumbnail?.file.id;
    } else if (content is td.MessagePhoto) {
      final sizes = content.photo.sizes;
      if (sizes.isNotEmpty) return sizes.first.photo.id;
    }
    return null;
  }

  @visibleForTesting
  static int tdMessageIdFromServerId(int serverMessageId) =>
      serverMessageId << 20;

  int _toServerMessageId(int tdMessageId) =>
      tdMessageId >= (1 << 20) ? (tdMessageId >> 20) : tdMessageId;

  /// Connects (or restores an existing TDLib session) using [session].
  Future<TelegramSessionData> connect(TelegramSessionData session) async {
    if (isLegacyMtprotoSession(session)) {
      throw TelegramAuthException(
        'FerroGram upgraded to the native TDLib engine. Please sign in once again to migrate (your files in Telegram are safe).',
      );
    }

    final client = await _ensureClientInitialized(session);
    final state = _authState;
    if (state is! td.AuthorizationStateReady) {
      throw TelegramAuthException(
        'Telegram session expired or signed out. Please sign in again.',
      );
    }

    final me = await _fetchUserInfo(client);
    final updated = session.copyWith(
      authKeyJson: tdlibSessionMarker,
      userDisplayName: me.displayName ?? session.userDisplayName,
      userPhone: me.phone ?? session.userPhone,
    );
    _session = updated;
    if (updated.channel != null) {
      unawaited(_ensureChatLoaded(client, updated.channel!));
    }
    return updated;
  }

  /// Step 1 of Telegram login: sends an OTP code to [phoneNumber].
  Future<TelegramSessionData> sendLoginCode({
    required TelegramSessionData session,
    required String phoneNumber,
  }) async {
    final normalizedPhone = phoneNumber.trim();
    _pendingPhone = normalizedPhone;
    final cleanSession = session.copyWith(clearAuthKey: true);
    final client = await _ensureClientInitialized(cleanSession);

    if (_authState is td.AuthorizationStateReady) {
      final me = await _fetchUserInfo(client);
      final updated = cleanSession.copyWith(
        authKeyJson: tdlibSessionMarker,
        userDisplayName: me.displayName,
        userPhone: me.phone ?? normalizedPhone,
      );
      _session = updated;
      return updated;
    }

    final nextStateFuture = _waitForNextAuthState();
    try {
      await client.api.setAuthenticationPhoneNumber(
        phoneNumber: normalizedPhone,
      );
    } on td.TdException catch (e) {
      _authWaiter = null;
      throw TelegramAuthException(
        'Failed to send login code: ${e.message}',
        code: e.code,
        rawMessage: e.message,
      );
    }

    final nextState = await nextStateFuture;
    if (nextState is td.AuthorizationStateReady) {
      final me = await _fetchUserInfo(client);
      final updated = cleanSession.copyWith(
        authKeyJson: tdlibSessionMarker,
        userDisplayName: me.displayName,
        userPhone: me.phone ?? normalizedPhone,
      );
      _session = updated;
      return updated;
    }

    _session = cleanSession;
    return cleanSession;
  }

  /// Step 2 of Telegram login: verifies OTP [code].
  Future<TelegramSessionData> verifyLoginCode(String code) async {
    final client = _client;
    if (client == null) {
      throw TelegramAuthException('Login session expired. Start again.');
    }

    final nextStateFuture = _waitForNextAuthState();
    try {
      await client.api.checkAuthenticationCode(code: code.trim());
    } on td.TdException catch (e) {
      _authWaiter = null;
      throw TelegramAuthException(
        'Invalid code: ${e.message}',
        code: e.code,
        rawMessage: e.message,
      );
    }

    final nextState = await nextStateFuture;
    if (nextState is td.AuthorizationStateWaitPassword) {
      throw TelegramTwoFactorRequiredException(
        hint: nextState.passwordHint.isEmpty ? null : nextState.passwordHint,
      );
    }
    if (nextState is! td.AuthorizationStateReady) {
      throw TelegramAuthException(
        'Unexpected login state: ${nextState.getConstructor()}',
      );
    }

    return _finalizeAuth(client, phone: _pendingPhone);
  }

  /// Step 3 (optional) of Telegram login: verifies Telegram 2FA cloud password.
  Future<TelegramSessionData> verifyTwoFactorPassword(String password) async {
    final client = _client;
    if (client == null) {
      throw TelegramAuthException('No 2FA verification in progress.');
    }

    final nextStateFuture = _waitForNextAuthState();
    try {
      await client.api.checkAuthenticationPassword(password: password);
    } on td.TdException catch (e) {
      _authWaiter = null;
      throw TelegramAuthException(
        '2FA password rejected: ${e.message}',
        code: e.code,
        rawMessage: e.message,
      );
    }

    final nextState = await nextStateFuture;
    if (nextState is! td.AuthorizationStateReady) {
      throw TelegramAuthException(
        '2FA verification did not complete (${_passwordHint ?? nextState.getConstructor()}).',
      );
    }

    return _finalizeAuth(client, phone: _pendingPhone);
  }

  Future<({String? displayName, String? phone})> _fetchUserInfo(
    td.TdClient client,
  ) async {
    try {
      final me = await client.api.getMe();
      final parts = [me.firstName, me.lastName]
          .where((s) => s.trim().isNotEmpty)
          .toList();
      final displayName = parts.isEmpty
          ? (me.usernames?.editableUsername.isNotEmpty == true
              ? me.usernames!.editableUsername
              : null)
          : parts.join(' ');
      final phone = me.phoneNumber.isEmpty ? null : me.phoneNumber;
      return (displayName: displayName, phone: phone);
    } catch (_) {
      return (displayName: null, phone: null);
    }
  }

  Future<TelegramSessionData> _finalizeAuth(
    td.TdClient client, {
    String? phone,
  }) async {
    final current = _session;
    if (current == null) {
      throw TelegramAuthException('Login session was cleared. Please try again.');
    }
    final me = await _fetchUserInfo(client);
    _pendingPhone = null;
    _passwordHint = null;

    final updated = current.copyWith(
      authKeyJson: tdlibSessionMarker,
      userDisplayName: me.displayName,
      userPhone: me.phone ?? phone,
    );
    _session = updated;
    return updated;
  }

  Future<void> _loadAllChatsInList(
    td.TdClient client,
    td.ChatList chatList,
  ) async {
    // TDLib loads chats incrementally; loop until it returns 404 (end of list).
    for (var i = 0; i < 20; i++) {
      try {
        await client.api.loadChats(
          chatList: chatList,
          limit: 100,
        );
      } on td.TdException catch (e) {
        if (e.code == 404) return;
        throw TelegramAuthException(
          'Failed to load channels: ${e.message}',
          code: e.code,
          rawMessage: e.message,
        );
      }
    }
  }

  Future<List<StorageChannel>> listChannels() async {
    final client = _requireReadyClient();
    await _loadAllChatsInList(client, const td.ChatListMain());
    // Also check Archive so an archived FerroGramDrive channel is never missed.
    try {
      await _loadAllChatsInList(client, const td.ChatListArchive());
    } catch (_) {}

    final mainChats = await client.api.getChats(
      chatList: const td.ChatListMain(),
      limit: 500,
    );
    final archiveChats = await client.api
        .getChats(
          chatList: const td.ChatListArchive(),
          limit: 200,
        )
        .catchError((Object _) => const td.Chats(totalCount: 0, chatIds: []));

    final allChatIds = <int>{...mainChats.chatIds, ...archiveChats.chatIds};
    final channels = <StorageChannel>[];
    for (final chatId in allChatIds) {
      try {
        final chat = await client.api.getChat(chatId: chatId);
        final type = chat.type;
        if (type is! td.ChatTypeSupergroup || !type.isChannel) continue;

        final sg = await client.api.getSupergroup(supergroupId: type.supergroupId);
        final status = sg.status;
        final canPost = status is td.ChatMemberStatusCreator ||
            (status is td.ChatMemberStatusAdministrator &&
                status.rights.canPostMessages);
        if (!canPost) continue;

        _loadedChatIds.add(chat.id);
        final username = sg.usernames?.editableUsername;
        channels.add(
          StorageChannel(
            id: type.supergroupId,
            accessHash: 0,
            title: chat.title,
            username: (username != null && username.isNotEmpty) ? username : null,
            isBroadcast: true,
          ),
        );
      } catch (_) {}
    }
    return channels;
  }

  /// Automatically locates the user's private `FerroGramDrive` channel, or
  /// creates it if it does not exist yet.
  Future<StorageChannel> ensureDefaultStorageChannel() async {
    const defaultTitle = 'FerroGramDrive';
    final channels = await listChannels();
    final matches = channels
        .where((ch) => ch.title.trim().toLowerCase() == defaultTitle.toLowerCase())
        .toList();
    if (matches.length == 1) return matches.first;
    if (matches.length > 1) {
      final preferredId = _session?.channel?.id;
      if (preferredId != null) {
        for (final ch in matches) {
          if (ch.id == preferredId) return ch;
        }
      }
      // Prefer a matching channel that already holds a pinned FerroGram index.
      for (final ch in matches) {
        try {
          if (await findLatestIndexMessageId(channel: ch) != null) {
            return ch;
          }
        } catch (_) {}
      }
      return matches.first;
    }
    return createStorageChannel(
      title: defaultTitle,
      about: 'Private cloud storage managed by FerroGram.',
    );
  }

  Future<StorageChannel> createStorageChannel({
    required String title,
    String about = 'Personal cloud storage powered by FerroGram.',
  }) async {
    final client = _requireReadyClient();
    final td.Chat chat;
    try {
      chat = await client.api.createNewSupergroupChat(
        title: title.trim(),
        isChannel: true,
        description: about,
      );
    } on td.TdException catch (e) {
      throw TelegramAuthException(
        'Failed to create storage channel: ${e.message}',
        code: e.code,
        rawMessage: e.message,
      );
    }
    final type = chat.type;
    if (type is! td.ChatTypeSupergroup) {
      throw TelegramAuthException(
        'Channel was created, but unexpected chat type returned.',
      );
    }
    return StorageChannel(
      id: type.supergroupId,
      accessHash: 0,
      title: chat.title,
      isBroadcast: true,
    );
  }

  Future<void> logOut() async {
    final client = _client;
    if (client != null) {
      try {
        await client.api.logOut().timeout(const Duration(seconds: 6));
      } catch (_) {}
    }
    await disconnect();
    _fileCache.clear();
    _fileInFlight.clear();
    _session = null;
  }

  Future<File> _createTempFile(String suffix) async {
    final tempDir = await getTemporaryDirectory();
    final stagingDir = Directory(p.join(tempDir.path, 'ferrogram_tdlib_staging'));
    await stagingDir.create(recursive: true);
    final safeSuffix = suffix.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final id = '${DateTime.now().microsecondsSinceEpoch}_${_tempFileCounter++}_${_random.nextInt(99999)}';
    return File(p.join(stagingDir.path, '${id}_$safeSuffix'));
  }

  void _addFileListener(int fileId, void Function(td.File) cb) {
    _fileListeners.putIfAbsent(fileId, () => []).add(cb);
  }

  void _removeFileListener(int fileId, void Function(td.File) cb) {
    final list = _fileListeners[fileId];
    if (list == null) return;
    list.remove(cb);
    if (list.isEmpty) _fileListeners.remove(fileId);
  }

  /// Uploads a local file path directly via TDLib's native C++ engine with
  /// zero Dart heap buffering and automatic multi-connection parallelism.
  Future<TelegramUploadedChunk> uploadFilePathToChannel({
    required StorageChannel channel,
    required String filePath,
    required String fileName,
    String caption = '',
    bool pin = false,
    String? thumbnailPath,
    int thumbnailWidth = 0,
    int thumbnailHeight = 0,
    void Function(int sent, int total)? onProgress,
    void Function(int seconds)? onFloodWait,
    Future<void> Function()? checkpoint,
  }) async {
    final client = _requireReadyClient();
    final chatId = await _ensureChatLoaded(client, channel);
    final fileSize = await File(filePath).length();

    await checkpoint?.call();

    final td.InputThumbnail? inputThumb =
        (thumbnailPath != null && thumbnailPath.isNotEmpty)
            ? td.InputThumbnail(
                thumbnail: td.InputFileLocal(path: thumbnailPath),
                width: thumbnailWidth,
                height: thumbnailHeight,
              )
            : null;

    final td.Message pendingMsg;
    try {
      pendingMsg = await client.api.sendMessage(
        chatId: chatId,
        options: const td.MessageSendOptions(
          disableNotification: true,
          paidMessageStarCount: 0,
          sendingId: 0,
        ),
        inputMessageContent: td.InputMessageDocument(
          document: td.InputDocument(
            document: td.InputFileLocal(path: filePath),
            thumbnail: inputThumb,
            disableContentTypeDetection: true,
          ),
          caption: caption.isEmpty ? null : td.FormattedText(text: caption),
        ),
      );
    } on td.TdException catch (e) {
      throw TelegramAuthException(
        'Failed to start upload for $fileName: ${e.message}',
        code: e.code,
        rawMessage: e.message,
      );
    }

    final oldMsgId = pendingMsg.id;
    int? fileId;
    final content = pendingMsg.content;
    if (content is td.MessageDocument) {
      fileId = content.document.document.id;
    }

    final sendCompleter = Completer<td.Message>();
    _pendingSends[oldMsgId] = sendCompleter;

    void onFileUpdate(td.File f) {
      final total = f.size > 0 ? f.size : (f.expectedSize > 0 ? f.expectedSize : fileSize);
      final uploaded = f.remote.uploadedSize;
      onProgress?.call(min(uploaded, total), total);
    }

    if (fileId != null) {
      _addFileListener(fileId, onFileUpdate);
    }

    // Check pause/cancel periodically while TDLib uploads natively in C++.
    Timer? cancelPoller;
    if (checkpoint != null) {
      var polling = false;
      cancelPoller = Timer.periodic(const Duration(milliseconds: 250), (_) async {
        if (polling || sendCompleter.isCompleted) return;
        polling = true;
        try {
          await checkpoint();
        } catch (err, st) {
          if (!sendCompleter.isCompleted) {
            sendCompleter.completeError(err, st);
          }
          unawaited(
            client.api
                .deleteMessages(
                  chatId: chatId,
                  messageIds: [oldMsgId],
                  revoke: true,
                )
                .catchError((Object _) => const td.Ok()),
          );
        } finally {
          polling = false;
        }
      });
    }

    try {
      final committed = await sendCompleter.future;
      onProgress?.call(fileSize, fileSize);

      if (pin) {
        try {
          await client.api.pinChatMessage(
            chatId: chatId,
            messageId: committed.id,
            disableNotification: true,
          );
        } on td.TdException catch (e) {
          throw TelegramAuthException(
            'Uploaded file, but failed to pin message: ${e.message}',
            code: e.code,
            rawMessage: e.message,
          );
        }
      }

      return TelegramUploadedChunk(
        messageId: _toServerMessageId(committed.id),
        size: fileSize,
      );
    } finally {
      cancelPoller?.cancel();
      _pendingSends.remove(oldMsgId);
      if (fileId != null) {
        _removeFileListener(fileId, onFileUpdate);
      }
    }
  }

  /// Uploads raw bytes as a single Telegram document into [channel] by staging
  /// to a temporary file and handing off to TDLib's native C++ uploader.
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
    final staged = await _createTempFile(fileName);
    try {
      await staged.writeAsBytes(data, flush: true);
      return await uploadFilePathToChannel(
        channel: channel,
        filePath: staged.path,
        fileName: fileName,
        caption: caption,
        pin: pin,
        onProgress: onProgress,
        onFloodWait: onFloodWait,
        checkpoint: checkpoint,
      );
    } finally {
      try {
        if (await staged.exists()) await staged.delete();
      } catch (_) {}
    }
  }

  /// Uploads a byte range `[offset, offset + length)` from [raf] (or directly
  /// from [sourcePath] when uploading the entire file with zero copy!).
  Future<TelegramUploadedChunk> uploadFileSliceToChannel({
    required StorageChannel channel,
    required RandomAccessFile raf,
    required int offset,
    required int length,
    required String fileName,
    String? sourcePath,
    String mimeType = 'application/octet-stream',
    String caption = '',
    bool pin = false,
    void Function(int sent, int total)? onProgress,
    void Function(int seconds)? onFloodWait,
    Future<void> Function()? checkpoint,
  }) async {
    if (sourcePath != null && offset == 0) {
      final totalLen = await File(sourcePath).length();
      if (totalLen == length) {
        return uploadFilePathToChannel(
          channel: channel,
          filePath: sourcePath,
          fileName: fileName,
          caption: caption,
          pin: pin,
          onProgress: onProgress,
          onFloodWait: onFloodWait,
          checkpoint: checkpoint,
        );
      }
    }

    final staged = await _createTempFile(fileName);
    final sink = staged.openWrite();
    try {
      await raf.setPosition(offset);
      var remaining = length;
      const copyChunk = 1024 * 1024;
      while (remaining > 0) {
        await checkpoint?.call();
        final toRead = min(copyChunk, remaining);
        final bytes = await raf.read(toRead);
        if (bytes.length != toRead) {
          throw TelegramAuthException(
            'File changed or was truncated while uploading.',
          );
        }
        sink.add(bytes);
        remaining -= bytes.length;
      }
      await sink.flush();
      await sink.close();

      return await uploadFilePathToChannel(
        channel: channel,
        filePath: staged.path,
        fileName: fileName,
        caption: caption,
        pin: pin,
        onProgress: onProgress,
        onFloodWait: onFloodWait,
        checkpoint: checkpoint,
      );
    } catch (_) {
      try {
        await sink.close();
      } catch (_) {}
      rethrow;
    } finally {
      try {
        if (await staged.exists()) await staged.delete();
      } catch (_) {}
    }
  }

  Future<({int fileId, int size})> _resolveFileForMessage({
    required StorageChannel channel,
    required int messageId,
    bool forceRefresh = false,
  }) {
    final key = '${channel.id}:$messageId';
    if (!forceRefresh) {
      final cached = _fileCache[key];
      if (cached != null) return Future.value(cached);
      final existing = _fileInFlight[key];
      if (existing != null) return existing;
    }

    late final Future<({int fileId, int size})> future;
    future = () async {
      final client = _requireReadyClient();
      final chatId = await _ensureChatLoaded(client, channel);
      final tdMsgId = tdMessageIdFromServerId(messageId);
      final td.Message msg;
      try {
        msg = await client.api.getMessage(
          chatId: chatId,
          messageId: tdMsgId,
        );
      } on td.TdException catch (e) {
        throw TelegramAuthException(
          'Failed to fetch file metadata for message #$messageId (chat $chatId): ${e.message}',
          code: e.code,
          rawMessage: e.message,
        );
      }
      final content = msg.content;
      final resolved = extractFileFromContent(content);
      if (resolved == null) {
        throw TelegramAuthException(
          'Message #$messageId does not contain a downloadable document (chat $chatId, type: ${content.getConstructor()}).',
        );
      }
      if (_fileCache.length >= 256) {
        _fileCache.remove(_fileCache.keys.first);
      }
      _fileCache[key] = resolved;
      return resolved;
    }();

    if (!forceRefresh) {
      _fileInFlight[key] = future;
      future.whenComplete(() {
        if (identical(_fileInFlight[key], future)) {
          _fileInFlight.remove(key);
        }
      });
    }
    return future;
  }

  /// Downloads the document attached to [messageId] in [channel] natively via
  /// TDLib and returns the local path on disk (zero Dart heap copy).
  Future<String> downloadMessageDocumentToLocalPath({
    required StorageChannel channel,
    required int messageId,
    void Function(int received, int total)? onProgress,
    void Function(int seconds)? onFloodWait,
    Future<void> Function()? checkpoint,
  }) async {
    final client = _requireReadyClient();
    final info = await _resolveFileForMessage(
      channel: channel,
      messageId: messageId,
    );
    final fileId = info.fileId;
    final expectedSize = info.size;

    final completer = Completer<String>();

    void onFileUpdate(td.File f) {
      final total = f.size > 0 ? f.size : (f.expectedSize > 0 ? f.expectedSize : expectedSize);
      onProgress?.call(min(f.local.downloadedSize, total), total);
      if (f.local.isDownloadingCompleted && f.local.path.isNotEmpty) {
        if (!completer.isCompleted) {
          completer.complete(f.local.path);
        }
      }
    }

    _addFileListener(fileId, onFileUpdate);

    Timer? cancelPoller;
    if (checkpoint != null) {
      var polling = false;
      cancelPoller = Timer.periodic(const Duration(milliseconds: 250), (_) async {
        if (polling || completer.isCompleted) return;
        polling = true;
        try {
          await checkpoint();
        } catch (err, st) {
          if (!completer.isCompleted) {
            completer.completeError(err, st);
          }
          unawaited(
            client.api
                .cancelDownloadFile(fileId: fileId)
                .catchError((Object _) => const td.Ok()),
          );
        } finally {
          polling = false;
        }
      });
    }

    try {
      await checkpoint?.call();
      final initial = await client.api.downloadFile(
        fileId: fileId,
        priority: 32,
        offset: 0,
        limit: 0,
        synchronous: false,
      );
      if (initial.local.isDownloadingCompleted && initial.local.path.isNotEmpty) {
        onProgress?.call(expectedSize, expectedSize);
        return initial.local.path;
      }
      return await completer.future;
    } on td.TdException catch (e) {
      throw TelegramAuthException(
        'Download failed: ${e.message}',
        code: e.code,
        rawMessage: e.message,
      );
    } finally {
      cancelPoller?.cancel();
      _removeFileListener(fileId, onFileUpdate);
    }
  }

  /// Downloads the document attached to [messageId] in [channel] and returns bytes.
  Future<Uint8List> downloadMessageDocument({
    required StorageChannel channel,
    required int messageId,
    void Function(int received, int total)? onProgress,
    void Function(int seconds)? onFloodWait,
    Future<void> Function()? checkpoint,
  }) async {
    final localPath = await downloadMessageDocumentToLocalPath(
      channel: channel,
      messageId: messageId,
      onProgress: onProgress,
      onFloodWait: onFloodWait,
      checkpoint: checkpoint,
    );
    return File(localPath).readAsBytes();
  }

  Future<T> _runWithFileLock<T>(int fileId, Future<T> Function() action) async {
    final previous = _fileDownloadLocks[fileId];
    final completer = Completer<void>();
    final current = completer.future;
    _fileDownloadLocks[fileId] = current;
    if (previous != null) {
      try {
        await previous;
      } catch (_) {}
    }
    try {
      return await action();
    } finally {
      if (identical(_fileDownloadLocks[fileId], current)) {
        _fileDownloadLocks.remove(fileId);
      }
      completer.complete();
    }
  }

  /// Downloads a single 512 KB-aligned block [blockIndex] from [messageId] via
  /// TDLib's native partial file downloader (for instant video streaming/seeking).
  ///
  /// Serializes downloads per `fileId` because TDLib maintains only one active
  /// `(offset, limit)` download window per file; concurrent range calls cancel
  /// each other and can expose sparse zero-filled gaps before completion.
  Future<Uint8List> downloadDocumentBlock({
    required StorageChannel channel,
    required int messageId,
    required int blockIndex,
  }) async {
    if (blockIndex < 0) return Uint8List(0);
    final client = _requireReadyClient();
    final info = await _resolveFileForMessage(
      channel: channel,
      messageId: messageId,
    );
    final offset = blockIndex * partSize;
    if (info.size > 0 && offset >= info.size) return Uint8List(0);

    return _runWithFileLock(info.fileId, () async {
      final expectedBytes =
          info.size > 0 ? min(partSize, info.size - offset) : partSize;
      // Read ahead a few blocks so sequential playback doesn't stop/start
      // TDLib's native downloader on every 512 KB boundary.
      final readAheadLimit = info.size > 0
          ? min(_streamReadAheadBlocks * partSize, info.size - offset)
          : partSize;

      Future<Uint8List?> readIfAvailable(
        String path,
        int availablePrefix,
        int requiredBytes,
      ) async {
        if (path.isEmpty || requiredBytes <= 0) return null;
        if (availablePrefix < requiredBytes) return null;
        final file = File(path);
        if (!await file.exists()) return null;
        final raf = await file.open(mode: FileMode.read);
        try {
          final actualLen = await raf.length();
          if (offset + requiredBytes > actualLen) return null;
          final toRead = min(partSize, actualLen - offset);
          if (toRead < requiredBytes) return null;
          await raf.setPosition(offset);
          return await raf.read(toRead);
        } finally {
          await raf.close();
        }
      }

      try {
        for (var attempt = 0; attempt < _maxBlockSyncAttempts; attempt++) {
          // Fast path: return immediately if TDLib already cached this range.
          try {
            final prefix = await client.api.getFileDownloadedPrefixSize(
              fileId: info.fileId,
              offset: offset,
            );
            if (prefix.size >= expectedBytes) {
              final existingFile = await client.api.getFile(fileId: info.fileId);
              final cached = await readIfAvailable(
                existingFile.local.path,
                prefix.size,
                expectedBytes,
              );
              if (cached != null) return cached;
            }
          } catch (_) {
            // Fall through to downloadFile.
          }

          final downloaded = await client.api.downloadFile(
            fileId: info.fileId,
            priority: 32,
            offset: offset,
            limit: readAheadLimit,
            synchronous: true,
          );

          final totalKnownSize = downloaded.size > 0
              ? downloaded.size
              : (downloaded.expectedSize > 0
                  ? downloaded.expectedSize
                  : info.size);
          if (totalKnownSize > 0 && offset >= totalKnownSize) {
            return Uint8List(0);
          }
          final effectiveExpected = totalKnownSize > 0
              ? min(partSize, totalKnownSize - offset)
              : expectedBytes;

          if (downloaded.local.isDownloadingCompleted &&
              downloaded.local.path.isNotEmpty) {
            final completed = await readIfAvailable(
              downloaded.local.path,
              effectiveExpected,
              effectiveExpected,
            );
            if (completed != null) return completed;
          }

          // Verify contiguous downloaded bytes at `offset` so we never read
          // sparse zero-filled gaps left by an interrupted range request.
          final prefix = await client.api.getFileDownloadedPrefixSize(
            fileId: info.fileId,
            offset: offset,
          );
          final verified = await readIfAvailable(
            downloaded.local.path,
            prefix.size,
            effectiveExpected,
          );
          if (verified != null) return verified;

          if (attempt + 1 < _maxBlockSyncAttempts) {
            await Future<void>.delayed(
              Duration(milliseconds: 120 * (attempt + 1)),
            );
          }
        }
        throw TelegramAuthException(
          'Stream read returned incomplete data at byte $offset.',
        );
      } on td.TdException catch (e) {
        _fileCache.remove('${channel.id}:$messageId');
        throw TelegramAuthException(
          'Stream read failed at byte $offset: ${e.message}',
          code: e.code,
          rawMessage: e.message,
        );
      }
    });
  }

  /// Fetches Telegram's server-generated thumbnail for a document (if any).
  Future<Uint8List?> downloadDocumentThumbnail({
    required StorageChannel channel,
    required int messageId,
  }) async {
    final client = _requireReadyClient();
    try {
      final chatId = await _ensureChatLoaded(client, channel);
      final msg = await client.api.getMessage(
        chatId: chatId,
        messageId: tdMessageIdFromServerId(messageId),
      );
      final thumbFileId = _extractThumbnailFileId(msg.content);
      if (thumbFileId == null) return null;

      final downloaded = await client.api.downloadFile(
        fileId: thumbFileId,
        priority: 16,
        offset: 0,
        limit: 0,
        synchronous: true,
      );
      if (downloaded.local.path.isEmpty) return null;
      final bytes = await File(downloaded.local.path).readAsBytes();
      return bytes.isEmpty ? null : bytes;
    } catch (_) {
      return null;
    }
  }

  Future<void> deleteChannelMessages({
    required StorageChannel channel,
    required List<int> messageIds,
  }) async {
    if (messageIds.isEmpty) return;
    final client = _requireReadyClient();
    final chatId = await _ensureChatLoaded(client, channel);

    const batchSize = 100;
    final uniqueIds = messageIds.toSet().toList();
    for (var i = 0; i < uniqueIds.length; i += batchSize) {
      final end = min(i + batchSize, uniqueIds.length);
      final batch = uniqueIds.sublist(i, end);
      try {
        await client.api.deleteMessages(
          chatId: chatId,
          messageIds: batch.map(tdMessageIdFromServerId).toList(),
          revoke: true,
        );
      } on td.TdException catch (e) {
        throw TelegramAuthException(
          'Failed to delete Telegram messages: ${e.message}',
          code: e.code,
          rawMessage: e.message,
        );
      }
      for (final id in batch) {
        _fileCache.remove('${channel.id}:$id');
      }
    }
  }

  /// Pushes the entire FerroGram metadata index as a pinned JSON document
  /// (encrypted with AES-256-GCM if [passphrase] is supplied).
  Future<int> pushIndexSnapshot({
    required StorageChannel channel,
    required List<DriveItem> items,
    List<IndexTombstone> tombstones = const [],
    String? passphrase,
    int? previousIndexMessageId,
  }) async {
    final encodedItems = items.map((e) => e.toJson()).toList();
    final encodedTombstones = tombstones.map((t) => t.toJson()).toList();
    final isEncrypted = passphrase != null && passphrase.isNotEmpty;
    final updatedAtIso = DateTime.now().toUtc().toIso8601String();

    var bytes = items.length >= 500
        ? await Isolate.run(
            () => _encodeSnapshotBytes(
              encodedItems: encodedItems,
              encodedTombstones: encodedTombstones,
              isEncrypted: isEncrypted,
              updatedAtIso: updatedAtIso,
            ),
          )
        : _encodeSnapshotBytes(
            encodedItems: encodedItems,
            encodedTombstones: encodedTombstones,
            isEncrypted: isEncrypted,
            updatedAtIso: updatedAtIso,
          );
    if (isEncrypted) {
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
      } catch (_) {}
    }

    return uploaded.messageId;
  }

  /// Finds the message ID of the latest pinned FerroGram index snapshot.
  Future<int?> findLatestIndexMessageId({
    required StorageChannel channel,
  }) async {
    final client = _requireReadyClient();
    final chatId = await _ensureChatLoaded(client, channel);
    final td.FoundChatMessages res;
    try {
      res = await client.api.searchChatMessages(
        chatId: chatId,
        query: '',
        offset: 0,
        limit: 50,
        filter: const td.SearchMessagesFilterPinned(),
      );
    } on td.TdException catch (e) {
      throw TelegramAuthException(
        'Failed to search pinned index: ${e.message}',
        code: e.code,
        rawMessage: e.message,
      );
    }

    int? latestId;
    for (final m in res.messages) {
      final content = m.content;
      if (content is td.MessageDocument &&
          content.caption.text.startsWith(indexMagicCaption)) {
        final serverId = _toServerMessageId(m.id);
        if (latestId == null || serverId > latestId) {
          latestId = serverId;
        }
      }
    }
    return latestId;
  }

  /// Finds and downloads the latest pinned FerroGram index snapshot from [channel].
  Future<({List<DriveItem> items, List<IndexTombstone> tombstones, int messageId})?>
      pullLatestIndexSnapshot({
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
              e.code == 404 ||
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

    final snapshot = bytes.length >= 256 * 1024
        ? await Isolate.run(() => _decodeSnapshotBytes(bytes))
        : _decodeSnapshotBytes(bytes);

    return (
      items: snapshot.items,
      tombstones: snapshot.tombstones,
      messageId: messageId,
    );
  }

  static Uint8List _encodeSnapshotBytes({
    required List<Map<String, dynamic>> encodedItems,
    required List<Map<String, dynamic>> encodedTombstones,
    required bool isEncrypted,
    required String updatedAtIso,
  }) {
    final payload = jsonEncode({
      'schema': 2,
      'updatedAt': updatedAtIso,
      'encrypted': isEncrypted,
      'items': encodedItems,
      if (encodedTombstones.isNotEmpty) 'tombstones': encodedTombstones,
    });
    return Uint8List.fromList(utf8.encode(payload));
  }

  static ({List<DriveItem> items, List<IndexTombstone> tombstones})
      _decodeSnapshotBytes(Uint8List rawBytes) {
    final decoded = jsonDecode(utf8.decode(rawBytes)) as Map<String, dynamic>;
    final rawItems = (decoded['items'] as List<dynamic>? ?? const []);
    final items = rawItems
        .whereType<Map<String, dynamic>>()
        .map(DriveItem.fromJson)
        .toList();
    final rawTombstones = (decoded['tombstones'] as List<dynamic>? ?? const []);
    final tombstones = rawTombstones
        .whereType<Map<String, dynamic>>()
        .map(IndexTombstone.fromJson)
        .toList();
    return (items: items, tombstones: tombstones);
  }
}
