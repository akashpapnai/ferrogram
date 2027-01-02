import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:flutter/material.dart';
import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import '../models/drive_item.dart';
import '../models/pending_upload.dart';
import '../models/storage_breakdown.dart';
import '../models/telegram_session.dart';
import '../models/transfer_task.dart';
import '../services/app_icon_service.dart';
import '../services/audio_playback_service.dart';
import '../services/background_transfer_service.dart';
import '../services/bandwidth_limiter.dart';
import '../services/biometric_service.dart';
import '../services/cached_content_search_service.dart';
import '../services/crypto_service.dart';
import '../services/database_service.dart';
import '../services/desktop_video_controller.dart';
import '../services/desktop_notify_service.dart';
import '../services/format_utils.dart';
import '../services/index_merge_service.dart';
import '../services/media_stream_server.dart';
import '../services/playback_position_service.dart';
import '../services/mcp_server_service.dart';
import '../services/secure_prefs_service.dart';
import '../services/telegram_service.dart';
import '../services/thumbnail_service.dart';
import '../services/vault_service.dart';
import '../theme/app_theme.dart';

part 'drive_controller_types.dart';

class DriveController extends ChangeNotifier {
  DriveController({
    TelegramService? telegramService,
    DatabaseService? databaseService,
    SecurePrefsService? prefsService,
    CryptoService? cryptoService,
    BackgroundTransferService? backgroundService,
    PreloadedPrefs? initialPrefs,
  }) : _telegram = telegramService ?? TelegramService(),
       _db = databaseService ?? DatabaseService(),
       _prefs = prefsService ?? SecurePrefsService(),
       _crypto = cryptoService ?? CryptoService(),
       _background = backgroundService ?? BackgroundTransferService(),
       _hasPreloadedPrefs = initialPrefs != null {
    if (initialPrefs != null) {
      _themeMode = initialPrefs.themeMode;
      _accentTheme = initialPrefs.accentTheme;
      _gridView = initialPrefs.gridView;
      _maxConcurrentTransfers = initialPrefs.maxConcurrentTransfers;
      _encryptByDefault = initialPrefs.encryptByDefault;
      _passphrase = initialPrefs.passphrase;
      _sortField = initialPrefs.sortField;
      _sortAscending = initialPrefs.sortAscending;
      _deduplicateUploads = initialPrefs.deduplicateUploads;
      _trashRetentionDays = initialPrefs.trashRetentionDays;
      _appLockEnabled = initialPrefs.appLockEnabled;
      _appLockTimeoutSeconds = initialPrefs.appLockTimeoutSeconds;
      _hasAppLockPin = initialPrefs.hasAppLockPin;
      _biometricUnlockEnabled = initialPrefs.biometricUnlockEnabled;
      _desktopNotify.enabled = initialPrefs.desktopNotificationsEnabled;
      _mcpServerEnabled = initialPrefs.mcpServerEnabled;
      _bandwidthLimiter.updateConfig(
        TransferScheduleConfig(
          maxUploadBytesPerSec: initialPrefs.maxUploadBytesPerSec,
          maxDownloadBytesPerSec: initialPrefs.maxDownloadBytesPerSec,
          scheduleEnabled: initialPrefs.transferScheduleEnabled,
          startHour: initialPrefs.transferScheduleStartHour,
          endHour: initialPrefs.transferScheduleEndHour,
        ),
      );
      _vaultService.loadFromJson(initialPrefs.vaultFoldersJson);
    }

    _telegram.onRemoteIndexUpdated = (hintMessageId) {
      _handleRealtimeIndexUpdate(hintMessageId);
    };
  }

  final bool _hasPreloadedPrefs;

  final TelegramService _telegram;
  final DatabaseService _db;
  final SecurePrefsService _prefs;
  final CryptoService _crypto;
  final BackgroundTransferService _background;
  final BandwidthLimiter _bandwidthLimiter = BandwidthLimiter();
  final BiometricService _biometrics = BiometricService();
  final DesktopNotifyService _desktopNotify = DesktopNotifyService();
  late final VaultService _vaultService = VaultService(crypto: _crypto);
  final AudioPlaybackService audioPlayback = AudioPlaybackService();
  late final MediaStreamServer _streamServer = MediaStreamServer(
    telegram: _telegram,
    ensureConnected: _ensureConnected,
    getChannel: () => _session?.channel,
    crypto: _crypto,
    getPassphrase: () => _passphrase,
  );
  late final McpServerService _mcpServer = McpServerService(
    searchFiles: _mcpSearchFiles,
    listFolder: _mcpListFolder,
    getFileMetadata: _mcpGetFileMetadata,
    canAccessDrive: () => _mcpAccessUnlocked && isReady,
  );
  final Uuid _uuid = const Uuid();
  final CachedContentSearchService _cachedContentSearch =
      CachedContentSearchService();

  bool _initializing = true;
  bool _busy = false;
  bool _syncing = false;
  static const Duration _autoPushMaxWait = Duration(seconds: 5);
  static const Duration _playbackSyncInterval = Duration(seconds: 30);
  static const Duration _playbackSaveInterval = Duration(seconds: 20);
  bool _pendingAutoPush = false;
  DateTime? _autoPushFirstPendingAt;
  int _localMutationVersion = 0;
  int _autoPushRetries = 0;
  Timer? _autoPushTimer;
  Timer? _playbackSyncTimer;
  Timer? _periodicSyncTimer;
  Timer? _searchDebounce;
  Timer? _reloadDebounce;
  Timer? _transferProgressThrottle;
  bool _pendingProgressTick = false;
  DateTime _lastProgressEmit = DateTime.fromMillisecondsSinceEpoch(0);
  ThemeMode _themeMode = ThemeMode.dark;
  AppAccentTheme _accentTheme = AppAccentTheme.amber;
  bool _gridView = false;
  bool _contentSearchEnabled = false;
  bool _contentIndexRefreshing = false;
  bool _encryptByDefault = false;
  String? _passphrase;
  String? _error;
  String? _statusMessage;

  AuthStep _authStep = AuthStep.credentials;
  int? _pendingApiId;
  String? _pendingApiHash;
  String? _twoFactorHint;
  TelegramSessionData? _session;

  String? _currentFolderId;
  DriveView _activeView = DriveView.myDrive;
  DriveSortField _sortField = DriveSortField.name;
  bool _sortAscending = true;
  DriveFilter _activeFilter = DriveFilter.all;
  String? _activeTag;
  List<String> _availableTags = const [];
  bool _deduplicateUploads = true;
  int _trashRetentionDays = 30;
  bool _appLockEnabled = false;
  int _appLockTimeoutSeconds = 60;
  bool _hasAppLockPin = false;
  bool _biometricUnlockEnabled = false;
  bool _mcpServerEnabled = false;
  bool _mcpAccessUnlocked = false;
  String? _mcpAccessToken;
  String? _mcpServerError;
  DateTime? _lastTrashPurgeAt;
  int _trashCount = 0;
  int _starredCount = 0;
  int _offlineCount = 0;
  List<BreadcrumbEntry> _breadcrumbs = const [
    BreadcrumbEntry(id: null, name: 'My Drive'),
  ];
  List<DriveItem> _items = const [];
  List<DriveItem> _continueWatchingItems = const [];
  List<SyncConflict> _syncConflicts = const [];
  List<PendingUpload> _pendingUploads = const [];
  Map<String, String> _searchSnippets = const {};
  String _searchQuery = '';
  int _totalBytes = 0;
  StorageBreakdown _storageBreakdown = StorageBreakdown.empty;

  final List<TransferTask> _transfers = [];

  /// Fires at most every ~120 ms during active transfers so progress bars and
  /// speed readouts update smoothly without rebuilding the entire file grid.
  final ValueNotifier<int> transfersTick = ValueNotifier<int>(0);
  bool _disposed = false;
  int _sessionGeneration = 0;
  int _reloadGeneration = 0;
  int _viewerActiveCount = 0;
  final Map<String, Future<File>> _cacheInFlight = {};
  int _maxConcurrentTransfers = 4;
  int _runningTransfers = 0;
  final Queue<Completer<void>> _transferWaiters = Queue<Completer<void>>();
  Future<void>? _connectingFuture;
  Future<void>? _contentIndexRefreshFuture;
  DateTime? _lastContentIndexRefresh;

  // Bound peak memory when encrypting/decrypting large multi-file batches.
  static const int _maxConcurrentEncryptedChunks = 2;
  int _activeEncryptedChunks = 0;
  final Queue<Completer<void>> _encryptedChunkWaiters =
      Queue<Completer<void>>();
  Future<void> _encryptionQueue = Future.value();

  @override
  void notifyListeners() {
    if (_disposed) return;
    super.notifyListeners();
  }

  Future<void> _acquireEncryptedChunkSlot() async {
    if (_activeEncryptedChunks < _maxConcurrentEncryptedChunks) {
      _activeEncryptedChunks++;
      return;
    }
    final waiter = Completer<void>();
    _encryptedChunkWaiters.add(waiter);
    await waiter.future;
  }

  void _releaseEncryptedChunkSlot() {
    if (_encryptedChunkWaiters.isNotEmpty) {
      _encryptedChunkWaiters.removeFirst().complete();
      return;
    }
    if (_activeEncryptedChunks > 0) _activeEncryptedChunks--;
  }

  Future<T> _runSerializedEncryption<T>(Future<T> Function() task) {
    final completer = Completer<T>();
    final next = _encryptionQueue.then((_) async {
      try {
        completer.complete(await task());
      } catch (e, st) {
        completer.completeError(e, st);
      }
    });
    _encryptionQueue = next.catchError((Object _) {});
    return completer.future;
  }

  // Thumbnail cache (in-memory lookup + disk cache for images and video thumbs).
  final Map<String, File?> _thumbnailCache = {};
  final Set<String> _thumbnailChecked = {};
  final Map<String, int> _thumbnailRetryCounts = {};
  static const int _maxThumbnailRetries = 2;
  final List<({DriveItem item, bool allowOffscreenFolder})> _thumbnailQueue =
      [];
  int _activeThumbFetches = 0;
  static final int _maxConcurrentThumbs = Platform.isAndroid ? 1 : 2;
  static final int _maxAutoImageThumbBytes =
      (Platform.isAndroid ? 10 : 15) * 1024 * 1024;
  static final int _maxMediaCacheBytes =
      (Platform.isAndroid ? 150 : 350) * 1024 * 1024;

  /// Pauses background thumbnail downloads while a full-screen viewer
  /// (video player / PDF reader) is open so it never competes for memory
  /// or bandwidth on mobile.
  void pauseBackgroundThumbnails() {
    _viewerActiveCount++;
  }

  void resumeBackgroundThumbnails() {
    if (_viewerActiveCount > 0) _viewerActiveCount--;
    if (_viewerActiveCount == 0 && !_disposed) {
      _drainThumbnailQueue();
    }
  }

  void _clearPendingThumbnailQueue() {
    if (_thumbnailQueue.isEmpty) return;
    for (final queued in _thumbnailQueue) {
      _thumbnailChecked.remove(queued.item.id);
    }
    _thumbnailQueue.clear();
  }

  // Getters
  bool get initializing => _initializing;
  bool get busy => _busy;
  bool get syncing => _syncing;
  ThemeMode get themeMode => _themeMode;
  AppAccentTheme get accentTheme => _accentTheme;
  bool get gridView => _gridView;
  bool get encryptByDefault => _encryptByDefault;
  bool get hasPassphrase => _passphrase != null && _passphrase!.isNotEmpty;
  String? get error => _error;
  String? get statusMessage => _statusMessage;

  AuthStep get authStep => _authStep;
  String? get twoFactorHint => _twoFactorHint;
  TelegramSessionData? get session => _session;
  bool get isReady => _authStep == AuthStep.ready;
  bool get isConnected => _telegram.isConnected;

  String? get currentFolderId => _currentFolderId;
  DriveView get activeView => _activeView;
  bool get viewingTrash => _activeView == DriveView.trash;
  DriveSortField get sortField => _sortField;
  bool get sortAscending => _sortAscending;
  DriveFilter get activeFilter => _activeFilter;
  String? get activeTag => _activeTag;
  List<String> get availableTags => _availableTags;
  bool get deduplicateUploads => _deduplicateUploads;
  int get trashRetentionDays => _trashRetentionDays;
  bool get appLockEnabled => _appLockEnabled;
  int get appLockTimeoutSeconds => _appLockTimeoutSeconds;
  bool get hasAppLockPin => _hasAppLockPin;
  bool get biometricUnlockEnabled => _biometricUnlockEnabled;
  bool get desktopNotificationsEnabled => _desktopNotify.enabled;
  bool get supportsMcpServer =>
      Platform.isLinux || Platform.isMacOS || Platform.isWindows;
  bool get mcpServerEnabled => _mcpServerEnabled;
  bool get mcpServerRunning => _mcpServer.isRunning;
  String? get mcpAccessToken => _mcpAccessToken;
  String? get mcpServerError => _mcpServerError;
  String get mcpServerEndpoint => _mcpServer.endpoint;
  TransferScheduleConfig get transferScheduleConfig => _bandwidthLimiter.config;
  bool isVaultFolder(String folderId) => _vaultService.isVaultFolder(folderId);
  bool isVaultUnlocked(String folderId) => _vaultService.isUnlocked(folderId);
  Set<String> get vaultFolderIds => _vaultService.vaultFolderIds;
  int get trashCount => _trashCount;
  int get starredCount => _starredCount;
  int get offlineCount => _offlineCount;
  List<BreadcrumbEntry> get breadcrumbs => _breadcrumbs;
  List<DriveItem> get items => _items;
  List<DriveItem> get continueWatchingItems => _continueWatchingItems;
  String get searchQuery => _searchQuery;
  bool get contentSearchEnabled => _contentSearchEnabled;
  bool get contentIndexRefreshing => _contentIndexRefreshing;
  bool get fts5SearchAvailable => _db.isFts5Available;
  String? searchSnippetFor(String itemId) => _searchSnippets[itemId];
  List<SyncConflict> get syncConflicts => _syncConflicts;
  List<PendingUpload> get pendingUploads => _pendingUploads;
  int get totalBytes => _totalBytes;
  StorageBreakdown get storageBreakdown => _storageBreakdown;

  /// Pure helper for category filtering and sorting — keeps folders ahead of
  /// files unless a file-only filter is active.
  static List<DriveItem> applyFilterAndSort(
    List<DriveItem> source, {
    required DriveFilter filter,
    required DriveSortField sortField,
    required bool sortAscending,
    bool preserveRecentOrder = false,
  }) {
    final filtered = source.where((item) {
      if (filter == DriveFilter.all) return true;
      if (item.isFolder) return false;
      return switch (filter) {
        DriveFilter.all => true,
        DriveFilter.encrypted => item.encrypted,
        DriveFilter.offline => item.pinnedOffline,
        DriveFilter.images =>
          StorageCategory.classify(
                mimeType: item.mimeType,
                fileName: item.name,
              ) ==
              StorageCategory.images,
        DriveFilter.videos =>
          StorageCategory.classify(
                mimeType: item.mimeType,
                fileName: item.name,
              ) ==
              StorageCategory.videos,
        DriveFilter.audio =>
          StorageCategory.classify(
                mimeType: item.mimeType,
                fileName: item.name,
              ) ==
              StorageCategory.audio,
        DriveFilter.documents =>
          StorageCategory.classify(
                mimeType: item.mimeType,
                fileName: item.name,
              ) ==
              StorageCategory.documents,
        DriveFilter.archives =>
          StorageCategory.classify(
                mimeType: item.mimeType,
                fileName: item.name,
              ) ==
              StorageCategory.archives,
      };
    }).toList();

    if (preserveRecentOrder &&
        sortField == DriveSortField.updatedAt &&
        !sortAscending) {
      return filtered;
    }

    String extOf(DriveItem item) {
      if (item.isFolder) return '';
      final dot = item.name.lastIndexOf('.');
      if (dot <= 0 || dot == item.name.length - 1) return '';
      return item.name.substring(dot + 1).toLowerCase();
    }

    int compareByField(DriveItem a, DriveItem b) {
      var cmp = switch (sortField) {
        DriveSortField.name => a.name.toLowerCase().compareTo(
          b.name.toLowerCase(),
        ),
        DriveSortField.updatedAt => a.updatedAt.compareTo(b.updatedAt),
        DriveSortField.size => a.size.compareTo(b.size),
        DriveSortField.type => extOf(a).compareTo(extOf(b)),
      };
      if (cmp == 0) {
        cmp = a.name.toLowerCase().compareTo(b.name.toLowerCase());
      }
      return sortAscending ? cmp : -cmp;
    }

    filtered.sort((a, b) {
      if (a.isFolder != b.isFolder) return a.isFolder ? -1 : 1;
      return compareByField(a, b);
    });
    return filtered;
  }

  List<TransferTask> get transfers => List.unmodifiable(_transfers);
  int get activeTransferCount => _transfers.where((t) => t.isActive).length;
  int get maxConcurrentTransfers => _maxConcurrentTransfers;

  Future<void> setMaxConcurrentTransfers(int value) async {
    final clamped = value.clamp(1, 6);
    if (_maxConcurrentTransfers == clamped) return;
    _maxConcurrentTransfers = clamped;
    await _prefs.saveMaxConcurrentTransfers(clamped);
    _wakeTransferWaiters();
    notifyListeners();
  }

  void _wakeTransferWaiters() {
    while (_runningTransfers < _maxConcurrentTransfers &&
        _transferWaiters.isNotEmpty) {
      final waiter = _transferWaiters.removeFirst();
      _runningTransfers++;
      if (!waiter.isCompleted) waiter.complete();
    }
  }

  Future<void> _acquireTransferSlot() async {
    if (_runningTransfers < _maxConcurrentTransfers) {
      _runningTransfers++;
      return;
    }
    final completer = Completer<void>();
    _transferWaiters.add(completer);
    await completer.future;
  }

  void _releaseTransferSlot() {
    if (_runningTransfers > 0) _runningTransfers--;
    _wakeTransferWaiters();
  }

  Future<void> initialize() async {
    _initializing = true;
    try {
      if (!_hasPreloadedPrefs) {
        final prefs = await _prefs.loadStartupPrefs();
        _themeMode = prefs.themeMode;
        _accentTheme = prefs.accentTheme;
        _gridView = prefs.gridView;
        _maxConcurrentTransfers = prefs.maxConcurrentTransfers;
        _encryptByDefault = prefs.encryptByDefault;
        _passphrase = prefs.passphrase;
        _sortField = prefs.sortField;
        _sortAscending = prefs.sortAscending;
        _deduplicateUploads = prefs.deduplicateUploads;
        _trashRetentionDays = prefs.trashRetentionDays;
        _appLockEnabled = prefs.appLockEnabled;
        _appLockTimeoutSeconds = prefs.appLockTimeoutSeconds;
        _hasAppLockPin = prefs.hasAppLockPin;
        _biometricUnlockEnabled = prefs.biometricUnlockEnabled;
        _desktopNotify.enabled = prefs.desktopNotificationsEnabled;
        _mcpServerEnabled = prefs.mcpServerEnabled;
        _bandwidthLimiter.updateConfig(
          TransferScheduleConfig(
            maxUploadBytesPerSec: prefs.maxUploadBytesPerSec,
            maxDownloadBytesPerSec: prefs.maxDownloadBytesPerSec,
            scheduleEnabled: prefs.transferScheduleEnabled,
            startHour: prefs.transferScheduleStartHour,
            endHour: prefs.transferScheduleEndHour,
          ),
        );
        _vaultService.loadFromJson(prefs.vaultFoldersJson);
      }
      _session = await _prefs.loadSession();
      unawaited(AppIconService.applyAccentTheme(_accentTheme));
      unawaited(_pruneStaleTempFiles());

      if (_session != null && _session!.isAuthorized) {
        if (TelegramService.isLegacyMtprotoSession(_session)) {
          // One-time migration from legacy pure-Dart `tg` session to native TDLib.
          _authStep = AuthStep.credentials;
          _statusMessage = 'FerroGram upgraded to native TDLib for faster, smoother transfers. Please sign in once again (your files in Telegram are safe).';
        } else if (_session!.hasChannel) {
          _authStep = AuthStep.ready;
          await _reloadItems();
          await _refreshPendingUploads();
          _startPeriodicSync();
          unawaited(purgeExpiredTrash());
          // Connect silently in background; user stays able to browse local index immediately.
          _connectSilently();
        } else {
          await _ensureDefaultChannelAndOpenDrive(alreadyConnected: false);
        }
      } else {
        _authStep = AuthStep.credentials;
      }
    } catch (e) {
      _error = e.toString();
    } finally {
      _initializing = false;
      if (_mcpServerEnabled && isReady && supportsMcpServer) {
        try {
          await _startMcpServer();
        } catch (e) {
          _mcpServerError = e.toString();
          _mcpServerEnabled = false;
          try {
            await _prefs.saveMcpServerEnabled(false);
          } catch (saveError) {
            _mcpServerError =
                '$e\nCould not save the disabled MCP setting: $saveError';
          }
        }
      }
      _syncConflicts = await _db.listSyncConflicts();
      notifyListeners();
    }
  }

  Future<void> setMcpServerEnabled(bool enabled) async {
    if (!supportsMcpServer) {
      throw UnsupportedError('FerroGram MCP is available on desktop only.');
    }
    if (enabled && _mcpServerEnabled && _mcpServer.isRunning) {
      return;
    }
    if (!enabled) {
      await _mcpServer.stop();
      _mcpServerEnabled = false;
      _mcpServerError = null;
      await _prefs.saveMcpServerEnabled(false);
      notifyListeners();
      return;
    }
    if (!isReady) {
      throw StateError('Sign in to FerroGram before enabling MCP.');
    }

    try {
      await _startMcpServer();
      _mcpServerEnabled = true;
      _mcpServerError = null;
      await _prefs.saveMcpServerEnabled(true);
    } catch (e) {
      _mcpServerEnabled = false;
      _mcpServerError = e.toString();
      await _mcpServer.stop();
      notifyListeners();
      rethrow;
    }
    notifyListeners();
  }

  Future<void> revokeMcpAccessToken() async {
    if (!supportsMcpServer) {
      throw UnsupportedError('FerroGram MCP is available on desktop only.');
    }
    if (!_mcpServerEnabled || !_mcpServer.isRunning) {
      throw StateError('Enable the MCP server before revoking its token.');
    }

    final token = _generateMcpAccessToken();
    await _mcpServer.stop();
    _mcpAccessToken = token;

    try {
      await _prefs.saveMcpServerToken(token);
      await _mcpServer.start(token);
      _mcpServerEnabled = true;
      _mcpServerError = null;
      await _prefs.saveMcpServerEnabled(true);
    } catch (e) {
      _mcpServerEnabled = false;
      _mcpServerError = e.toString();
      await _mcpServer.stop();
      await _prefs.saveMcpServerEnabled(false);
      notifyListeners();
      rethrow;
    }
    notifyListeners();
  }

  Future<void> _startMcpServer() async {
    var token = _mcpAccessToken ?? await _prefs.loadMcpServerToken();
    if (token == null || token.length < 32) {
      token = _generateMcpAccessToken();
      await _prefs.saveMcpServerToken(token);
    }
    _mcpAccessToken = token;
    await _mcpServer.start(token);
  }

  String _generateMcpAccessToken() {
    final random = Random.secure();
    return base64Url
        .encode(List<int>.generate(32, (_) => random.nextInt(256)))
        .replaceAll('=', '');
  }

  void setMcpAccessUnlocked(bool unlocked) {
    _mcpAccessUnlocked = unlocked;
  }

  Future<List<DriveItem>> _mcpSearchFiles(String query, int limit) async {
    _ensureMcpDriveAccess();
    if (query.trim().isEmpty) {
      throw ArgumentError.value(
        query,
        'query',
        'Search query must not be empty.',
      );
    }
    final boundedLimit = limit.clamp(1, 100);
    final results = <DriveItem>[];
    for (final item in await _db.search(query)) {
      if (await _isMcpItemVisible(item)) {
        results.add(item);
        if (results.length >= boundedLimit) break;
      }
    }
    return results;
  }

  Future<List<DriveItem>> _mcpListFolder(String? folderId, int limit) async {
    _ensureMcpDriveAccess();
    if (folderId != null) {
      final folder = await _db.getById(folderId);
      if (folder == null ||
          !folder.isFolder ||
          folder.isTrashed ||
          !await _isMcpItemVisible(folder)) {
        throw StateError('Folder is unavailable or locked.');
      }
    }
    final boundedLimit = limit.clamp(1, 100);
    final items = await _db.listChildren(folderId);
    final visible = <DriveItem>[];
    for (final item in items) {
      if (await _isMcpItemVisible(item)) {
        visible.add(item);
        if (visible.length >= boundedLimit) break;
      }
    }
    return visible;
  }

  Future<DriveItem?> _mcpGetFileMetadata(String fileId) async {
    _ensureMcpDriveAccess();
    final item = await _db.getById(fileId);
    if (item == null || item.isTrashed || !await _isMcpItemVisible(item)) {
      return null;
    }
    return item;
  }

  void _ensureMcpDriveAccess() {
    if (!_mcpAccessUnlocked || !isReady) {
      throw StateError(
        'Unlock FerroGram before accessing drive data over MCP.',
      );
    }
  }

  Future<bool> _isMcpItemVisible(DriveItem item) async {
    var parentId = item.parentId;
    final visited = <String>{item.id};
    for (var depth = 0; parentId != null && depth < 100; depth++) {
      if (!visited.add(parentId)) return false;
      final parent = await _db.getById(parentId);
      if (parent == null || parent.isTrashed || !parent.isFolder) return false;
      if (_vaultService.isVaultFolder(parent.id) &&
          !_vaultService.isUnlocked(parent.id)) {
        return false;
      }
      parentId = parent.parentId;
    }
    return parentId == null;
  }

  void _startPeriodicSync() {
    _periodicSyncTimer?.cancel();
    // Lightweight fallback poll every 15s (and retries any stuck pending push).
    // With native TDLib multiplexing, index sync runs safely alongside active transfers.
    _periodicSyncTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      if (_authStep != AuthStep.ready ||
          _syncing ||
          _streamServer.hasActiveStreams) {
        return;
      }
      if (_pendingAutoPush) {
        _pushIndexSilently();
      } else {
        syncFromTelegramIfNewer();
      }
      final lastPurge = _lastTrashPurgeAt;
      if (_trashRetentionDays > 0 &&
          (lastPurge == null ||
              DateTime.now().toUtc().difference(lastPurge) >=
                  const Duration(hours: 1))) {
        unawaited(purgeExpiredTrash());
      }
    });
  }

  void _handleRealtimeIndexUpdate(int? hintMessageId) {
    if (_authStep != AuthStep.ready || _pendingAutoPush) return;
    final currentId = _session?.indexMessageId;
    if (hintMessageId != null &&
        currentId != null &&
        hintMessageId <= currentId) {
      return;
    }
    // Pull immediately when another device pins a newer index snapshot!
    syncFromTelegramIfNewer();
  }

  Future<void> _connectSilently() async {
    final s = _session;
    if (s == null || !s.isAuthorized) return;
    try {
      await _ensureConnected();
      if (_disposed) return;
      notifyListeners();
      // Auto-pull newer changes made on another device when opening the app.
      await syncFromTelegramIfNewer();
    } catch (e) {
      if (_disposed) return;
      _statusMessage = 'Offline mode (tap sync to reconnect): $e';
      notifyListeners();
    }
  }

  /// Schedules a debounced background snapshot push so local edits and
  /// completed files from a batch upload appear on other devices promptly
  /// without waiting for the entire batch to finish.
  void _scheduleAutoPush({
    Duration delay = const Duration(seconds: 2),
    bool isRetry = false,
  }) {
    if (_disposed || _session?.channel == null) return;
    final now = DateTime.now();
    if (!isRetry) {
      _localMutationVersion++;
      _autoPushRetries = 0;
      _autoPushFirstPendingAt ??= now;
    }
    _pendingAutoPush = true;

    // Prevent debounce starvation during rapid multi-file uploads: once
    // `_autoPushMaxWait` has elapsed since the first unpushed change, push
    // without pushing the deadline out again.
    final effectiveDelay = () {
      if (isRetry) return delay;
      final first = _autoPushFirstPendingAt ?? now;
      final remaining = _autoPushMaxWait - now.difference(first);
      if (remaining <= Duration.zero) return Duration.zero;
      return remaining < delay ? remaining : delay;
    }();

    _autoPushTimer?.cancel();
    _autoPushTimer = Timer(effectiveDelay, () {
      if (_disposed) return;
      _pushIndexSilently();
    });
  }

  Future<void> _pushIndexSilently({bool manual = false}) async {
    if (_syncing) {
      // Wait for the current sync operation to finish instead of dropping the push.
      _scheduleAutoPush(delay: const Duration(seconds: 2), isRetry: true);
      return;
    }

    final session = _session;
    final channel = session?.channel;
    if (session == null || channel == null) return;

    final targetVersion = _localMutationVersion;
    final gen = _sessionGeneration;
    _syncing = true;
    _autoPushTimer?.cancel();
    _autoPushFirstPendingAt = null;
    if (manual) _error = null;
    notifyListeners();

    try {
      var timedOut = false;
      await (() async {
        await _ensureConnected();
        final items = await _db.listAll();
        final tombstones = await _db.listTombstones();
        if (timedOut || _disposed || gen != _sessionGeneration) return;
        final msgId = await _telegram.pushIndexSnapshot(
          channel: channel,
          items: items,
          tombstones: tombstones,
          passphrase: _encryptByDefault ? _passphrase : null,
          previousIndexMessageId: session.indexMessageId,
        );
        if (timedOut || _disposed || gen != _sessionGeneration) return;
        final current = _session;
        if (current == null || current.channel?.id != channel.id) return;
        final updated = current.copyWith(indexMessageId: msgId);
        _session = updated;
        await _prefs.saveSession(updated);
      })().timeout(
        const Duration(seconds: 30),
        onTimeout: () {
          timedOut = true;
          throw TimeoutException('Auto-push timed out');
        },
      );

      _autoPushRetries = 0;
      if (_localMutationVersion == targetVersion) {
        _pendingAutoPush = false;
        if (manual) {
          _statusMessage = 'Synced latest changes to Telegram.';
        }
      } else {
        // Another local change happened while this snapshot was uploading.
        _pendingAutoPush = true;
        _scheduleAutoPush(delay: const Duration(seconds: 1), isRetry: true);
      }
    } catch (e) {
      debugPrint('[FerroGram] Auto-push failed: $e');
      _pendingAutoPush = true;
      if (activeTransferCount == 0) {
        unawaited(_telegram.disconnect());
      }
      _autoPushRetries++;
      final backoffSeconds = switch (_autoPushRetries) {
        1 => 4,
        2 => 8,
        3 => 15,
        _ => 30,
      };
      if (manual || _autoPushRetries == 4) {
        _error = 'Sync failed (retrying automatically): $e';
      }
      if (_autoPushRetries < 8) {
        _scheduleAutoPush(
          delay: Duration(seconds: backoffSeconds),
          isRetry: true,
        );
      }
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  /// Checks if another device pinned a newer index snapshot in Telegram and
  /// pulls it automatically when newer than the local snapshot ID.
  Future<void> syncFromTelegramIfNewer({bool manual = false}) async {
    if (_syncing) return;

    // If local changes are waiting to be uploaded, flush them instead of
    // overwriting them with an older remote snapshot (or silently ignoring Sync).
    if (_pendingAutoPush) {
      if (manual) {
        await _pushIndexSilently(manual: true);
      }
      return;
    }

    final session = _session;
    final channel = session?.channel;
    if (session == null || channel == null) return;

    _syncing = true;
    if (manual) _error = null;
    notifyListeners();

    final gen = _sessionGeneration;
    try {
      var timedOut = false;
      await (() async {
        await _ensureConnected();
        final latestId = await _telegram.findLatestIndexMessageId(
          channel: channel,
        );
        if (timedOut || _disposed || gen != _sessionGeneration) return;

        if (latestId == null) {
          // If the remote index vanished (e.g., cleared manually in Telegram)
          // while we still have local items, self-heal by pushing our snapshot.
          final localItems = await _db.listAll();
          if (localItems.isNotEmpty) {
            final msgId = await _telegram.pushIndexSnapshot(
              channel: channel,
              items: localItems,
              passphrase: _encryptByDefault ? _passphrase : null,
            );
            if (timedOut || _disposed || gen != _sessionGeneration) return;
            final current = _session;
            if (current == null || current.channel?.id != channel.id) return;
            final updated = current.copyWith(indexMessageId: msgId);
            _session = updated;
            await _prefs.saveSession(updated);
            if (manual) {
              _statusMessage =
                  'Re-synced ${localItems.length} items to Telegram.';
            }
          } else if (manual) {
            _statusMessage = 'Already up to date.';
          }
          return;
        }

        if (!manual &&
            session.indexMessageId != null &&
            latestId <= session.indexMessageId!) {
          return;
        }

        if (manual &&
            session.indexMessageId != null &&
            latestId == session.indexMessageId) {
          _statusMessage = 'Already up to date.';
          return;
        }

        final snapshot = await _telegram.pullLatestIndexSnapshot(
          channel: channel,
          passphrase: _passphrase,
          knownMessageId: latestId,
        );
        if (timedOut || _disposed || gen != _sessionGeneration) return;
        if (snapshot != null) {
          // Smart-merge remote snapshot with local items & tombstones so offline
          // edits on either device converge cleanly instead of overwriting each other.
          final localItems = await _db.listAll();
          final localTombstones = await _db.listTombstones();
          final merged = IndexMergeService.merge(
            localItems: localItems,
            remoteItems: snapshot.items,
            localTombstones: localTombstones,
            remoteTombstones: snapshot.tombstones,
          );
          await _db.replaceSyncConflicts(merged.conflicts);
          await _db.replaceAll(merged.items, preserveOfflinePins: true);
          await _db.replaceTombstones(merged.tombstones);
          final current = _session;
          if (current == null || current.channel?.id != channel.id) return;
          final updated = current.copyWith(indexMessageId: snapshot.messageId);
          _session = updated;
          await _prefs.saveSession(updated);
          if (_currentFolderId != null &&
              await _db.getById(_currentFolderId!) == null) {
            _currentFolderId = null;
            _breadcrumbs = const [BreadcrumbEntry(id: null, name: 'My Drive')];
          }
          await _reloadItems();
          if (merged.conflicts.isNotEmpty) {
            _statusMessage =
                '${merged.conflicts.length} sync conflict(s) need review before syncing.';
          } else if (merged.localHasNewerChanges) {
            _scheduleAutoPush(delay: const Duration(seconds: 2));
            _statusMessage = 'Merged remote changes with local edits.';
          }
        }
      })().timeout(
        const Duration(seconds: 30),
        onTimeout: () {
          timedOut = true;
          throw TimeoutException('Sync timed out');
        },
      );
    } on TimeoutException {
      debugPrint('[FerroGram] Sync timed out — resetting connection.');
      if (activeTransferCount == 0) {
        unawaited(_telegram.disconnect());
      }
      if (manual) {
        _error = 'Sync timed out. Tap Sync to retry.';
      }
    } catch (e) {
      debugPrint('[FerroGram] Sync error: $e');
      if (manual) {
        _error = 'Sync failed: $e';
      }
    } finally {
      _syncing = false;
      notifyListeners();
    }
  }

  Future<void> savePlaybackPosition({
    required String itemId,
    required Duration position,
    required Duration duration,
    bool syncNow = false,
  }) async {
    if (_disposed) return;

    try {
      final item = await _db.getById(itemId);
      if (item == null || item.isTrashed) return;

      final completed =
          duration > Duration.zero &&
          position >= duration - PlaybackPositionService.endClearThreshold;
      final positionMs = completed ? 0 : position.inMilliseconds;
      final durationMs = duration.inMilliseconds;
      final hasPosition =
          completed || position >= PlaybackPositionService.minResumePosition;
      var changed = false;

      if (hasPosition &&
          (item.playbackPositionMs != positionMs ||
              item.playbackDurationMs != durationMs)) {
        final deltaMs = positionMs - item.playbackPositionMs;
        final recentSave =
            item.lastWatchedAtMs > 0 &&
            deltaMs >= 0 &&
            deltaMs < _playbackSaveInterval.inMilliseconds &&
            !completed &&
            !syncNow;
        if (!recentSave) {
          final updated = item.copyWith(
            playbackPositionMs: positionMs,
            playbackDurationMs: durationMs,
            lastWatchedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
          );
          await _db.upsert(updated);
          _continueWatchingItems = await _db.listContinueWatching();
          changed = true;
        }
      }

      if (syncNow) {
        final hadPendingPlaybackSync = _playbackSyncTimer?.isActive ?? false;
        _playbackSyncTimer?.cancel();
        _playbackSyncTimer = null;
        if (changed || hadPendingPlaybackSync) {
          _scheduleAutoPush();
        }
      } else if (changed) {
        _schedulePlaybackSync();
      }
      if (changed) notifyListeners();
    } catch (error) {
      _error = 'Could not save video progress: $error';
      notifyListeners();
    }
  }

  Future<void> removeFromContinueWatching(String itemId) async {
    if (_disposed) return;

    try {
      final item = await _db.getById(itemId);
      if (item == null || item.isTrashed || item.playbackPositionMs <= 0) {
        return;
      }

      final updated = item.copyWith(
        playbackPositionMs: 0,
        lastWatchedAtMs: DateTime.now().toUtc().millisecondsSinceEpoch,
      );
      await _db.upsert(updated);
      _continueWatchingItems = await _db.listContinueWatching();
      _playbackSyncTimer?.cancel();
      _playbackSyncTimer = null;
      _scheduleAutoPush();
      notifyListeners();
    } catch (error) {
      _error = 'Could not remove video from Continue Watching: $error';
      notifyListeners();
    }
  }

  void _schedulePlaybackSync() {
    if (_disposed || _session?.channel == null || _playbackSyncTimer != null) {
      return;
    }
    _playbackSyncTimer = Timer(_playbackSyncInterval, () {
      _playbackSyncTimer = null;
      _scheduleAutoPush();
    });
  }

  Future<void> _ensureConnected() async {
    if (_telegram.isConnected) return;
    final existing = _connectingFuture;
    if (existing != null) {
      await existing;
      return;
    }
    final s = _session;
    if (s == null || !s.isAuthorized) {
      throw TelegramAuthException('Not signed in to Telegram.');
    }
    late final Future<void> future;
    future =
        () async {
          final updated = await _telegram.connect(s);
          _session = updated;
          await _prefs.saveSession(updated);
        }().whenComplete(() {
          if (identical(_connectingFuture, future)) {
            _connectingFuture = null;
          }
        });
    _connectingFuture = future;
    await future;
  }

  void clearError() {
    _error = null;
    notifyListeners();
  }

  void clearStatus() {
    _statusMessage = null;
    notifyListeners();
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    if (_themeMode == mode) return;
    _themeMode = mode;
    await _prefs.saveThemeMode(mode);
    notifyListeners();
  }

  Future<void> setAccentTheme(AppAccentTheme accent) async {
    if (_accentTheme == accent) return;
    _accentTheme = accent;
    await _prefs.saveAccentTheme(accent);
    unawaited(AppIconService.applyAccentTheme(accent));
    notifyListeners();
  }

  Future<void> toggleViewMode() async {
    _gridView = !_gridView;
    await _prefs.saveGridView(_gridView);
    notifyListeners();
  }

  Future<String?> loadMarkdownReaderPrefsJson() {
    return _prefs.loadMarkdownReaderPrefsJson();
  }

  Future<void> saveMarkdownReaderPrefsJson(String json) {
    return _prefs.saveMarkdownReaderPrefsJson(json);
  }

  Future<void> setEncryptionSettings({
    required bool encryptByDefault,
    String? passphrase,
    bool updatePassphraseCheck = true,
  }) async {
    _encryptByDefault = encryptByDefault;
    await _prefs.saveEncryptByDefault(encryptByDefault);
    if (passphrase != null) {
      _passphrase = passphrase.isEmpty ? null : passphrase;
      await _prefs.savePassphrase(_passphrase);
      if (passphrase.isEmpty) {
        await _prefs.savePassphraseCheck(null);
      } else if (updatePassphraseCheck) {
        final check = await _crypto.createPassphraseCheck(passphrase);
        await _prefs.savePassphraseCheck(check);
      }
    }
    notifyListeners();
  }

  /// Verifies the currently saved passphrase (or [candidate]) against the
  /// stored encrypted verification blob. Returns `null` if no check blob exists yet.
  Future<bool?> verifyPassphrase({String? candidate}) async {
    final check = await _prefs.loadPassphraseCheck();
    if (check == null || check.isEmpty) return null;
    final value = candidate ?? _passphrase;
    if (value == null || value.isEmpty) return false;
    return _crypto.verifyPassphraseCheck(check, value);
  }

  // -------------------- APP LOCK & TRASH RETENTION --------------------

  Future<void> setAppLockPin(String pin) async {
    final hash = await _crypto.hashPin(pin);
    await _prefs.saveAppLockPinHash(hash);
    await _prefs.saveAppLockEnabled(true);
    _hasAppLockPin = true;
    _appLockEnabled = true;
    _statusMessage = 'App Lock enabled.';
    notifyListeners();
  }

  Future<void> disableAppLock() async {
    await _prefs.saveAppLockEnabled(false);
    await _prefs.saveAppLockPinHash(null);
    _appLockEnabled = false;
    _hasAppLockPin = false;
    _statusMessage = 'App Lock disabled.';
    notifyListeners();
  }

  Future<void> setAppLockTimeoutSeconds(int seconds) async {
    final normalized = seconds == SecurePrefsService.appLockUntilDeviceLock
        ? SecurePrefsService.appLockUntilDeviceLock
        : seconds.clamp(0, 3600);
    _appLockTimeoutSeconds = normalized;
    await _prefs.saveAppLockTimeoutSeconds(normalized);
    notifyListeners();
  }

  Future<bool> verifyAppLockPin(String pin) async {
    final stored = await _prefs.loadAppLockPinHash();
    if (stored == null || stored.isEmpty) return true;
    return _crypto.verifyPin(pin, stored);
  }

  // -------------------- BIOMETRICS, VAULTS, NOTIFY & THROTTLE --------------------

  Future<bool> isBiometricAvailable() => _biometrics.isAvailable();

  Future<void> setBiometricUnlockEnabled(bool enabled) async {
    _biometricUnlockEnabled = enabled;
    await _prefs.saveBiometricUnlockEnabled(enabled);
    notifyListeners();
  }

  Future<bool> authenticateWithBiometrics({
    String reason = 'Unlock FerroGram',
  }) => _biometrics.authenticate(reason: reason);

  Future<void> setDesktopNotificationsEnabled(bool enabled) async {
    _desktopNotify.enabled = enabled;
    await _prefs.saveDesktopNotificationsEnabled(enabled);
    notifyListeners();
  }

  Future<void> updateTransferScheduleConfig(TransferScheduleConfig next) async {
    _bandwidthLimiter.updateConfig(next);
    await Future.wait([
      _prefs.saveMaxUploadBytesPerSec(next.maxUploadBytesPerSec),
      _prefs.saveMaxDownloadBytesPerSec(next.maxDownloadBytesPerSec),
      _prefs.saveTransferScheduleEnabled(next.scheduleEnabled),
      _prefs.saveTransferScheduleStartHour(next.startHour),
      _prefs.saveTransferScheduleEndHour(next.endHour),
    ]);
    notifyListeners();
  }

  Future<void> enableFolderVault(
    String folderId,
    String passphrase, {
    int autoLockMinutes = 5,
  }) async {
    await _vaultService.enableVault(
      folderId,
      passphrase,
      autoLockMinutes: autoLockMinutes,
    );
    await _prefs.saveVaultFoldersJson(_vaultService.encodeToJson());
    _statusMessage = 'Folder locked as Vault.';
    notifyListeners();
  }

  Future<bool> unlockFolderVault(String folderId, String passphrase) async {
    final ok = await _vaultService.unlock(folderId, passphrase);
    if (ok) notifyListeners();
    return ok;
  }

  void lockFolderVault(String folderId) {
    _vaultService.lock(folderId);
    notifyListeners();
  }

  void lockAllVaults() {
    _vaultService.lockAll();
    notifyListeners();
  }

  Future<void> removeFolderVault(String folderId) async {
    _vaultService.removeVault(folderId);
    await _prefs.saveVaultFoldersJson(_vaultService.encodeToJson());
    _statusMessage = 'Vault lock removed from folder.';
    notifyListeners();
  }

  Future<void> _awaitTransferSchedule(TransferTask task) async {
    while (!_bandwidthLimiter.isWithinSchedule() && !task.control.isCancelled) {
      final delay = _bandwidthLimiter.delayUntilNextWindow();
      task.detail =
          'Scheduled · starts at ${_bandwidthLimiter.config.windowLabel}';
      _notifyTransferProgress();
      final step = delay.inSeconds > 30 ? const Duration(seconds: 30) : delay;
      if (step <= Duration.zero) break;
      await Future<void>.delayed(step);
      await task.control.checkpoint();
    }
  }

  Future<void> setTrashRetentionDays(int days) async {
    final clamped = days.clamp(0, 365);
    _trashRetentionDays = clamped;
    await _prefs.saveTrashRetentionDays(clamped);
    notifyListeners();
    if (clamped > 0) {
      unawaited(purgeExpiredTrash());
    }
  }

  Future<int> purgeExpiredTrash() async {
    _lastTrashPurgeAt = DateTime.now().toUtc();
    if (_trashRetentionDays <= 0 || _disposed || _authStep != AuthStep.ready) {
      return 0;
    }
    try {
      final cutoff = DateTime.now().toUtc().subtract(
        Duration(days: _trashRetentionDays),
      );
      final expired = await _db.listExpiredTrashed(cutoff);
      if (expired.isEmpty) return 0;
      await deleteItemsForever(expired, deleteRemote: isConnected);
      _statusMessage =
          'Auto-emptied ${expired.length} expired ${expired.length == 1 ? 'item' : 'items'} from Trash.';
      notifyListeners();
      return expired.length;
    } catch (_) {
      return 0;
    }
  }

  // -------------------- AUTH & ONBOARDING --------------------

  void submitApiCredentials({required int apiId, required String apiHash}) {
    final trimmedHash = apiHash.trim();
    _pendingApiId = apiId;
    _pendingApiHash = trimmedHash;
    _error = null;
    _authStep = AuthStep.phone;
    notifyListeners();
    // Pre-connect and run the DH handshake while the user types their phone number.
    _telegram.prewarmForLogin(apiId: apiId, apiHash: trimmedHash);
  }

  void backToCredentials() {
    _error = null;
    _authStep = AuthStep.credentials;
    notifyListeners();
  }

  Future<void> startPhoneLogin({required String phoneNumber}) async {
    final apiId = _pendingApiId;
    final apiHash = _pendingApiHash;
    if (apiId == null || apiHash == null || apiHash.isEmpty) {
      _error = 'Please enter your API ID and API Hash first.';
      _authStep = AuthStep.credentials;
      notifyListeners();
      return;
    }

    _busy = true;
    _error = null;
    notifyListeners();

    try {
      final initialDc = TelegramService.inferDcForPhone(phoneNumber);
      final baseSession = TelegramSessionData(
        apiId: apiId,
        apiHash: apiHash,
        dcId: initialDc,
        dcIp: TelegramService.defaultDcIps[initialDc]!,
        dcPort: 443,
      );
      _session = await _telegram.sendLoginCode(
        session: baseSession,
        phoneNumber: phoneNumber,
      );
      _authStep = AuthStep.code;
    } catch (e) {
      _error = e.toString();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> submitLoginCode(String code) async {
    _busy = true;
    _error = null;
    notifyListeners();

    try {
      final updated = await _telegram.verifyLoginCode(code);
      _session = updated;
      await _prefs.saveSession(updated);
      await _ensureDefaultChannelAndOpenDrive(alreadyConnected: true);
    } on TelegramTwoFactorRequiredException catch (e) {
      _twoFactorHint = e.hint;
      _authStep = AuthStep.password;
    } catch (e) {
      _error = e.toString();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> submitTwoFactorPassword(String password) async {
    _busy = true;
    _error = null;
    notifyListeners();

    try {
      final updated = await _telegram.verifyTwoFactorPassword(password);
      _session = updated;
      await _prefs.saveSession(updated);
      await _ensureDefaultChannelAndOpenDrive(alreadyConnected: true);
    } catch (e) {
      _error = e.toString();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> _ensureDefaultChannelAndOpenDrive({
    required bool alreadyConnected,
  }) async {
    _authStep = AuthStep.channelSelect;
    notifyListeners();

    if (!alreadyConnected) {
      await _ensureConnected();
    }
    final channel = await _telegram.ensureDefaultStorageChannel();
    await _bindStorageChannel(channel);
  }

  Future<void> _bindStorageChannel(StorageChannel channel) async {
    final current = _session;
    if (current == null) {
      throw TelegramAuthException('Session missing.');
    }
    final updated = current.copyWith(
      channel: channel,
      clearIndexMessageId: true,
    );
    _session = updated;
    await _prefs.saveSession(updated);
    _authStep = AuthStep.ready;
    _currentFolderId = null;
    _activeView = DriveView.myDrive;
    _breadcrumbs = const [BreadcrumbEntry(id: null, name: 'My Drive')];
    await _reloadItems();

    // Auto-restore the latest pinned index if this FerroGramDrive channel already has one.
    try {
      final snapshot = await _telegram.pullLatestIndexSnapshot(
        channel: channel,
        passphrase: _passphrase,
      );
      if (snapshot != null) {
        await _db.replaceAll(snapshot.items);
        final withIdx = updated.copyWith(indexMessageId: snapshot.messageId);
        _session = withIdx;
        await _prefs.saveSession(withIdx);
        await _reloadItems();
        _statusMessage =
            'Restored ${snapshot.items.length} items from "${channel.title}".';
      }
    } catch (e) {
      _statusMessage = 'Connected to "${channel.title}" ($e)';
    }
  }

  Future<void> retryDefaultChannelSetup() async {
    _busy = true;
    _error = null;
    notifyListeners();
    try {
      await _ensureDefaultChannelAndOpenDrive(alreadyConnected: false);
    } catch (e) {
      _error = e.toString();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  void restartAuth() {
    _pendingReset();
    _pendingApiId = null;
    _pendingApiHash = null;
    _authStep = AuthStep.credentials;
    _twoFactorHint = null;
    _error = null;
    notifyListeners();
  }

  Future<void> _pendingReset() async {
    await _telegram.disconnect();
  }

  void _cancelAllActiveTransfers() {
    for (final t in _transfers) {
      if (t.isActive) {
        t.control.cancel();
        t.status = TransferStatus.cancelled;
        t.detail = 'Cancelled';
      }
    }
    while (_transferWaiters.isNotEmpty) {
      final w = _transferWaiters.removeFirst();
      if (!w.isCompleted) w.complete();
    }
    while (_encryptedChunkWaiters.isNotEmpty) {
      final w = _encryptedChunkWaiters.removeFirst();
      if (!w.isCompleted) w.complete();
    }
  }

  Future<void> logOut() async {
    if (_mcpServerEnabled || _mcpServer.isRunning) {
      await setMcpServerEnabled(false);
    }
    _sessionGeneration++;
    _busy = true;
    _autoPushTimer?.cancel();
    _periodicSyncTimer?.cancel();
    _pendingAutoPush = false;
    _autoPushFirstPendingAt = null;
    _autoPushRetries = 0;
    _cancelAllActiveTransfers();
    notifyListeners();
    try {
      await _telegram.logOut();
      await _prefs.clearSession();
      await _db.clearAll();
      _thumbnailCache.clear();
      _thumbnailChecked.clear();
      _thumbnailRetryCounts.clear();
      _thumbnailQueue.clear();
      _cacheInFlight.clear();
      _session = null;
      _pendingApiId = null;
      _pendingApiHash = null;
      _items = const [];
      _totalBytes = 0;
      _currentFolderId = null;
      _breadcrumbs = const [BreadcrumbEntry(id: null, name: 'My Drive')];
      _transfers.clear();
      _authStep = AuthStep.credentials;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  // -------------------- NAVIGATION & INDEX --------------------

  void _notifyTransferProgress() {
    if (_disposed) return;
    final now = DateTime.now();
    final elapsedMs = now.difference(_lastProgressEmit).inMilliseconds;
    if (elapsedMs >= 120) {
      _lastProgressEmit = now;
      _pendingProgressTick = false;
      transfersTick.value++;
      return;
    }
    if (_pendingProgressTick) return;
    _pendingProgressTick = true;
    _transferProgressThrottle?.cancel();
    final waitMs = (120 - elapsedMs).clamp(0, 120);
    _transferProgressThrottle = Timer(Duration(milliseconds: waitMs), () {
      _pendingProgressTick = false;
      if (_disposed) return;
      _lastProgressEmit = DateTime.now();
      transfersTick.value++;
    });
  }

  void _notifyTransferCompleted(TransferTask task) {
    if (_disposed) return;
    final title = task.direction == TransferDirection.upload
        ? 'Upload complete'
        : 'Download complete';
    unawaited(_background.notifyCompleted(title: title, text: task.fileName));
  }

  /// Synchronous check used by tiles so rebuilds don't queue duplicate
  /// post-frame thumbnail callbacks for items already checked or queued.
  bool isThumbnailChecked(DriveItem item) =>
      _thumbnailChecked.contains(item.id);

  void _scheduleReloadItems({
    Duration delay = const Duration(milliseconds: 280),
  }) {
    if (_disposed) return;
    _reloadDebounce?.cancel();
    _reloadDebounce = Timer(delay, () {
      if (_disposed) return;
      unawaited(_reloadItems().catchError((Object _) {}));
    });
  }

  Future<void> _reloadItems({bool refreshStats = true}) async {
    if (_disposed) return;
    final gen = ++_reloadGeneration;
    final List<DriveItem> rawItems;
    final view = _activeView;
    switch (view) {
      case DriveView.trash:
        rawItems = await _db.listTrashedTopLevel(query: _searchQuery);
      case DriveView.starred:
        rawItems = await _db.listStarred(query: _searchQuery);
      case DriveView.recent:
        rawItems = await _db.listRecent(limit: 100, query: _searchQuery);
      case DriveView.offline:
        rawItems = await _db.listPinnedOffline(query: _searchQuery);
      case DriveView.myDrive:
        if (_activeTag != null && _activeTag!.isNotEmpty) {
          _searchSnippets = const {};
          rawItems = await _db.listByTag(_activeTag!);
        } else if (_searchQuery.trim().isNotEmpty) {
          final matches = await _db.search(_searchQuery);
          if (_contentSearchEnabled) {
            await _refreshCachedContentIndex();
            final byId = {for (final item in matches) item.id: item};
            final nextSnippets = <String, String>{};
            final hits = await _db.searchCachedContentRanked(_searchQuery);
            for (final hit in hits) {
              byId.putIfAbsent(hit.item.id, () => hit.item);
              if (hit.snippet != null && hit.snippet!.trim().isNotEmpty) {
                nextSnippets[hit.item.id] = hit.snippet!;
              }
            }
            _searchSnippets = nextSnippets;
            rawItems = byId.values.toList();
          } else {
            _searchSnippets = const {};
            rawItems = matches;
          }
        } else if (_activeFilter != DriveFilter.all) {
          _searchSnippets = const {};
          // SQL-filtered and capped so drives with 10k–50k+ files stay instant.
          rawItems = await _db.listActiveFilesFiltered(
            filter: _activeFilter,
            sortField: _sortField,
            sortAscending: _sortAscending,
            limit: 500,
          );
        } else {
          _searchSnippets = const {};
          rawItems = await _db.listChildren(_currentFolderId);
        }
    }
    final skipInMemoryFilter =
        view == DriveView.myDrive &&
        _activeTag == null &&
        _searchQuery.trim().isEmpty &&
        _activeFilter != DriveFilter.all;
    final tagFiltered = (_activeTag != null && _activeTag!.isNotEmpty)
        ? rawItems
              .where(
                (i) => i.tags.any(
                  (t) => t.toLowerCase() == _activeTag!.toLowerCase(),
                ),
              )
              .toList()
        : rawItems;
    final qLower = _searchQuery.trim().toLowerCase();
    final searchFiltered = (_activeTag != null && qLower.isNotEmpty)
        ? tagFiltered
              .where(
                (i) =>
                    i.name.toLowerCase().contains(qLower) ||
                    i.tags.any((t) => t.toLowerCase().contains(qLower)),
              )
              .toList()
        : tagFiltered;
    final nextItems = (view == DriveView.trash || skipInMemoryFilter)
        ? searchFiltered
        : applyFilterAndSort(
            searchFiltered,
            filter: _activeFilter,
            sortField: _sortField,
            sortAscending: _sortAscending,
            preserveRecentOrder: view == DriveView.recent,
          );
    if (_disposed || gen != _reloadGeneration) return;
    _items = nextItems;
    _continueWatchingItems = await _db.listContinueWatching();
    if (_disposed || gen != _reloadGeneration) return;
    if (refreshStats) {
      final activeFiles = await _db.listActiveFilesForStats();
      final nextTrashCount = await _db.trashCount();
      final nextStarredCount = await _db.starredCount();
      final nextOfflineCount = await _db.offlineCount();
      final nextTags = await _db.listAllTags();
      final breakdown = activeFiles.length >= 500
          ? await Isolate.run(() => StorageBreakdown.fromFiles(activeFiles))
          : StorageBreakdown.fromFiles(activeFiles);
      if (_disposed || gen != _reloadGeneration) return;
      _storageBreakdown = breakdown;
      _totalBytes = breakdown.totalBytes;
      _trashCount = nextTrashCount;
      _starredCount = nextStarredCount;
      _offlineCount = nextOfflineCount;
      _availableTags = nextTags;
      if (_activeTag != null &&
          !nextTags.any((t) => t.toLowerCase() == _activeTag!.toLowerCase())) {
        _activeTag = null;
      }
    }
    notifyListeners();
  }

  Future<void> setSort(DriveSortField field, {bool? ascending}) async {
    final nextAsc =
        ascending ??
        (field == _sortField
            ? !_sortAscending
            : (field == DriveSortField.updatedAt || field == DriveSortField.size
                  ? false
                  : true));
    if (_sortField == field && _sortAscending == nextAsc) return;
    _sortField = field;
    _sortAscending = nextAsc;
    await _prefs.saveSortField(field);
    await _prefs.saveSortAscending(nextAsc);
    await _reloadItems(refreshStats: false);
  }

  Future<void> setFilter(DriveFilter filter) async {
    if (_activeFilter == filter) return;
    _activeFilter = filter;
    await _reloadItems(refreshStats: false);
  }

  Future<void> setTagFilter(String? tag) async {
    final normalized = (tag == null || tag.trim().isEmpty) ? null : tag.trim();
    if (_activeTag == normalized) return;
    _activeTag = normalized;
    if (normalized != null && _activeView != DriveView.myDrive) {
      _activeView = DriveView.myDrive;
      _currentFolderId = null;
      _breadcrumbs = const [BreadcrumbEntry(id: null, name: 'My Drive')];
    }
    await _reloadItems(refreshStats: false);
  }

  Future<void> setItemTags(DriveItem item, List<String> tags) async {
    final normalized = DriveItem.normalizeTags(tags);
    final updated = item.copyWith(
      tags: normalized,
      updatedAt: DateTime.now().toUtc(),
    );
    await _db.upsert(updated);
    _statusMessage = normalized.isEmpty
        ? 'Cleared tags on "${item.name}"'
        : 'Updated tags on "${item.name}"';
    _scheduleAutoPush();
    await _reloadItems();
  }

  Future<void> setFolderColor(DriveItem folder, String? colorHex) async {
    if (!folder.isFolder) return;
    final clean = (colorHex == null || colorHex.trim().isEmpty)
        ? null
        : colorHex.trim().toUpperCase();
    final updated = folder.copyWith(
      colorHex: clean,
      clearColorHex: clean == null,
      updatedAt: DateTime.now().toUtc(),
    );
    await _db.upsert(updated);
    _statusMessage = clean == null
        ? 'Reset color for "${folder.name}"'
        : 'Updated color for "${folder.name}"';
    _scheduleAutoPush();
    await _reloadItems();
  }

  // -------------------- MULTI-CHANNEL WORKSPACES --------------------

  Future<List<StorageChannel>> listAvailableChannels() async {
    await _ensureConnected();
    return _telegram.listChannels();
  }

  Future<StorageChannel> createWorkspaceChannel(String title) async {
    await _ensureConnected();
    return _telegram.createStorageChannel(title: title.trim());
  }

  /// Switches the active private Telegram storage channel (workspace) without
  /// logging out, resetting the local index/cache and syncing from the new channel.
  Future<bool> switchStorageChannel(StorageChannel target) async {
    final current = _session;
    if (current == null) return false;
    if (current.channel?.id == target.id) return true;
    if (_transfers.any((t) => t.isActive)) {
      _error = 'Wait for active transfers to finish or cancel them before switching channels.';
      notifyListeners();
      return false;
    }

    _busy = true;
    _error = null;
    notifyListeners();
    try {
      _autoPushTimer?.cancel();
      _pendingAutoPush = false;
      _autoPushFirstPendingAt = null;
      _sessionGeneration++;
      _clearPendingThumbnailQueue();
      _thumbnailCache.clear();
      _thumbnailChecked.clear();

      final updatedSession = current.copyWith(channel: target);
      _session = updatedSession;
      await _prefs.saveSession(updatedSession);

      _activeView = DriveView.myDrive;
      _activeFilter = DriveFilter.all;
      _activeTag = null;
      _searchQuery = '';
      _currentFolderId = null;
      _breadcrumbs = const [BreadcrumbEntry(id: null, name: 'My Drive')];
      _availableTags = const [];
      await _db.clearAll();
      await _reloadItems();

      await syncFromTelegramIfNewer(manual: true);
      _statusMessage = 'Switched workspace to "${target.title}"';
      return true;
    } catch (e) {
      _error = 'Could not switch channel: $e';
      return false;
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> setDeduplicateUploads(bool enabled) async {
    if (_deduplicateUploads == enabled) return;
    _deduplicateUploads = enabled;
    await _prefs.saveDeduplicateUploads(enabled);
    notifyListeners();
  }

  Future<void> openMyDrive() async {
    _clearPendingThumbnailQueue();
    _activeView = DriveView.myDrive;
    _searchDebounce?.cancel();
    _searchQuery = '';
    _currentFolderId = null;
    _breadcrumbs = const [BreadcrumbEntry(id: null, name: 'My Drive')];
    await _reloadItems(refreshStats: false);
  }

  Future<void> openRecent() async {
    _clearPendingThumbnailQueue();
    _activeView = DriveView.recent;
    _activeFilter = DriveFilter.all;
    _sortField = DriveSortField.updatedAt;
    _sortAscending = false;
    _searchDebounce?.cancel();
    _searchQuery = '';
    _currentFolderId = null;
    _breadcrumbs = const [BreadcrumbEntry(id: null, name: 'Recent')];
    await _reloadItems(refreshStats: false);
  }

  Future<void> openStarred() async {
    _clearPendingThumbnailQueue();
    _activeView = DriveView.starred;
    _activeFilter = DriveFilter.all;
    _searchDebounce?.cancel();
    _searchQuery = '';
    _currentFolderId = null;
    _breadcrumbs = const [BreadcrumbEntry(id: null, name: 'Starred')];
    await _reloadItems(refreshStats: false);
  }

  Future<void> openOffline() async {
    _clearPendingThumbnailQueue();
    _activeView = DriveView.offline;
    _activeFilter = DriveFilter.all;
    _searchDebounce?.cancel();
    _searchQuery = '';
    _currentFolderId = null;
    _breadcrumbs = const [BreadcrumbEntry(id: null, name: 'Available Offline')];
    await _reloadItems(refreshStats: false);
  }

  Future<void> openTrash() async {
    _clearPendingThumbnailQueue();
    _activeView = DriveView.trash;
    _activeFilter = DriveFilter.all;
    _searchDebounce?.cancel();
    _searchQuery = '';
    _currentFolderId = null;
    _breadcrumbs = const [BreadcrumbEntry(id: null, name: 'Trash')];
    await _reloadItems(refreshStats: false);
  }

  Future<void> openFolder(DriveItem folder) async {
    if (!folder.isFolder || viewingTrash) return;
    _clearPendingThumbnailQueue();
    if (_activeView != DriveView.myDrive) {
      _activeView = DriveView.myDrive;
      _breadcrumbs = [
        const BreadcrumbEntry(id: null, name: 'My Drive'),
        BreadcrumbEntry(id: folder.id, name: folder.name),
      ];
    } else {
      _breadcrumbs = [
        ..._breadcrumbs,
        BreadcrumbEntry(id: folder.id, name: folder.name),
      ];
    }
    _activeFilter = DriveFilter.all;
    _searchDebounce?.cancel();
    _searchQuery = '';
    _currentFolderId = folder.id;
    await _reloadItems(refreshStats: false);
  }

  Future<void> navigateToBreadcrumb(int index) async {
    if (viewingTrash) {
      await openTrash();
      return;
    }
    if (_activeView != DriveView.myDrive) {
      await _reloadItems(refreshStats: false);
      return;
    }
    if (_breadcrumbs.isEmpty || index < 0 || index >= _breadcrumbs.length) {
      return;
    }
    _clearPendingThumbnailQueue();
    _searchDebounce?.cancel();
    _searchQuery = '';
    _breadcrumbs = _breadcrumbs.sublist(0, index + 1);
    _currentFolderId = _breadcrumbs.last.id;
    await _reloadItems(refreshStats: false);
  }

  Future<void> toggleStar(DriveItem item) async {
    final next = !item.starred;
    await _db.setStarred(item.id, next);
    _statusMessage = next
        ? 'Added "${item.name}" to Starred'
        : 'Removed "${item.name}" from Starred';
    _scheduleAutoPush();
    await _reloadItems();
  }

  Future<void> setStarredMultiple(List<DriveItem> items, bool starred) async {
    if (items.isEmpty) return;
    for (final item in items) {
      await _db.setStarred(item.id, starred);
    }
    _statusMessage = starred
        ? 'Starred ${items.length} ${items.length == 1 ? 'item' : 'items'}'
        : 'Removed ${items.length} ${items.length == 1 ? 'item' : 'items'} from Starred';
    _scheduleAutoPush();
    await _reloadItems();
  }

  Future<void> trashDuplicateExtras() async {
    final extras = <DriveItem>[];
    for (final group in _storageBreakdown.duplicateGroups) {
      extras.addAll(group.extras);
    }
    if (extras.isEmpty) return;
    await moveItemsToTrash(extras);
    _statusMessage =
        'Moved ${extras.length} duplicate ${extras.length == 1 ? 'file' : 'files'} to Trash';
    notifyListeners();
  }

  Future<void> setSearchQuery(String query) async {
    _searchQuery = query;
    _searchDebounce?.cancel();
    if (query.trim().isEmpty) {
      await _reloadItems(refreshStats: false);
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 200), () {
      _reloadItems(refreshStats: false);
    });
  }

  Future<void> setContentSearchEnabled(bool enabled) async {
    if (_contentSearchEnabled == enabled) return;
    _contentSearchEnabled = enabled;
    if (enabled) {
      _lastContentIndexRefresh = null;
      _contentIndexRefreshing = true;
      notifyListeners();
      try {
        await _refreshCachedContentIndex(force: true);
      } catch (error) {
        _error = 'Could not index cached file contents: $error';
      } finally {
        _contentIndexRefreshing = false;
      }
    }
    await _reloadItems(refreshStats: false);
  }

  Future<void> refreshCachedContentIndex() async {
    _contentIndexRefreshing = true;
    notifyListeners();
    try {
      _lastContentIndexRefresh = null;
      await _refreshCachedContentIndex(force: true);
      _statusMessage = 'Updated the cached content search index.';
    } catch (error) {
      _error = 'Could not index cached file contents: $error';
    } finally {
      _contentIndexRefreshing = false;
    }
    await _reloadItems(refreshStats: false);
  }

  Future<void> _refreshCachedContentIndex({bool force = false}) async {
    final inFlight = _contentIndexRefreshFuture;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    final lastRefresh = _lastContentIndexRefresh;
    if (!force &&
        lastRefresh != null &&
        DateTime.now().difference(lastRefresh) < const Duration(seconds: 30)) {
      return;
    }
    final future = _cachedContentSearch.refresh(
      database: _db,
      items: await _db.listAll(),
    );
    _contentIndexRefreshFuture = future;
    try {
      await future;
      _lastContentIndexRefresh = DateTime.now();
    } finally {
      if (identical(_contentIndexRefreshFuture, future)) {
        _contentIndexRefreshFuture = null;
      }
    }
  }

  Future<List<DriveItem>> listAllFolders() => _db.listFolders();
  Future<List<DriveItem>> listStarredFolders() async =>
      (await _db.listStarred()).where((item) => item.isFolder).toList();
  Future<List<DriveItem>> loadGalleryItems() => _db.listGalleryMedia();

  Future<DriveItem?> createFolder(
    String name, {
    String? parentId,
    bool useCurrentFolder = true,
  }) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return null;
    final now = DateTime.now().toUtc();
    final folder = DriveItem(
      id: _uuid.v4(),
      parentId: useCurrentFolder ? _currentFolderId : parentId,
      name: trimmed,
      type: DriveItemType.folder,
      createdAt: now,
      updatedAt: now,
    );
    await _db.upsert(folder);
    await _reloadItems();
    _statusMessage = 'Created folder "$trimmed"';
    _scheduleAutoPush();
    notifyListeners();
    return folder;
  }

  Future<void> renameItem(DriveItem item, String newName) async {
    final trimmed = newName.trim();
    if (trimmed.isEmpty || trimmed == item.name) return;
    final updated = item.copyWith(
      name: trimmed,
      updatedAt: DateTime.now().toUtc(),
    );
    await _db.upsert(updated);
    await _reloadItems();
    _scheduleAutoPush();
  }

  Future<void> moveItem(DriveItem item, String? newParentId) async {
    await moveItems([item], newParentId);
  }

  /// Returns all item IDs contained in [items] and any nested subfolders.
  Future<Set<String>> collectSubtreeIds(Iterable<DriveItem> items) async {
    final ids = <String>{};
    for (final item in items) {
      ids.add(item.id);
      if (item.isFolder) {
        final subtree = await _db.collectSubtree(item.id);
        for (final node in subtree) {
          ids.add(node.id);
        }
      }
    }
    return ids;
  }

  /// Moves multiple items to [newParentId] in one DB update and one index sync,
  /// preventing folders from being moved into themselves or their descendants.
  Future<void> moveItems(List<DriveItem> items, String? newParentId) async {
    if (items.isEmpty) return;
    final blockedIds = newParentId == null
        ? const <String>{}
        : await collectSubtreeIds(items.where((i) => i.isFolder));

    if (newParentId != null && blockedIds.contains(newParentId)) {
      _error = 'Cannot move a folder into itself or one of its subfolders.';
      notifyListeners();
      return;
    }

    final now = DateTime.now().toUtc();
    var moved = 0;
    for (final item in items) {
      if (item.parentId == newParentId || item.id == newParentId) continue;
      final updated = item.copyWith(
        parentId: newParentId,
        clearParentId: newParentId == null,
        updatedAt: now,
      );
      await _db.upsert(updated);
      moved++;
    }
    if (moved > 0) {
      await _reloadItems();
      if (items.length > 1) {
        _statusMessage = 'Moved $moved ${moved == 1 ? 'item' : 'items'}';
      }
      _scheduleAutoPush();
      notifyListeners();
    }
  }

  /// Moves [item] (and any nested children if it is a folder) to Trash
  /// without deleting files from the Telegram channel yet.
  Future<void> moveToTrash(DriveItem item) async {
    await moveItemsToTrash([item]);
  }

  /// Moves multiple items (and any nested children) to Trash in a single batch.
  Future<void> moveItemsToTrash(List<DriveItem> items) async {
    if (items.isEmpty) return;
    _busy = true;
    _error = null;
    notifyListeners();

    try {
      final ids = await collectSubtreeIds(items);
      await _db.markTrashed(ids, DateTime.now().toUtc());
      await _reloadItems();
      _statusMessage = items.length == 1
          ? 'Moved "${items.first.name}" to Trash'
          : 'Moved ${items.length} items to Trash';
      _scheduleAutoPush();
    } catch (e) {
      _error = e.toString();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Restores [item] (and any nested children) from Trash back to Drive.
  /// If the original parent folder is missing or still in Trash, restores to root.
  Future<void> restoreItem(DriveItem item) async {
    await restoreItems([item]);
  }

  /// Restores multiple items (and any nested children) from Trash in a single batch.
  Future<void> restoreItems(List<DriveItem> items) async {
    if (items.isEmpty) return;
    _busy = true;
    _error = null;
    notifyListeners();

    try {
      var anyToRoot = false;
      for (final item in items) {
        final subtree = await _db.collectSubtree(item.id);
        var clearRootParent = false;
        if (item.parentId != null) {
          final parent = await _db.getById(item.parentId!);
          if (parent == null || parent.isTrashed) {
            clearRootParent = true;
            anyToRoot = true;
          }
        }
        await _db.restoreFromTrash(
          subtree.map((e) => e.id),
          rootId: item.id,
          clearRootParent: clearRootParent,
        );
      }
      await _reloadItems();
      if (items.length == 1) {
        _statusMessage = anyToRoot
            ? 'Restored "${items.first.name}" to My Drive'
            : 'Restored "${items.first.name}"';
      } else {
        _statusMessage = anyToRoot
            ? 'Restored ${items.length} items (some placed in My Drive)'
            : 'Restored ${items.length} items';
      }
      _scheduleAutoPush();
    } catch (e) {
      _error = e.toString();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Permanently deletes [item] (and nested children) from both SQLite and Telegram.
  Future<void> deleteItem(DriveItem item, {bool deleteRemote = true}) async {
    await deleteItemsForever([item], deleteRemote: deleteRemote);
  }

  /// Permanently deletes multiple items (and nested children) in one batch.
  Future<void> deleteItemsForever(
    List<DriveItem> items, {
    bool deleteRemote = true,
  }) async {
    if (items.isEmpty) return;
    _busy = true;
    _error = null;
    notifyListeners();

    try {
      final seen = <String>{};
      final toDelete = <DriveItem>[];
      for (final item in items) {
        final subtree = await _db.collectSubtree(item.id);
        for (final node in subtree) {
          if (seen.add(node.id)) {
            toDelete.add(node);
          }
        }
      }
      if (deleteRemote) {
        await _deleteRemoteChunks(toDelete);
      }
      for (final node in toDelete) {
        _thumbnailCache.remove(node.id);
        _thumbnailChecked.remove(node.id);
        if (node.pinnedOffline) {
          unawaited(_removeOfflineFile(node));
        }
      }
      await _db.deleteByIds(toDelete.map((e) => e.id));
      await _db.recordTombstones(toDelete.map((e) => e.id));
      await _reloadItems();
      _statusMessage = items.length == 1
          ? 'Permanently deleted "${items.first.name}"'
          : 'Permanently deleted ${items.length} items';
      _scheduleAutoPush();
    } catch (e) {
      _error = e.toString();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  /// Permanently deletes every item currently in Trash from SQLite and Telegram.
  Future<void> emptyTrash() async {
    _busy = true;
    _error = null;
    notifyListeners();

    try {
      final trashed = await _db.listAllTrashed();
      if (trashed.isEmpty) {
        _statusMessage = 'Trash is already empty';
        return;
      }
      await _deleteRemoteChunks(trashed);
      for (final node in trashed) {
        _thumbnailCache.remove(node.id);
        _thumbnailChecked.remove(node.id);
        if (node.pinnedOffline) {
          unawaited(_removeOfflineFile(node));
        }
      }
      await _db.deleteByIds(trashed.map((e) => e.id));
      await _db.recordTombstones(trashed.map((e) => e.id));
      await _reloadItems();
      _statusMessage = 'Emptied Trash';
      _scheduleAutoPush();
    } catch (e) {
      _error = e.toString();
    } finally {
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> _deleteRemoteChunks(List<DriveItem> items) async {
    final channel = _session?.channel;
    if (channel == null) return;
    final deletedIds = items.map((e) => e.id).toSet();
    final stillReferenced = await _db.collectReferencedMessageIds(
      excludeItemIds: deletedIds,
    );
    final msgIds = <int>{};
    for (final node in items) {
      for (final chunk in node.chunks) {
        if (!stillReferenced.contains(chunk.messageId)) {
          msgIds.add(chunk.messageId);
        }
      }
    }
    if (msgIds.isNotEmpty) {
      await _ensureConnected();
      try {
        await _telegram.deleteChannelMessages(
          channel: channel,
          messageIds: msgIds.toList(),
        );
      } catch (e) {
        // Don't block local deletion & index sync if some messages were already
        // removed manually from the Telegram channel.
        debugPrint('[FerroGram] Remote chunk delete warning: $e');
      }
    }
  }

  // -------------------- UPLOAD & DOWNLOAD --------------------

  Future<bool> uploadLocalFile(
    String filePath, {
    String? parentId,
    bool useCurrentFolder = true,
    bool emitStatus = true,
    DuplicateConflictResolver? onConflict,
  }) async {
    final channel = _session?.channel;
    if (channel == null) {
      _error = 'No Telegram storage channel selected.';
      notifyListeners();
      return false;
    }

    final file = File(filePath);
    if (!await file.exists()) {
      _error = 'Selected file does not exist.';
      notifyListeners();
      return false;
    }

    final targetParentId = useCurrentFolder ? _currentFolderId : parentId;
    final originalName = p.basename(filePath);
    var effectiveName = originalName;
    DriveItem? itemToReplace;

    final existing = await _db.findChildByName(targetParentId, originalName);
    if (existing != null) {
      if (onConflict != null) {
        final suggested = await _db.generateUniqueName(
          targetParentId,
          originalName,
          isFolder: false,
        );
        final folderLabel = await _folderLabel(targetParentId);
        final resolution = await onConflict(existing, suggested, folderLabel);
        switch (resolution) {
          case DuplicateResolution.skip:
            if (emitStatus) {
              _statusMessage = 'Skipped "$originalName"';
              notifyListeners();
            }
            return false;
          case DuplicateResolution.rename:
            effectiveName = suggested;
          case DuplicateResolution.overwrite:
            itemToReplace = existing;
        }
      } else {
        effectiveName = await _db.generateUniqueName(
          targetParentId,
          originalName,
          isFolder: false,
        );
      }
    }

    return _uploadPreparedFile(
      filePath,
      effectiveName: effectiveName,
      targetParentId: targetParentId,
      itemToReplace: itemToReplace,
      emitStatus: emitStatus,
    );
  }

  /// Uploads a batch of local files concurrently (bounded by
  /// [maxConcurrentTransfers]). Conflict prompts run sequentially up front so
  /// dialogs never stack on top of each other, while approved uploads stream in
  /// parallel immediately.
  Future<({int succeeded, int failed, int skipped})> uploadLocalFiles(
    List<String> filePaths, {
    String? parentId,
    bool useCurrentFolder = true,
    bool emitStatus = true,
    DuplicateConflictResolver? onConflict,
  }) async {
    if (filePaths.isEmpty) return (succeeded: 0, failed: 0, skipped: 0);
    if (filePaths.length == 1) {
      final ok = await uploadLocalFile(
        filePaths.first,
        parentId: parentId,
        useCurrentFolder: useCurrentFolder,
        emitStatus: emitStatus,
        onConflict: onConflict,
      );
      return (succeeded: ok ? 1 : 0, failed: ok ? 0 : 1, skipped: 0);
    }

    final targetParentId = useCurrentFolder ? _currentFolderId : parentId;
    final prepared =
        <({String path, String effectiveName, DriveItem? replaceItem})>[];
    // Load existing folder children ONCE into a map instead of running N SQLite
    // queries when dropping dozens or hundreds of files.
    final existingChildren = await _db.listChildren(targetParentId);
    final existingByLower = <String, DriveItem>{
      for (final child in existingChildren) child.name.toLowerCase(): child,
    };
    final takenLower = Set<String>.from(existingByLower.keys);
    String? cachedFolderLabel;
    var skipped = 0;

    String pickUniqueLocal(String desiredName) {
      if (!takenLower.contains(desiredName.toLowerCase())) return desiredName;
      final dot = desiredName.lastIndexOf('.');
      final stem = dot > 0 ? desiredName.substring(0, dot) : desiredName;
      final ext = dot > 0 ? desiredName.substring(dot) : '';
      var counter = 1;
      while (true) {
        final candidate = '$stem ($counter)$ext';
        if (!takenLower.contains(candidate.toLowerCase())) return candidate;
        counter++;
      }
    }

    for (final filePath in filePaths) {
      final originalName = p.basename(filePath);
      final lower = originalName.toLowerCase();
      final existing = existingByLower[lower];
      if (existing != null) {
        if (onConflict != null) {
          final suggested = pickUniqueLocal(originalName);
          cachedFolderLabel ??= await _folderLabel(targetParentId);
          final resolution = await onConflict(
            existing,
            suggested,
            cachedFolderLabel,
          );
          switch (resolution) {
            case DuplicateResolution.skip:
              skipped++;
              continue;
            case DuplicateResolution.rename:
              takenLower.add(suggested.toLowerCase());
              prepared.add((
                path: filePath,
                effectiveName: suggested,
                replaceItem: null,
              ));
            case DuplicateResolution.overwrite:
              takenLower.add(lower);
              prepared.add((
                path: filePath,
                effectiveName: originalName,
                replaceItem: existing,
              ));
          }
        } else {
          final unique = pickUniqueLocal(originalName);
          takenLower.add(unique.toLowerCase());
          prepared.add((
            path: filePath,
            effectiveName: unique,
            replaceItem: null,
          ));
        }
      } else {
        final effectiveName = pickUniqueLocal(originalName);
        takenLower.add(effectiveName.toLowerCase());
        prepared.add((
          path: filePath,
          effectiveName: effectiveName,
          replaceItem: null,
        ));
      }
    }

    if (prepared.isEmpty) {
      if (emitStatus && skipped > 0) {
        _statusMessage = 'Skipped $skipped ${skipped == 1 ? 'file' : 'files'}';
        notifyListeners();
      }
      return (succeeded: 0, failed: 0, skipped: skipped);
    }

    // Pre-create all queued TransferTasks in a single batch so dropping 69+
    // files triggers exactly ONE notifyListeners() and ONE foreground-service update.
    final tasks = <TransferTask>[];
    for (final entry in prepared) {
      tasks.add(
        TransferTask(
          id: _uuid.v4(),
          fileName: entry.effectiveName,
          direction: TransferDirection.upload,
          totalBytes: 0,
          status: TransferStatus.queued,
          detail: 'Queued…',
        ),
      );
    }
    _transfers.insertAll(0, tasks.reversed);
    _syncBackgroundService(force: true);
    notifyListeners();

    final futures = <Future<bool>>[];
    for (var i = 0; i < prepared.length; i++) {
      final entry = prepared[i];
      futures.add(
        _uploadPreparedFile(
          entry.path,
          effectiveName: entry.effectiveName,
          targetParentId: targetParentId,
          itemToReplace: entry.replaceItem,
          existingTask: tasks[i],
          emitStatus: false,
          coalesceReload: true,
        ),
      );
    }
    final results = await Future.wait(futures);
    final succeeded = results.where((ok) => ok).length;
    final failed = results.length - succeeded;

    _reloadDebounce?.cancel();
    await _reloadItems();

    if (emitStatus) {
      if (failed == 0 && skipped == 0) {
        _statusMessage =
            'Uploaded $succeeded ${succeeded == 1 ? 'file' : 'files'}';
      } else {
        final parts = <String>['$succeeded uploaded'];
        if (failed > 0) parts.add('$failed failed/cancelled');
        if (skipped > 0) parts.add('$skipped skipped');
        _statusMessage = parts.join(', ');
      }
      notifyListeners();
    }
    return (succeeded: succeeded, failed: failed, skipped: skipped);
  }

  Future<bool> _uploadPreparedFile(
    String filePath, {
    required String effectiveName,
    required String? targetParentId,
    DriveItem? itemToReplace,
    TransferTask? existingTask,
    bool emitStatus = true,
    bool coalesceReload = false,
  }) async {
    final channel = _session?.channel;
    if (channel == null) {
      if (existingTask != null) {
        existingTask.status = TransferStatus.failed;
        existingTask.detail = 'No channel selected';
      }
      _error = 'No Telegram storage channel selected.';
      notifyListeners();
      return false;
    }

    final inVault =
        targetParentId != null && _vaultService.isVaultFolder(targetParentId);
    final shouldEncrypt = (_encryptByDefault || inVault) && hasPassphrase;
    final mimeType = lookupMimeType(filePath) ?? 'application/octet-stream';

    final task =
        existingTask ??
        TransferTask(
          id: _uuid.v4(),
          fileName: effectiveName,
          direction: TransferDirection.upload,
          totalBytes: 0,
          status: TransferStatus.queued,
          detail: 'Queued…',
        );
    if (existingTask == null) {
      _transfers.insert(0, task);
      _syncBackgroundService(force: true);
      notifyListeners();
    }

    await _acquireTransferSlot();
    final uploadedMessageIds = <int>[];
    String? uploadKey;
    var resumeHadExistingChunks = false;

    try {
      await _awaitTransferSchedule(task);
      if (task.control.isCancelled) {
        throw const TransferCancelledException();
      }
      final file = File(filePath);
      if (!await file.exists()) {
        task.status = TransferStatus.failed;
        task.error = 'File does not exist.';
        task.detail = 'Missing';
        _error = 'Selected file does not exist: $effectiveName';
        _notifyTransferProgress();
        return false;
      }
      final fileSize = await file.length();
      task.totalBytes = fileSize;
      task.status = TransferStatus.running;
      task.detail = 'Checking fingerprint…';
      _syncBackgroundService();
      _notifyTransferProgress();

      String? contentSha256;
      try {
        contentSha256 = await CryptoService.sha256File(filePath);
      } catch (_) {
        contentSha256 = null;
      }

      if (_deduplicateUploads &&
          contentSha256 != null &&
          contentSha256.isNotEmpty) {
        final duplicate = await _db.findActiveBySha256(
          contentSha256,
          encrypted: shouldEncrypt,
          size: fileSize,
          excludeId: itemToReplace?.id,
        );
        if (duplicate != null) {
          final now = DateTime.now().toUtc();
          final linked = DriveItem(
            id: itemToReplace?.id ?? _uuid.v4(),
            parentId: targetParentId,
            name: effectiveName,
            type: DriveItemType.file,
            size: fileSize,
            mimeType: mimeType,
            sha256: contentSha256,
            encrypted: shouldEncrypt,
            starred: itemToReplace?.starred ?? false,
            pinnedOffline: itemToReplace?.pinnedOffline ?? false,
            chunks: duplicate.chunks,
            createdAt: itemToReplace?.createdAt ?? now,
            updatedAt: now,
          );
          await _db.upsert(linked);
          if (itemToReplace != null) {
            await _deleteRemoteChunks([itemToReplace]);
          }
          task.status = TransferStatus.completed;
          task.transferredBytes = fileSize;
          task.detail = 'Deduplicated (reused existing upload)';
          _notifyTransferCompleted(task);
          _scheduleAutoPush();
          if (coalesceReload) {
            _scheduleReloadItems();
          } else {
            await _reloadItems();
          }
          if (emitStatus) {
            _statusMessage = 'Deduplicated "$effectiveName" (0 bytes uploaded)';
            notifyListeners();
          } else {
            _notifyTransferProgress();
          }
          return true;
        }
      }

      task.detail = shouldEncrypt ? 'Encrypting & uploading…' : 'Connecting…';
      _syncBackgroundService();
      _notifyTransferProgress();

      await _ensureConnected();

      final chunks = <FileChunk>[];
      final chunkSize = shouldEncrypt
          ? TelegramService.encryptedChunkSize
          : TelegramService.singleDocumentMaxSize;
      final totalChunks = max(1, (fileSize / chunkSize).ceil());

      // Check for a saved resumable upload checkpoint for multi-chunk uploads.
      final completedByIndex = <int, FileChunk>{};
      if (totalChunks > 1) {
        uploadKey = PendingUpload.buildKey(
          channelId: channel.id,
          filePath: filePath,
          fileSize: fileSize,
          chunkSize: chunkSize,
          encrypted: shouldEncrypt,
          sha256: contentSha256,
        );
        final existing = await _db.getPendingUpload(uploadKey);
        if (existing != null &&
            existing.totalChunks == totalChunks &&
            existing.chunks.isNotEmpty) {
          for (final chunk in existing.chunks) {
            if (chunk.index >= 0 && chunk.index < totalChunks) {
              completedByIndex[chunk.index] = chunk;
            }
          }
          resumeHadExistingChunks = completedByIndex.isNotEmpty;
        }
      }

      final uploadedCat = StorageCategory.classify(
        mimeType: mimeType,
        fileName: effectiveName,
      );

      // Generate a small (~15 KB) JPEG thumbnail once for unencrypted images
      // and videos so Telegram stores it server-side and grids load instantly
      // on all devices.
      GeneratedThumbnail? generatedThumb;
      File? stagedThumbFile;
      if (!shouldEncrypt &&
          (uploadedCat == StorageCategory.images ||
              uploadedCat == StorageCategory.videos)) {
        generatedThumb = uploadedCat == StorageCategory.images
            ? await ThumbnailService.generateJpegFromFile(filePath)
            : await ThumbnailService.generateVideoThumbnailJpeg(filePath);
        if (generatedThumb != null) {
          try {
            final tempDir = await getTemporaryDirectory();
            final stagingDir = Directory(
              p.join(tempDir.path, 'ferrogram_tdlib_staging'),
            );
            await stagingDir.create(recursive: true);
            stagedThumbFile = File(
              p.join(stagingDir.path, '${_uuid.v4()}_thumb.jpg'),
            );
            await stagedThumbFile.writeAsBytes(
              generatedThumb.bytes,
              flush: true,
            );
          } catch (_) {
            stagedThumbFile = null;
          }
        }
      }

      final raf = await file.open(mode: FileMode.read);
      int uploadedRawTotal = 0;

      try {
        if (resumeHadExistingChunks) {
          task.detail =
              'Resuming from chunk ${completedByIndex.length + 1}/$totalChunks…';
          _notifyTransferProgress();
        }
        for (var i = 0; i < totalChunks; i++) {
          await task.control.checkpoint();

          final remaining = fileSize - uploadedRawTotal;
          final rawLength = min(chunkSize, remaining);
          final cachedChunk = completedByIndex[i];
          if (cachedChunk != null) {
            chunks.add(cachedChunk);
            uploadedRawTotal += rawLength;
            task.transferredBytes = uploadedRawTotal;
            _notifyTransferProgress();
            continue;
          }
          final tgFileName = totalChunks == 1
              ? (shouldEncrypt ? '$effectiveName.fgem' : effectiveName)
              : '$effectiveName.part${(i + 1).toString().padLeft(3, '0')}${shouldEncrypt ? '.fgem' : ''}';

          final caption =
              'FerroGram: $effectiveName'
              '${totalChunks > 1 ? ' (${i + 1}/$totalChunks)' : ''}'
              '${shouldEncrypt ? ' [AES-256-GCM]' : ''}';

          var lastSentRaw = 0;
          void handleChunkProgress(int sent, int total) {
            if (task.control.isCancelled) return;
            final chunkProgress = total == 0
                ? rawLength
                : (rawLength * sent / total).round();
            final delta = chunkProgress - lastSentRaw;
            if (delta > 0) {
              lastSentRaw = chunkProgress;
              unawaited(_bandwidthLimiter.throttleUpload(delta));
            }
            task.updateProgress(uploadedRawTotal + chunkProgress);
            _syncBackgroundService();
            _notifyTransferProgress();
          }

          void handleFloodWait(int seconds) {
            if (task.control.isCancelled) return;
            task.detail = 'Rate limited — waiting ${seconds}s…';
            _notifyTransferProgress();
          }

          final TelegramUploadedChunk uploaded;
          if (!shouldEncrypt && totalChunks == 1) {
            // Zero-copy native TDLib upload straight from the source file path.
            task.detail = 'Uploading…';
            _notifyTransferProgress();

            uploaded = await _telegram.uploadFilePathToChannel(
              channel: channel,
              filePath: filePath,
              fileName: tgFileName,
              caption: caption,
              thumbnailPath: stagedThumbFile?.path,
              thumbnailWidth: generatedThumb?.width ?? 0,
              thumbnailHeight: generatedThumb?.height ?? 0,
              onProgress: handleChunkProgress,
              onFloodWait: handleFloodWait,
              checkpoint: task.control.checkpoint,
            );
          } else if (!shouldEncrypt &&
              rawLength > TelegramService.bigFileThreshold) {
            // Stream large unencrypted chunks via TDLib without buffering in Dart RAM.
            task.detail = 'Uploading chunk ${i + 1}/$totalChunks…';
            _notifyTransferProgress();

            uploaded = await _telegram.uploadFileSliceToChannel(
              channel: channel,
              raf: raf,
              offset: uploadedRawTotal,
              length: rawLength,
              fileName: tgFileName,
              sourcePath: filePath,
              mimeType: mimeType,
              caption: caption,
              onProgress: handleChunkProgress,
              onFloodWait: handleFloodWait,
              checkpoint: task.control.checkpoint,
            );
          } else if (shouldEncrypt) {
            final passphrase = _passphrase;
            if (passphrase == null || passphrase.isEmpty) {
              throw TelegramAuthException(
                'Encryption passphrase was cleared. Set it in Settings before uploading encrypted files.',
              );
            }
            // Wait for resume BEFORE acquiring memory slot so paused uploads
            // never block other encrypted transfers.
            await task.control.checkpoint();
            await _acquireEncryptedChunkSlot();
            try {
              await task.control.checkpoint();
              await raf.setPosition(uploadedRawTotal);
              Uint8List? rawBytes = rawLength == 0
                  ? Uint8List(0)
                  : await raf.read(rawLength);

              task.detail = 'Encrypting chunk ${i + 1}/$totalChunks…';
              _notifyTransferProgress();
              final toEncrypt = rawBytes;
              rawBytes = null;
              final payload = await _runSerializedEncryption(
                () => _crypto.encrypt(toEncrypt, passphrase),
              );

              await task.control.checkpoint();
              task.detail = totalChunks == 1
                  ? 'Uploading…'
                  : 'Uploading chunk ${i + 1}/$totalChunks…';
              _notifyTransferProgress();

              uploaded = await _telegram.uploadBytesToChannel(
                channel: channel,
                data: payload,
                fileName: tgFileName,
                mimeType: 'application/octet-stream',
                caption: caption,
                onProgress: handleChunkProgress,
                onFloodWait: handleFloodWait,
                checkpoint: task.control.checkpoint,
              );
            } finally {
              _releaseEncryptedChunkSlot();
            }
          } else {
            await raf.setPosition(uploadedRawTotal);
            final rawBytes = rawLength == 0
                ? Uint8List(0)
                : await raf.read(rawLength);
            task.detail = totalChunks == 1
                ? 'Uploading…'
                : 'Uploading chunk ${i + 1}/$totalChunks…';
            _notifyTransferProgress();

            uploaded = await _telegram.uploadBytesToChannel(
              channel: channel,
              data: rawBytes,
              fileName: tgFileName,
              mimeType: mimeType,
              caption: caption,
              onProgress: handleChunkProgress,
              onFloodWait: handleFloodWait,
              checkpoint: task.control.checkpoint,
            );
          }

          uploadedMessageIds.add(uploaded.messageId);
          await task.control.checkpoint();
          final fileChunk = FileChunk(
            index: i,
            messageId: uploaded.messageId,
            size: uploaded.size,
            encrypted: shouldEncrypt,
          );
          chunks.add(fileChunk);
          completedByIndex[i] = fileChunk;
          if (uploadKey != null && totalChunks > 1) {
            final checkpoint = PendingUpload(
              uploadKey: uploadKey,
              filePath: filePath,
              effectiveName: effectiveName,
              parentId: targetParentId,
              channelId: channel.id,
              fileSize: fileSize,
              chunkSize: chunkSize,
              totalChunks: totalChunks,
              encrypted: shouldEncrypt,
              sha256: contentSha256,
              itemToReplaceId: itemToReplace?.id,
              mimeType: mimeType,
              chunks: List<FileChunk>.from(chunks),
              updatedAt: DateTime.now().toUtc(),
            );
            try {
              await _db.upsertPendingUpload(checkpoint);
              await _refreshPendingUploads();
            } catch (_) {}
          }
          uploadedRawTotal += rawLength;
          task.transferredBytes = uploadedRawTotal;
          _notifyTransferProgress();
        }
      } finally {
        await raf.close();
        if (stagedThumbFile != null) {
          try {
            if (await stagedThumbFile.exists()) {
              await stagedThumbFile.delete();
            }
          } catch (_) {}
        }
      }

      if (task.control.isCancelled) {
        throw const TransferCancelledException();
      }

      final now = DateTime.now().toUtc();
      final nextRevisions =
          itemToReplace != null && itemToReplace.chunks.isNotEmpty
          ? _archivePreviousRevision(itemToReplace, now)
          : (itemToReplace?.revisions ?? const <FileRevision>[]);
      final item = DriveItem(
        id: itemToReplace?.id ?? _uuid.v4(),
        parentId: targetParentId,
        name: effectiveName,
        type: DriveItemType.file,
        size: fileSize,
        mimeType: mimeType,
        sha256: contentSha256,
        encrypted: shouldEncrypt,
        starred: itemToReplace?.starred ?? false,
        pinnedOffline: itemToReplace?.pinnedOffline ?? false,
        chunks: chunks,
        revisions: nextRevisions,
        createdAt: itemToReplace?.createdAt ?? now,
        updatedAt: now,
      );
      await _db.upsert(item);
      if (uploadKey != null) {
        try {
          await _db.deletePendingUpload(uploadKey);
          await _refreshPendingUploads();
        } catch (_) {}
      }

      if (item.pinnedOffline) {
        try {
          final offlineTarget = await _offlineFileFor(item);
          await offlineTarget.parent.create(recursive: true);
          await File(filePath).copy(offlineTarget.path);
        } catch (_) {}
      }

      // If more than maxRevisions existed, safely delete evicted chunks no
      // longer referenced anywhere else.
      if (itemToReplace != null &&
          itemToReplace.revisions.length >= DriveItem.maxRevisions) {
        await _cleanupUnreferencedChunks(
          itemToReplace.revisions.last.chunks.map((c) => c.messageId).toSet(),
        );
      }

      // Persist the tiny generated thumbnail (or cache small images) locally.
      if (generatedThumb != null) {
        try {
          final tempDir = await getTemporaryDirectory();
          final thumbDir = Directory(
            p.join(tempDir.path, 'ferrogram_thumb_cache'),
          );
          await thumbDir.create(recursive: true);
          final thumbFile = File(p.join(thumbDir.path, '${item.id}.jpg'));
          await thumbFile.writeAsBytes(generatedThumb.bytes, flush: true);
          _thumbnailCache[item.id] = thumbFile;
          _thumbnailChecked.add(item.id);
        } catch (_) {}
      } else if (uploadedCat == StorageCategory.images &&
          fileSize <= _maxAutoImageThumbBytes) {
        try {
          final tempDir = await getTemporaryDirectory();
          final cacheDir = Directory(
            p.join(tempDir.path, 'ferrogram_media_cache'),
          );
          await cacheDir.create(recursive: true);
          final safeName = effectiveName.replaceAll(
            RegExp(r'[^a-zA-Z0-9._-]'),
            '_',
          );
          final cachedCopy = await file.copy(
            p.join(cacheDir.path, '${item.id}_$safeName'),
          );
          _thumbnailCache[item.id] = cachedCopy;
          _thumbnailChecked.add(item.id);
          unawaited(_pruneMediaCache());
        } catch (_) {}
      }

      if (coalesceReload) {
        _scheduleReloadItems();
      } else {
        await _reloadItems();
      }

      task.status = TransferStatus.completed;
      task.transferredBytes = fileSize;
      task.detail = itemToReplace != null
          ? 'Replaced existing file'
          : (shouldEncrypt ? 'Uploaded (encrypted)' : 'Uploaded');
      _notifyTransferCompleted(task);
      if (emitStatus) {
        _statusMessage = itemToReplace != null
            ? 'Replaced "$effectiveName"'
            : 'Uploaded "$effectiveName"';
      }
      _scheduleAutoPush();
      _syncBackgroundService();
      if (coalesceReload) {
        _notifyTransferProgress();
      } else {
        notifyListeners();
      }
      return true;
    } on TransferCancelledException {
      // Clean up checkpoint and any chunks committed before explicit cancel.
      final toDelete = <int>{...uploadedMessageIds};
      if (uploadKey != null) {
        try {
          final existing = await _db.getPendingUpload(uploadKey);
          if (existing != null) {
            toDelete.addAll(existing.chunks.map((c) => c.messageId));
          }
          await _db.deletePendingUpload(uploadKey);
          await _refreshPendingUploads();
        } catch (_) {}
      }
      if (toDelete.isNotEmpty) {
        try {
          await _telegram.deleteChannelMessages(
            channel: channel,
            messageIds: toDelete.toList(),
          );
        } catch (_) {}
      }
      task.status = TransferStatus.cancelled;
      task.detail = 'Cancelled';
      _syncBackgroundService(force: true);
      notifyListeners();
      return false;
    } catch (e) {
      if (task.control.isCancelled) {
        task.status = TransferStatus.cancelled;
        task.detail = 'Cancelled';
        _syncBackgroundService(force: true);
        notifyListeners();
        return false;
      }
      task.status = TransferStatus.failed;
      task.error = e.toString();
      task.detail = 'Failed';
      _error = 'Upload failed: $e';
      _syncBackgroundService(force: true);
      notifyListeners();
      return false;
    } finally {
      _releaseTransferSlot();
    }
  }

  Future<String> _folderLabel(String? folderId) async {
    if (folderId == null) return 'My Drive';
    final folder = await _db.getById(folderId);
    return folder?.name ?? 'this folder';
  }

  /// Creates or replaces a Drive file directly from in-memory [bytes]
  /// (used by the in-app Word document editor for Save / Save As).
  ///
  /// When [existingItem] is provided, replaces its Telegram chunk(s) in-place,
  /// preserving its `id`, `parentId`, and `createdAt`, updating the local media
  /// cache immediately, and deleting old remote chunks only after the upload
  /// succeeds.
  Future<DriveItem?> saveDocumentBytes({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    DriveItem? existingItem,
    String? parentId,
    bool useCurrentFolder = true,
  }) async {
    final channel = _session?.channel;
    if (channel == null) {
      _error = 'No Telegram storage channel selected.';
      notifyListeners();
      return null;
    }

    final targetParentId = existingItem != null
        ? existingItem.parentId
        : (useCurrentFolder ? _currentFolderId : parentId);
    final sanitizedName = fileName.trim();
    var effectiveName = sanitizedName;

    if (existingItem == null) {
      effectiveName = await _db.generateUniqueName(
        targetParentId,
        sanitizedName,
        isFolder: false,
      );
    }

    final wantsEncrypt = existingItem != null
        ? (existingItem.encrypted || (_encryptByDefault && hasPassphrase))
        : (_encryptByDefault && hasPassphrase);
    if (wantsEncrypt && !hasPassphrase) {
      _error = 'This document is AES-256-GCM encrypted. Set your passphrase in Settings before saving.';
      notifyListeners();
      return null;
    }

    final fileSize = bytes.length;
    final task = TransferTask(
      id: _uuid.v4(),
      fileName: effectiveName,
      direction: TransferDirection.upload,
      totalBytes: fileSize,
      status: TransferStatus.running,
      detail: wantsEncrypt ? 'Encrypting & saving…' : 'Saving document…',
    );
    _transfers.insert(0, task);
    _syncBackgroundService(force: true);
    notifyListeners();

    final uploadedMessageIds = <int>[];
    try {
      await _ensureConnected();

      final chunks = <FileChunk>[];
      final chunkSize = wantsEncrypt
          ? TelegramService.encryptedChunkSize
          : TelegramService.defaultChunkSize;
      final totalChunks = max(1, (fileSize / chunkSize).ceil());
      var uploadedRawTotal = 0;

      for (var i = 0; i < totalChunks; i++) {
        await task.control.checkpoint();

        final end = min(uploadedRawTotal + chunkSize, fileSize);
        final rawSlice = fileSize == 0
            ? Uint8List(0)
            : Uint8List.sublistView(bytes, uploadedRawTotal, end);
        final rawLength = rawSlice.length;

        var payload = rawSlice;
        if (wantsEncrypt) {
          final passphrase = _passphrase;
          if (passphrase == null || passphrase.isEmpty) {
            throw TelegramAuthException(
              'Encryption passphrase was cleared. Set it in Settings before saving encrypted files.',
            );
          }
          task.detail = 'Encrypting chunk ${i + 1}/$totalChunks…';
          notifyListeners();
          final sliceCopy = Uint8List.fromList(rawSlice);
          payload = await _runSerializedEncryption(
            () => _crypto.encrypt(sliceCopy, passphrase),
          );
        }

        await task.control.checkpoint();

        final tgFileName = totalChunks == 1
            ? (wantsEncrypt ? '$effectiveName.fgem' : effectiveName)
            : '$effectiveName.part${(i + 1).toString().padLeft(3, '0')}${wantsEncrypt ? '.fgem' : ''}';

        task.detail = totalChunks == 1
            ? 'Saving…'
            : 'Saving chunk ${i + 1}/$totalChunks…';
        notifyListeners();

        final uploaded = await _telegram.uploadBytesToChannel(
          channel: channel,
          data: payload,
          fileName: tgFileName,
          mimeType: wantsEncrypt ? 'application/octet-stream' : mimeType,
          caption:
              'FerroGram: $effectiveName'
              '${totalChunks > 1 ? ' (${i + 1}/$totalChunks)' : ''}'
              '${wantsEncrypt ? ' [AES-256-GCM]' : ''}',
          onProgress: (sent, total) {
            if (task.control.isCancelled) return;
            final chunkProgress = total == 0
                ? rawLength
                : (rawLength * sent / total).round();
            task.updateProgress(uploadedRawTotal + chunkProgress);
            _syncBackgroundService();
            _notifyTransferProgress();
          },
          onFloodWait: (seconds) {
            if (task.control.isCancelled) return;
            task.detail = 'Rate limited — waiting ${seconds}s…';
            notifyListeners();
          },
          checkpoint: task.control.checkpoint,
        );

        uploadedMessageIds.add(uploaded.messageId);
        chunks.add(
          FileChunk(
            index: i,
            messageId: uploaded.messageId,
            size: uploaded.size,
            encrypted: wantsEncrypt,
          ),
        );
        uploadedRawTotal += rawLength;
        task.transferredBytes = uploadedRawTotal;
        notifyListeners();
      }

      if (task.control.isCancelled) {
        throw const TransferCancelledException();
      }

      final now = DateTime.now().toUtc();
      final contentSha256 = CryptoService.sha256Hex(bytes);
      final nextRevisions =
          existingItem != null && existingItem.chunks.isNotEmpty
          ? _archivePreviousRevision(existingItem, now)
          : (existingItem?.revisions ?? const <FileRevision>[]);
      final item = DriveItem(
        id: existingItem?.id ?? _uuid.v4(),
        parentId: targetParentId,
        name: effectiveName,
        type: DriveItemType.file,
        size: fileSize,
        mimeType: mimeType,
        sha256: contentSha256,
        encrypted: wantsEncrypt,
        starred: existingItem?.starred ?? false,
        pinnedOffline: existingItem?.pinnedOffline ?? false,
        chunks: chunks,
        revisions: nextRevisions,
        createdAt: existingItem?.createdAt ?? now,
        updatedAt: now,
      );
      await _db.upsert(item);

      if (item.pinnedOffline) {
        try {
          if (existingItem != null && existingItem.name != effectiveName) {
            await _removeOfflineFile(existingItem);
          }
          final offlineTarget = await _offlineFileFor(item);
          await offlineTarget.parent.create(recursive: true);
          await offlineTarget.writeAsBytes(bytes, flush: true);
        } catch (_) {}
      }

      if (existingItem != null &&
          existingItem.revisions.length >= DriveItem.maxRevisions) {
        await _cleanupUnreferencedChunks(
          existingItem.revisions.last.chunks.map((c) => c.messageId).toSet(),
        );
      }

      // Immediately refresh local media cache (and remove stale cache file if renamed).
      try {
        final tempDir = await getTemporaryDirectory();
        final cacheDir = Directory(
          p.join(tempDir.path, 'ferrogram_media_cache'),
        );
        await cacheDir.create(recursive: true);
        if (existingItem != null && existingItem.name != effectiveName) {
          final oldSafeName = existingItem.name.replaceAll(
            RegExp(r'[^a-zA-Z0-9._-]'),
            '_',
          );
          final oldCache = File(
            p.join(cacheDir.path, '${existingItem.id}_$oldSafeName'),
          );
          if (await oldCache.exists()) {
            await oldCache.delete();
          }
        }
        final safeName = effectiveName.replaceAll(
          RegExp(r'[^a-zA-Z0-9._-]'),
          '_',
        );
        final cacheFile = File(p.join(cacheDir.path, '${item.id}_$safeName'));
        await cacheFile.writeAsBytes(bytes, flush: true);
      } catch (_) {}

      await _reloadItems();

      task.status = TransferStatus.completed;
      task.transferredBytes = fileSize;
      task.detail = existingItem != null ? 'Saved changes' : 'Created document';
      if (existingItem == null) {
        _notifyTransferCompleted(task);
      }
      _statusMessage = existingItem != null
          ? 'Saved "$effectiveName"'
          : 'Created "$effectiveName"';
      _scheduleAutoPush();
      _syncBackgroundService(force: true);
      notifyListeners();
      return item;
    } on TransferCancelledException {
      if (uploadedMessageIds.isNotEmpty) {
        try {
          await _telegram.deleteChannelMessages(
            channel: channel,
            messageIds: uploadedMessageIds,
          );
        } catch (_) {}
      }
      task.status = TransferStatus.cancelled;
      task.detail = 'Cancelled';
      _syncBackgroundService(force: true);
      notifyListeners();
      return null;
    } catch (e) {
      task.status = TransferStatus.failed;
      task.error = e.toString();
      task.detail = 'Failed';
      _error = 'Save failed: $e';
      _syncBackgroundService(force: true);
      notifyListeners();
      return null;
    }
  }

  /// Recursively uploads a local directory and all nested subfolders/files,
  /// preserving the full folder hierarchy in the local SQLite index.
  Future<void> uploadLocalFolder(
    String folderPath, {
    String? parentId,
    bool useCurrentFolder = true,
    DuplicateConflictResolver? onConflict,
  }) async {
    final channel = _session?.channel;
    if (channel == null) {
      _error = 'No Telegram storage channel selected.';
      notifyListeners();
      return;
    }

    final rootDir = Directory(folderPath);
    if (!await rootDir.exists()) {
      _error = 'Selected folder does not exist.';
      notifyListeners();
      return;
    }

    final originalRootName = p.basename(p.normalize(folderPath));
    var effectiveRootName = originalRootName;
    final normalizedRoot = p.normalize(rootDir.path);
    final startParentId = useCurrentFolder ? _currentFolderId : parentId;

    final existingRoot = await _db.findChildByName(
      startParentId,
      originalRootName,
    );
    if (existingRoot != null) {
      if (onConflict != null) {
        final suggested = await _db.generateUniqueName(
          startParentId,
          originalRootName,
          isFolder: true,
        );
        final folderLabel = await _folderLabel(startParentId);
        final resolution = await onConflict(
          existingRoot,
          suggested,
          folderLabel,
        );
        switch (resolution) {
          case DuplicateResolution.skip:
            _statusMessage = 'Skipped folder "$originalRootName"';
            notifyListeners();
            return;
          case DuplicateResolution.rename:
            effectiveRootName = suggested;
          case DuplicateResolution.overwrite:
            await deleteItem(existingRoot, deleteRemote: true);
        }
      } else {
        effectiveRootName = await _db.generateUniqueName(
          startParentId,
          originalRootName,
          isFolder: true,
        );
      }
    }

    // Collect directories and files without following symlinks to avoid cycles.
    final directories = <Directory>[];
    final files = <File>[];
    try {
      await for (final entity in rootDir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is Directory) {
          directories.add(entity);
        } else if (entity is File) {
          files.add(entity);
        }
      }
    } catch (e) {
      _error = 'Could not read folder "$effectiveRootName": $e';
      notifyListeners();
      return;
    }

    // Sort shallower paths first so parent folders always exist before children.
    directories.sort((a, b) => a.path.length.compareTo(b.path.length));
    files.sort((a, b) => a.path.compareTo(b.path));

    final folderIdsByPath = <String, String>{};
    final now = DateTime.now().toUtc();
    final rootId = _uuid.v4();
    await _db.upsert(
      DriveItem(
        id: rootId,
        parentId: startParentId,
        name: effectiveRootName,
        type: DriveItemType.folder,
        createdAt: now,
        updatedAt: now,
      ),
    );
    folderIdsByPath[normalizedRoot] = rootId;

    for (final dir in directories) {
      final normDir = p.normalize(dir.path);
      final normParent = p.normalize(dir.parent.path);
      final parentId = folderIdsByPath[normParent] ?? rootId;
      final dirId = _uuid.v4();
      final ts = DateTime.now().toUtc();
      await _db.upsert(
        DriveItem(
          id: dirId,
          parentId: parentId,
          name: p.basename(normDir),
          type: DriveItemType.folder,
          createdAt: ts,
          updatedAt: ts,
        ),
      );
      folderIdsByPath[normDir] = dirId;
    }

    await _reloadItems();

    // Group files by parent folder so duplicate checks stay safe, then upload
    // every approved file concurrently through the bounded transfer pool.
    final filesByParent = <String, List<String>>{};
    for (final file in files) {
      final normParent = p.normalize(file.parent.path);
      final parentId = folderIdsByPath[normParent] ?? rootId;
      filesByParent.putIfAbsent(parentId, () => []).add(file.path);
    }

    final batchFutures = filesByParent.entries.map(
      (entry) => uploadLocalFiles(
        entry.value,
        parentId: entry.key,
        useCurrentFolder: false,
        emitStatus: false,
        onConflict: onConflict,
      ),
    );
    final batchResults = await Future.wait(batchFutures);
    var succeeded = 0;
    var failed = 0;
    for (final r in batchResults) {
      succeeded += r.succeeded;
      failed += r.failed;
    }

    await _reloadItems();
    if (files.isEmpty) {
      _statusMessage = 'Uploaded empty folder "$effectiveRootName"';
    } else if (failed == 0) {
      _statusMessage =
          'Uploaded folder "$effectiveRootName" ($succeeded ${succeeded == 1 ? 'file' : 'files'})';
    } else {
      _statusMessage =
          'Uploaded folder "$effectiveRootName": $succeeded succeeded, $failed failed/cancelled';
    }
    _scheduleAutoPush();
    notifyListeners();
  }

  /// Downloads multiple files concurrently (bounded by [maxConcurrentTransfers]),
  /// emitting one clean summary status when the batch completes.
  Future<({int succeeded, int failed})> downloadItems(
    List<({DriveItem item, String savePath})> entries,
  ) async {
    if (entries.isEmpty) return (succeeded: 0, failed: 0);
    if (entries.length == 1) {
      final ok = await downloadItem(entries.first.item, entries.first.savePath);
      return (succeeded: ok ? 1 : 0, failed: ok ? 0 : 1);
    }

    final results = await Future.wait(
      entries.map((e) => downloadItem(e.item, e.savePath, emitStatus: false)),
    );
    final succeeded = results.where((ok) => ok).length;
    final failed = results.length - succeeded;
    if (failed == 0) {
      _statusMessage =
          'Downloaded $succeeded ${succeeded == 1 ? 'file' : 'files'}';
    } else {
      _statusMessage = '$succeeded downloaded, $failed failed/cancelled';
    }
    notifyListeners();
    return (succeeded: succeeded, failed: failed);
  }

  Future<bool> downloadItem(
    DriveItem item,
    String savePath, {
    bool emitStatus = true,
  }) async {
    final channel = _session?.channel;
    if (channel == null) {
      _error = 'No Telegram storage channel selected.';
      notifyListeners();
      return false;
    }

    if (item.encrypted && !hasPassphrase) {
      _error = 'This file is AES-256-GCM encrypted. Set your passphrase in Settings first.';
      notifyListeners();
      return false;
    }

    final task = TransferTask(
      id: _uuid.v4(),
      fileName: item.name,
      direction: TransferDirection.download,
      totalBytes: item.size,
      status: TransferStatus.queued,
      detail: 'Queued…',
    );
    _transfers.insert(0, task);
    _syncBackgroundService(force: true);
    notifyListeners();

    await _acquireTransferSlot();

    try {
      await _awaitTransferSchedule(task);
      if (task.control.isCancelled) {
        throw const TransferCancelledException();
      }
      task.status = TransferStatus.running;
      task.detail = 'Connecting…';
      _syncBackgroundService(force: true);
      notifyListeners();

      await _ensureConnected();

      final outFile = File(savePath);
      await outFile.parent.create(recursive: true);
      final sink = outFile.openWrite();
      var totalReceived = 0;

      try {
        final ordered = [...item.chunks]
          ..sort((a, b) => a.index.compareTo(b.index));
        for (var i = 0; i < ordered.length; i++) {
          await task.control.checkpoint();

          final chunk = ordered[i];
          task.detail = ordered.length == 1
              ? 'Downloading…'
              : 'Downloading chunk ${i + 1}/${ordered.length}…';
          notifyListeners();

          final localPath = await _telegram.downloadMessageDocumentToLocalPath(
            channel: channel,
            messageId: chunk.messageId,
            onProgress: (received, total) {
              if (task.control.isCancelled) return;
              task.updateProgress(totalReceived + received);
              _syncBackgroundService();
              _notifyTransferProgress();
            },
            onFloodWait: (seconds) {
              if (task.control.isCancelled) return;
              task.detail = 'Rate limited — waiting ${seconds}s…';
              notifyListeners();
            },
            checkpoint: task.control.checkpoint,
          );

          await task.control.checkpoint();

          final localFile = File(localPath);
          var needsDecrypt = chunk.encrypted;
          if (!needsDecrypt) {
            final header = await localFile
                .openRead(0, 64)
                .expand((b) => b)
                .toList();
            if (_crypto.isEncryptedBlob(Uint8List.fromList(header))) {
              needsDecrypt = true;
            }
          }

          if (needsDecrypt) {
            final passphrase = _passphrase;
            if (passphrase == null || passphrase.isEmpty) {
              throw TelegramAuthException(
                'This file is AES-256-GCM encrypted. Set your passphrase in Settings first.',
              );
            }
            task.detail = 'Decrypting chunk ${i + 1}/${ordered.length}…';
            notifyListeners();
            await _acquireEncryptedChunkSlot();
            try {
              var bytes = await localFile.readAsBytes();
              bytes = await _runSerializedEncryption(
                () => _crypto.decrypt(bytes, passphrase),
              );
              await task.control.checkpoint();
              sink.add(bytes);
              totalReceived += bytes.length;
            } finally {
              _releaseEncryptedChunkSlot();
            }
          } else {
            await task.control.checkpoint();
            final chunkLen = await localFile.length();
            await sink.addStream(localFile.openRead());
            totalReceived += chunkLen;
          }
          task.transferredBytes = min(
            totalReceived,
            item.size > 0 ? item.size : totalReceived,
          );
          notifyListeners();
        }
      } finally {
        await sink.close();
      }

      if (task.control.isCancelled) {
        throw const TransferCancelledException();
      }

      task.status = TransferStatus.completed;
      task.detail = 'Saved to $savePath';
      _notifyTransferCompleted(task);
      if (emitStatus) {
        _statusMessage = 'Downloaded "${item.name}"';
      }
      _syncBackgroundService(force: true);
      notifyListeners();
      return true;
    } on TransferCancelledException {
      try {
        final partial = File(savePath);
        if (await partial.exists()) await partial.delete();
      } catch (_) {}
      task.status = TransferStatus.cancelled;
      task.detail = 'Cancelled';
      _syncBackgroundService(force: true);
      notifyListeners();
      return false;
    } catch (e) {
      if (task.control.isCancelled) {
        try {
          final partial = File(savePath);
          if (await partial.exists()) await partial.delete();
        } catch (_) {}
        task.status = TransferStatus.cancelled;
        task.detail = 'Cancelled';
        _syncBackgroundService(force: true);
        notifyListeners();
        return false;
      }
      task.status = TransferStatus.failed;
      task.error = e.toString();
      task.detail = 'Failed';
      _error = 'Download failed: $e';
      _syncBackgroundService(force: true);
      notifyListeners();
      return false;
    } finally {
      _releaseTransferSlot();
    }
  }

  void _syncBackgroundService({bool force = false}) {
    final active = _transfers.where((t) => t.isActive).toList();
    if (active.isEmpty) {
      _background.sync(activeCount: 0, title: null, text: null, force: true);
      unawaited(_desktopNotify.updateTrayStatus(activeTransfers: 0));
      return;
    }

    final running = active
        .where((t) => t.status == TransferStatus.running)
        .toList();
    running.sort((a, b) {
      final bySpeed = b.bytesPerSecond.compareTo(a.bytesPerSecond);
      if (bySpeed != 0) return bySpeed;
      return b.progress.compareTo(a.progress);
    });
    final current = running.isNotEmpty ? running.first : active.first;
    final totalActiveBytes = active.fold<int>(
      0,
      (sum, t) => sum + t.totalBytes,
    );
    final doneActiveBytes = active.fold<int>(
      0,
      (sum, t) => sum + t.transferredBytes,
    );
    final overallProgress = totalActiveBytes > 0
        ? (doneActiveBytes / totalActiveBytes).clamp(0.0, 1.0)
        : current.progress;
    final isIndeterminate =
        totalActiveBytes <= 0 ||
        (current.status == TransferStatus.queued && doneActiveBytes == 0);
    final verb = current.direction == TransferDirection.upload
        ? 'Uploading'
        : 'Downloading';
    final pct = (overallProgress * 100).toStringAsFixed(0);
    final title = active.length == 1
        ? '$verb ${current.fileName}'
        : '$verb ${active.length} files ($pct%)';
    final speedText = current.status == TransferStatus.running
        ? FormatUtils.formatSpeed(current.bytesPerSecond)
        : '';
    final text = current.status == TransferStatus.paused
        ? 'Paused · $pct%'
        : speedText.isNotEmpty
        ? '${current.fileName} · $speedText'
        : '${current.detail ?? verb} · $pct%';

    _background.sync(
      activeCount: active.length,
      title: title,
      text: text,
      progress: overallProgress,
      indeterminate: isIndeterminate,
      force: force,
    );
    unawaited(
      _desktopNotify.updateTrayStatus(
        activeTransfers: active.length,
        summary: '$title — $text',
      ),
    );
  }

  void pauseAllTransfers() {
    var changed = false;
    for (final task in _transfers) {
      if (task.status == TransferStatus.running ||
          task.status == TransferStatus.queued) {
        task.control.pause();
        task.resetSpeedWindow();
        task.status = TransferStatus.paused;
        task.detail = 'Paused';
        changed = true;
      }
    }
    if (changed) {
      _syncBackgroundService(force: true);
      notifyListeners();
    }
  }

  void resumeAllTransfers() {
    var changed = false;
    for (final task in _transfers) {
      if (task.status == TransferStatus.paused) {
        task.resetSpeedWindow();
        task.status = TransferStatus.running;
        task.detail = 'Resuming…';
        task.control.resume();
        changed = true;
      }
    }
    if (changed) {
      _syncBackgroundService(force: true);
      notifyListeners();
    }
  }

  void notifyTransferFinished({required String title, required String body}) {
    unawaited(_desktopNotify.notify(title: title, body: body));
  }

  void pauseTransfer(String taskId) {
    final idx = _transfers.indexWhere((t) => t.id == taskId);
    if (idx == -1) return;
    final task = _transfers[idx];
    if (task.status != TransferStatus.running &&
        task.status != TransferStatus.queued) {
      return;
    }
    task.control.pause();
    task.resetSpeedWindow();
    task.status = TransferStatus.paused;
    task.detail = 'Paused';
    _syncBackgroundService(force: true);
    notifyListeners();
  }

  void resumeTransfer(String taskId) {
    final idx = _transfers.indexWhere((t) => t.id == taskId);
    if (idx == -1) return;
    final task = _transfers[idx];
    if (task.status != TransferStatus.paused) return;
    task.resetSpeedWindow();
    task.status = TransferStatus.running;
    task.detail = 'Resuming…';
    task.control.resume();
    _syncBackgroundService(force: true);
    notifyListeners();
  }

  void cancelTransfer(String taskId) {
    final idx = _transfers.indexWhere((t) => t.id == taskId);
    if (idx == -1) return;
    final task = _transfers[idx];
    if (!task.isActive) return;
    task.control.cancel();
    task.status = TransferStatus.cancelled;
    task.detail = 'Cancelled';
    _syncBackgroundService(force: true);
    notifyListeners();
  }

  void clearCompletedTransfers() {
    _transfers.removeWhere((t) => t.isFinished);
    notifyListeners();
  }

  /// Downloads [item] (and decrypts if needed) into a temporary cache file
  /// for instant in-app image/video previews. Reuses the cached copy if present,
  /// unless [forceRefresh] requests a fresh download for a remote update.
  Future<File> downloadItemToCache(
    DriveItem item, {
    TransferControl? control,
    void Function(int received, int total, String stage)? onProgress,
    bool forceRefresh = false,
  }) async {
    final channel = _session?.channel;
    if (channel == null) {
      throw TelegramAuthException('No Telegram storage channel selected.');
    }
    if (item.encrypted && !hasPassphrase) {
      throw TelegramAuthException(
        'This file is AES-256-GCM encrypted. Set your passphrase in Settings first.',
      );
    }

    final offlineFile = await _offlineFileFor(item);
    if (!forceRefresh && await offlineFile.exists()) {
      final offlineLen = await offlineFile.length();
      if (item.size == 0 || offlineLen == item.size) {
        onProgress?.call(offlineLen, item.size, 'Loaded offline copy');
        return offlineFile;
      }
    }

    final tempDir = await getTemporaryDirectory();
    final cacheDir = Directory(p.join(tempDir.path, 'ferrogram_media_cache'));
    await cacheDir.create(recursive: true);

    final safeName = item.name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    final targetFile = File(p.join(cacheDir.path, '${item.id}_$safeName'));

    if (!forceRefresh && await targetFile.exists()) {
      final cachedLen = await targetFile.length();
      if (item.size == 0 || cachedLen == item.size) {
        onProgress?.call(cachedLen, item.size, 'Loaded from cache');
        return targetFile;
      }
    }

    // Deduplicate concurrent downloads of the same item so two callers never
    // race on the same `.part` file.
    final existingFuture = _cacheInFlight[item.id];
    if (existingFuture != null) {
      if (!forceRefresh) return existingFuture;
      await existingFuture;
    }

    final future = _downloadItemToCacheInternal(
      item: item,
      channel: channel,
      targetFile: targetFile,
      control: control,
      onProgress: onProgress,
    );
    _cacheInFlight[item.id] = future;
    try {
      final downloadedFile = await future;
      if (forceRefresh && item.pinnedOffline) {
        await offlineFile.parent.create(recursive: true);
        await downloadedFile.copy(offlineFile.path);
      }
      return downloadedFile;
    } finally {
      if (identical(_cacheInFlight[item.id], future)) {
        _cacheInFlight.remove(item.id);
      }
    }
  }

  Future<File> _downloadItemToCacheInternal({
    required DriveItem item,
    required StorageChannel channel,
    required File targetFile,
    TransferControl? control,
    void Function(int received, int total, String stage)? onProgress,
  }) async {
    await _ensureConnected();

    final partFile = File('${targetFile.path}.part');
    final sink = partFile.openWrite();
    var totalReceived = 0;

    try {
      final ordered = [...item.chunks]
        ..sort((a, b) => a.index.compareTo(b.index));
      for (var i = 0; i < ordered.length; i++) {
        await control?.checkpoint();
        final chunk = ordered[i];
        onProgress?.call(
          totalReceived,
          item.size,
          ordered.length == 1
              ? 'Loading…'
              : 'Loading chunk ${i + 1}/${ordered.length}…',
        );

        final localPath = await _telegram.downloadMessageDocumentToLocalPath(
          channel: channel,
          messageId: chunk.messageId,
          checkpoint: control?.checkpoint,
          onProgress: (received, total) {
            if (control?.isCancelled ?? false) return;
            onProgress?.call(
              totalReceived + received,
              item.size,
              ordered.length == 1
                  ? 'Downloading…'
                  : 'Downloading chunk ${i + 1}/${ordered.length}…',
            );
          },
          onFloodWait: (seconds) {
            if (control?.isCancelled ?? false) return;
            onProgress?.call(
              totalReceived,
              item.size,
              'Rate limited — waiting ${seconds}s…',
            );
          },
        );

        await control?.checkpoint();

        final localFile = File(localPath);
        var needsDecrypt = chunk.encrypted;
        if (!needsDecrypt) {
          final header = await localFile
              .openRead(0, 64)
              .expand((b) => b)
              .toList();
          if (_crypto.isEncryptedBlob(Uint8List.fromList(header))) {
            needsDecrypt = true;
          }
        }

        if (needsDecrypt) {
          final passphrase = _passphrase;
          if (passphrase == null || passphrase.isEmpty) {
            throw TelegramAuthException(
              'This file is AES-256-GCM encrypted. Set your passphrase in Settings first.',
            );
          }
          onProgress?.call(totalReceived, item.size, 'Decrypting…');
          await _acquireEncryptedChunkSlot();
          try {
            var bytes = await localFile.readAsBytes();
            bytes = await _runSerializedEncryption(
              () => _crypto.decrypt(bytes, passphrase),
            );
            await control?.checkpoint();
            sink.add(bytes);
            totalReceived += bytes.length;
          } finally {
            _releaseEncryptedChunkSlot();
          }
        } else {
          await control?.checkpoint();
          final chunkLen = await localFile.length();
          await sink.addStream(localFile.openRead());
          totalReceived += chunkLen;
        }
      }
      await sink.flush();
      await sink.close();

      if (await targetFile.exists()) {
        await targetFile.delete();
      }
      final saved = await partFile.rename(targetFile.path);
      final cat = StorageCategory.classify(
        mimeType: item.mimeType,
        fileName: item.name,
      );
      if (cat == StorageCategory.images &&
          !_thumbnailCache.containsKey(item.id)) {
        _thumbnailCache[item.id] = saved;
        _thumbnailChecked.add(item.id);
        notifyListeners();
      }
      unawaited(_pruneMediaCache());
      return saved;
    } catch (e) {
      try {
        await sink.close();
      } catch (_) {}
      try {
        if (await partFile.exists()) await partFile.delete();
      } catch (_) {}
      rethrow;
    }
  }

  /// Returns an existing complete local offline or cached file for [item]
  /// without performing any network download, or `null` if not cached yet.
  Future<File?> getLocalCachedFile(DriveItem item) async {
    try {
      final offlineFile = await _offlineFileFor(item);
      if (await offlineFile.exists()) {
        final offlineLen = await offlineFile.length();
        if (item.size == 0 || offlineLen == item.size) {
          return offlineFile;
        }
      }

      final tempDir = await getTemporaryDirectory();
      final safeName = item.name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
      final cacheFile = File(
        p.join(tempDir.path, 'ferrogram_media_cache', '${item.id}_$safeName'),
      );
      if (await cacheFile.exists()) {
        final cachedLen = await cacheFile.length();
        if (item.size == 0 || cachedLen == item.size) {
          return cacheFile;
        }
      }
    } catch (e) {
      debugPrint('[FerroGram] Local cache lookup failed for "${item.name}": $e');
    }
    return null;
  }

  /// Returns a local loopback HTTP Range-streaming URL for video, audio, or PDF
  /// (both unencrypted and AES-256-GCM encrypted) so viewing/playback and
  /// seeking start without downloading the full multi-GB file upfront.
  Future<Uri> getVideoStreamUri(DriveItem item) async {
    await _ensureConnected();
    return _streamServer.registerAndGetStreamUri(item);
  }

  /// Immediately aborts open loopback HTTP media streams for [itemId] so native
  /// players (especially GStreamer on Linux) release cleanly without deadlocking.
  void abortMediaStreamsFor(String itemId) {
    _streamServer.abortStreamsFor(itemId);
  }

  /// Collects all active (non-trashed) descendant files inside [folder] with
  /// safe relative archive paths (`folderName/sub/file.ext`).
  Future<List<({DriveItem item, String relativePath})>>
  collectFolderFilesForZip(DriveItem folder) async {
    if (!folder.isFolder) return const [];
    final subtree = await _db.collectSubtree(folder.id);
    final byId = {for (final n in subtree) n.id: n};
    final results = <({DriveItem item, String relativePath})>[];
    final usedPaths = <String>{};

    for (final node in subtree) {
      if (!node.isFile || node.isTrashed) continue;
      final segments = <String>[];
      DriveItem? cur = node;
      var skipTrashed = false;
      var depth = 0;
      while (cur != null && depth++ < 128) {
        if (cur.isTrashed) {
          skipTrashed = true;
          break;
        }
        segments.add(cur.name.replaceAll(RegExp(r'[\\/]'), '_'));
        if (cur.id == folder.id) break;
        final pid = cur.parentId;
        cur = pid == null ? null : byId[pid];
      }
      if (skipTrashed || segments.isEmpty) continue;
      var rel = segments.reversed.join('/');
      if (!usedPaths.add(rel)) {
        final ext = p.extension(rel);
        final stem = ext.isEmpty
            ? rel
            : rel.substring(0, rel.length - ext.length);
        var counter = 2;
        while (!usedPaths.add('$stem ($counter)$ext')) {
          counter++;
        }
        rel = '$stem ($counter)$ext';
      }
      results.add((item: node, relativePath: rel));
    }

    results.sort((a, b) => a.relativePath.compareTo(b.relativePath));
    return results;
  }

  /// Downloads all active files inside [folder] and packs them into a ZIP file
  /// at [savePath] using streaming disk-to-disk compression (`ZipFileEncoder`)
  /// so large folders never accumulate in memory.
  Future<bool> downloadFolderAsZip(DriveItem folder, String savePath) async {
    final channel = _session?.channel;
    if (channel == null) {
      _error = 'No Telegram storage channel selected.';
      notifyListeners();
      return false;
    }

    final entries = await collectFolderFilesForZip(folder);
    if (entries.isEmpty) {
      _statusMessage = 'Folder "${folder.name}" has no files to archive.';
      notifyListeners();
      return false;
    }

    if (entries.any((e) => e.item.encrypted) && !hasPassphrase) {
      _error = 'This folder contains AES-256-GCM encrypted files. Set your passphrase in Settings first.';
      notifyListeners();
      return false;
    }

    final totalBytes = entries.fold<int>(0, (s, e) => s + e.item.size);
    final task = TransferTask(
      id: _uuid.v4(),
      fileName: '${folder.name}.zip',
      direction: TransferDirection.download,
      totalBytes: totalBytes,
      status: TransferStatus.queued,
      detail: 'Queued…',
    );
    _transfers.insert(0, task);
    _syncBackgroundService(force: true);
    notifyListeners();

    await _acquireTransferSlot();

    Directory? stageDir;
    final tmpZipPath = '$savePath.part';
    final encoder = ZipFileEncoder();
    var encoderOpened = false;

    try {
      if (task.control.isCancelled) throw const TransferCancelledException();
      task.status = TransferStatus.running;
      task.detail = 'Preparing archive…';
      _syncBackgroundService(force: true);
      notifyListeners();

      await _ensureConnected();

      final tempRoot = await getTemporaryDirectory();
      stageDir = await Directory(
        p.join(tempRoot.path, 'ferrogram_zip_stage_${_uuid.v4()}'),
      ).create(recursive: true);
      await File(savePath).parent.create(recursive: true);

      encoder.create(tmpZipPath);
      encoderOpened = true;

      var completedBytes = 0;
      for (var i = 0; i < entries.length; i++) {
        await task.control.checkpoint();
        final entry = entries[i];
        task.detail =
            'Archiving ${i + 1}/${entries.length}: ${entry.item.name}';
        _notifyTransferProgress();

        final stagedFile = File(p.join(stageDir.path, 'entry_$i'));
        final sink = stagedFile.openWrite();
        var fileReceived = 0;
        try {
          final ordered = [...entry.item.chunks]
            ..sort((a, b) => a.index.compareTo(b.index));
          for (final chunk in ordered) {
            await task.control.checkpoint();
            final localPath = await _telegram
                .downloadMessageDocumentToLocalPath(
                  channel: channel,
                  messageId: chunk.messageId,
                  onProgress: (received, _) {
                    if (task.control.isCancelled) return;
                    task.updateProgress(
                      completedBytes + fileReceived + received,
                    );
                    _syncBackgroundService();
                    _notifyTransferProgress();
                  },
                  checkpoint: task.control.checkpoint,
                );
            await task.control.checkpoint();

            final localFile = File(localPath);
            var needsDecrypt = chunk.encrypted || entry.item.encrypted;
            if (!needsDecrypt) {
              final header = await localFile
                  .openRead(0, 64)
                  .expand((b) => b)
                  .toList();
              if (_crypto.isEncryptedBlob(Uint8List.fromList(header))) {
                needsDecrypt = true;
              }
            }

            if (needsDecrypt) {
              final passphrase = _passphrase;
              if (passphrase == null || passphrase.isEmpty) {
                throw TelegramAuthException(
                  'Missing encryption passphrase for "${entry.item.name}".',
                );
              }
              await _acquireEncryptedChunkSlot();
              try {
                var bytes = await localFile.readAsBytes();
                bytes = await _runSerializedEncryption(
                  () => _crypto.decrypt(bytes, passphrase),
                );
                sink.add(bytes);
                fileReceived += bytes.length;
              } finally {
                _releaseEncryptedChunkSlot();
              }
            } else {
              final len = await localFile.length();
              await sink.addStream(localFile.openRead());
              fileReceived += len;
            }
          }
        } finally {
          await sink.close();
        }

        await task.control.checkpoint();
        await encoder.addFile(stagedFile, entry.relativePath);
        try {
          if (await stagedFile.exists()) await stagedFile.delete();
        } catch (_) {}

        completedBytes += entry.item.size > 0 ? entry.item.size : fileReceived;
        task.transferredBytes = min(
          completedBytes,
          totalBytes > 0 ? totalBytes : completedBytes,
        );
        _notifyTransferProgress();
      }

      await encoder.close();
      encoderOpened = false;
      final outFile = File(savePath);
      if (await outFile.exists()) await outFile.delete();
      await File(tmpZipPath).rename(savePath);

      task.status = TransferStatus.completed;
      task.detail = 'Saved to $savePath';
      _notifyTransferCompleted(task);
      _statusMessage = 'Saved "${folder.name}.zip" (${entries.length} files)';
      _syncBackgroundService(force: true);
      notifyListeners();
      return true;
    } on TransferCancelledException {
      if (encoderOpened) {
        try {
          await encoder.close();
        } catch (_) {}
      }
      try {
        final partial = File(tmpZipPath);
        if (await partial.exists()) await partial.delete();
      } catch (_) {}
      task.status = TransferStatus.cancelled;
      task.detail = 'Cancelled';
      _syncBackgroundService(force: true);
      notifyListeners();
      return false;
    } catch (e) {
      if (encoderOpened) {
        try {
          await encoder.close();
        } catch (_) {}
      }
      try {
        final partial = File(tmpZipPath);
        if (await partial.exists()) await partial.delete();
      } catch (_) {}
      task.status = TransferStatus.failed;
      task.detail = e.toString();
      _error = 'Could not create folder ZIP: $e';
      _syncBackgroundService(force: true);
      notifyListeners();
      return false;
    } finally {
      _releaseTransferSlot();
      if (stageDir != null) {
        try {
          if (await stageDir.exists()) await stageDir.delete(recursive: true);
        } catch (_) {}
      }
    }
  }

  // -------------------- THUMBNAILS --------------------

  /// Synchronous thumbnail lookup for smooth 60fps list/grid rendering.
  File? getCachedThumbnail(DriveItem item) => _thumbnailCache[item.id];

  /// Lazily resolves a thumbnail for an image or video item in the background.
  /// - Checks local media/thumbnail cache first (instant, zero network).
  /// - For uncached images, downloads & caches the image.
  /// - For uncached videos, fetches Telegram's server thumbnail or decodes a
  ///   frame from the stream on Linux (never downloads the full video).
  /// - PDFs intentionally skip thumbnail generation to keep large folders fast.
  void ensureThumbnail(DriveItem item, {bool allowOffscreenFolder = false}) {
    if (!item.isFile || _thumbnailChecked.contains(item.id)) return;
    final cat = StorageCategory.classify(
      mimeType: item.mimeType,
      fileName: item.name,
    );
    if (cat != StorageCategory.images && cat != StorageCategory.videos) {
      return;
    }
    if (item.chunks.isEmpty) return;

    _thumbnailChecked.add(item.id);
    _thumbnailQueue.add((
      item: item,
      allowOffscreenFolder: allowOffscreenFolder,
    ));
    _drainThumbnailQueue();
  }

  void _drainThumbnailQueue() {
    if (_disposed || _viewerActiveCount > 0) return;
    while (_activeThumbFetches < _maxConcurrentThumbs &&
        _thumbnailQueue.isNotEmpty &&
        _viewerActiveCount == 0 &&
        !_disposed) {
      final queued = _thumbnailQueue.removeAt(0);
      _activeThumbFetches++;
      _fetchThumbnailFor(
        queued.item,
        allowOffscreenFolder: queued.allowOffscreenFolder,
      ).whenComplete(() {
        _activeThumbFetches--;
        if (!_disposed && _viewerActiveCount == 0) {
          _drainThumbnailQueue();
        }
      });
    }
  }

  Future<void> _fetchThumbnailFor(
    DriveItem item, {
    bool allowOffscreenFolder = false,
  }) async {
    try {
      if (_disposed || _viewerActiveCount > 0) {
        _thumbnailChecked.remove(item.id);
        return;
      }
      final cat = StorageCategory.classify(
        mimeType: item.mimeType,
        fileName: item.name,
      );
      final tempDir = await getTemporaryDirectory();
      final safeName = item.name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');

      // 1. Check dedicated thumbnail cache first (~15 KB JPEG thumbs for images & videos).
      final thumbDir = Directory(p.join(tempDir.path, 'ferrogram_thumb_cache'));
      final thumbFile = File(p.join(thumbDir.path, '${item.id}.jpg'));
      if (await thumbFile.exists()) {
        _thumbnailCache[item.id] = thumbFile;
        notifyListeners();
        return;
      }

      // 2. Check full media cache fallback (already viewed images).
      final mediaFile = File(
        p.join(tempDir.path, 'ferrogram_media_cache', '${item.id}_$safeName'),
      );
      if (cat == StorageCategory.images && await mediaFile.exists()) {
        _thumbnailCache[item.id] = mediaFile;
        notifyListeners();
        return;
      }

      final channel = _session?.channel;
      final gen = _sessionGeneration;
      if (channel == null ||
          !_telegram.isConnected ||
          activeTransferCount > 0 ||
          _viewerActiveCount > 0) {
        // Allow retrying later once connected / idle (never compete with uploads or viewer).
        _thumbnailChecked.remove(item.id);
        return;
      }

      // Skip network download if the user already navigated out of this folder.
      if (!allowOffscreenFolder &&
          _searchQuery.trim().isEmpty &&
          item.parentId != _currentFolderId) {
        _thumbnailChecked.remove(item.id);
        return;
      }

      if (cat == StorageCategory.images) {
        // Prefer Telegram's tiny (~15 KB) server-side thumbnail first.
        if (!item.encrypted) {
          final thumbBytes = await _telegram.downloadDocumentThumbnail(
            channel: channel,
            messageId: item.chunks.first.messageId,
          );
          if (thumbBytes != null && thumbBytes.isNotEmpty) {
            await thumbDir.create(recursive: true);
            await thumbFile.writeAsBytes(thumbBytes, flush: true);
            if (_disposed || gen != _sessionGeneration) return;
            _thumbnailCache[item.id] = thumbFile;
            notifyListeners();
            return;
          }
        }
        if (item.size > _maxAutoImageThumbBytes ||
            (item.encrypted && !hasPassphrase)) {
          _thumbnailCache[item.id] = null;
          return;
        }
        final cached = await downloadItemToCache(item);
        if (_disposed || gen != _sessionGeneration) return;
        _thumbnailCache[item.id] = cached;
        notifyListeners();
      } else if (cat == StorageCategory.videos && !item.encrypted) {
        // Fast path: if the full video is already cached locally on Android,
        // extract a frame directly with zero network traffic.
        if (Platform.isAndroid && await mediaFile.exists()) {
          await thumbDir.create(recursive: true);
          final captured = await ThumbnailService.captureVideoThumbnailToFile(
            source: mediaFile.path,
            outputPath: thumbFile.path,
          );
          if (_disposed || gen != _sessionGeneration) return;
          if (captured != null) {
            _thumbnailCache[item.id] = thumbFile;
            notifyListeners();
            return;
          }
        }

        final bytes = await _telegram.downloadDocumentThumbnail(
          channel: channel,
          messageId: item.chunks.first.messageId,
        );
        if (_disposed || gen != _sessionGeneration) return;
        await thumbDir.create(recursive: true);
        if (bytes != null && bytes.isNotEmpty) {
          await thumbFile.writeAsBytes(bytes, flush: true);
        } else if (Platform.isLinux) {
          if (_viewerActiveCount > 0 || activeTransferCount > 0) {
            _thumbnailChecked.remove(item.id);
            return;
          }
          final streamUri = await getVideoStreamUri(item);
          final captured = await DesktopVideoController.captureThumbnail(
            streamUri,
            thumbFile.path,
          );
          if (!captured) {
            _thumbnailCache[item.id] = null;
            return;
          }
        } else if (Platform.isAndroid) {
          if (_viewerActiveCount > 0 || activeTransferCount > 0) {
            _thumbnailChecked.remove(item.id);
            return;
          }
          final streamUri = await getVideoStreamUri(item);
          final captured = await ThumbnailService.captureVideoThumbnailToFile(
            source: streamUri.toString(),
            outputPath: thumbFile.path,
          );
          _streamServer.abortStreamsFor(item.id);
          if (captured == null) {
            _thumbnailCache[item.id] = null;
            return;
          }
        } else {
          _thumbnailCache[item.id] = null;
          return;
        }
        if (_disposed || gen != _sessionGeneration) return;
        _thumbnailCache[item.id] = thumbFile;
        _thumbnailRetryCounts.remove(item.id);
        notifyListeners();
      } else {
        _thumbnailCache[item.id] = null;
      }
    } catch (e) {
      debugPrint('[FerroGram] Thumbnail fetch failed for "${item.name}": $e');
      final attempts = (_thumbnailRetryCounts[item.id] ?? 0) + 1;
      _thumbnailRetryCounts[item.id] = attempts;
      if (attempts <= _maxThumbnailRetries) {
        // Allow retry on transient network/stream errors instead of caching null forever.
        _thumbnailChecked.remove(item.id);
      } else {
        _thumbnailCache[item.id] = null;
      }
    }
  }

  /// Removes orphaned temp files left behind by cancelled/interrupted shares,
  /// drops, or thumbnail staging runs older than 24 hours.
  Future<void> _pruneStaleTempFiles() async {
    try {
      final tempDir = await getTemporaryDirectory();
      final cutoff = DateTime.now().subtract(const Duration(hours: 24));
      for (final folderName in const [
        'ferrogram_shares',
        'ferrogram_drops',
        'ferrogram_tdlib_staging',
      ]) {
        final dir = Directory(p.join(tempDir.path, folderName));
        if (!await dir.exists()) continue;
        try {
          await for (final entity in dir.list(followLinks: false)) {
            try {
              final stat = await entity.stat();
              if (stat.modified.isBefore(cutoff)) {
                await entity.delete(recursive: true);
              }
            } catch (e) {
              debugPrint('[FerroGram] Failed to delete stale temp entry: $e');
            }
          }
        } catch (e) {
          debugPrint('[FerroGram] Failed to scan temp dir "$folderName": $e');
        }
      }
    } catch (e) {
      debugPrint('[FerroGram] Stale temp cleanup skipped: $e');
    }
  }

  /// Evicts oldest files in `ferrogram_media_cache` once total size exceeds
  /// [_maxMediaCacheBytes] so mobile storage never grows unbounded.
  Future<void> _pruneMediaCache() async {
    try {
      final tempDir = await getTemporaryDirectory();
      final cacheDir = Directory(p.join(tempDir.path, 'ferrogram_media_cache'));
      if (!await cacheDir.exists()) return;

      final files = <({File file, int size, DateTime modified})>[];
      var totalBytes = 0;
      await for (final entity in cacheDir.list(followLinks: false)) {
        if (entity is! File) continue;
        if (entity.path.endsWith('.part')) continue;
        try {
          final stat = await entity.stat();
          totalBytes += stat.size;
          files.add((file: entity, size: stat.size, modified: stat.modified));
        } catch (_) {}
      }
      if (totalBytes <= _maxMediaCacheBytes) return;

      files.sort((a, b) => a.modified.compareTo(b.modified));
      for (final entry in files) {
        if (totalBytes <= _maxMediaCacheBytes) break;
        try {
          await entry.file.delete();
          totalBytes -= entry.size;
        } catch (_) {}
      }
    } catch (_) {}
  }

  // -------------------- AVAILABLE OFFLINE --------------------

  Future<Directory> _offlineCacheDir() async {
    final supportDir = await getApplicationSupportDirectory();
    final dir = Directory(p.join(supportDir.path, 'ferrogram_offline_cache'));
    return dir;
  }

  Future<File> _offlineFileFor(DriveItem item) async {
    final dir = await _offlineCacheDir();
    final safeName = item.name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
    return File(p.join(dir.path, '${item.id}_$safeName'));
  }

  Future<void> _removeOfflineFile(DriveItem item) async {
    try {
      final file = await _offlineFileFor(item);
      if (await file.exists()) {
        await file.delete();
      }
    } catch (_) {}
  }

  Future<void> toggleOfflinePin(DriveItem item) async {
    if (!item.isFile) return;
    if (item.pinnedOffline) {
      await _db.setPinnedOffline(item.id, false);
      await _removeOfflineFile(item);
      _statusMessage = 'Removed offline copy of "${item.name}"';
      await _reloadItems();
      return;
    }

    final task = TransferTask(
      id: _uuid.v4(),
      fileName: item.name,
      direction: TransferDirection.download,
      totalBytes: item.size,
      status: TransferStatus.queued,
      detail: 'Pinning offline…',
    );
    _transfers.insert(0, task);
    _syncBackgroundService(force: true);
    notifyListeners();

    await _acquireTransferSlot();
    try {
      task.status = TransferStatus.running;
      task.detail = 'Downloading for offline use…';
      _notifyTransferProgress();

      final targetFile = await _offlineFileFor(item);
      await targetFile.parent.create(recursive: true);

      // Reuse already-cached preview file when possible.
      final tempDir = await getTemporaryDirectory();
      final safeName = item.name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
      final previewFile = File(
        p.join(tempDir.path, 'ferrogram_media_cache', '${item.id}_$safeName'),
      );
      if (await previewFile.exists() &&
          (item.size == 0 || await previewFile.length() == item.size)) {
        await previewFile.copy(targetFile.path);
      } else {
        final channel = _session?.channel;
        if (channel == null) {
          throw TelegramAuthException('No Telegram storage channel selected.');
        }
        if (item.encrypted && !hasPassphrase) {
          throw TelegramAuthException(
            'This file is AES-256-GCM encrypted. Set your passphrase in Settings first.',
          );
        }
        await _downloadItemToCacheInternal(
          item: item,
          channel: channel,
          targetFile: targetFile,
          control: task.control,
          onProgress: (received, total, stage) {
            task.updateProgress(received);
            task.detail = stage;
            _notifyTransferProgress();
          },
        );
      }

      await _db.setPinnedOffline(item.id, true);
      task.status = TransferStatus.completed;
      task.transferredBytes = item.size;
      task.detail = 'Available offline';
      _notifyTransferCompleted(task);
      _statusMessage = '"${item.name}" is now available offline';
      await _reloadItems();
    } on TransferCancelledException {
      task.status = TransferStatus.cancelled;
      task.detail = 'Cancelled';
      await _removeOfflineFile(item);
    } catch (e) {
      task.status = TransferStatus.failed;
      task.error = e.toString();
      task.detail = 'Failed';
      _error = 'Offline pin failed: $e';
      await _removeOfflineFile(item);
    } finally {
      _releaseTransferSlot();
      _syncBackgroundService();
      notifyListeners();
    }
  }

  /// Returns total bytes used by persistently pinned offline files.
  Future<int> getOfflineCacheSizeBytes() async {
    var total = 0;
    try {
      final dir = await _offlineCacheDir();
      if (!await dir.exists()) return 0;
      await for (final entity in dir.list(
        recursive: true,
        followLinks: false,
      )) {
        if (entity is File) {
          try {
            total += await entity.length();
          } catch (_) {}
        }
      }
    } catch (_) {}
    return total;
  }

  /// Deletes all persistent offline copies and clears offline pins in SQLite.
  Future<void> clearOfflineCache() async {
    try {
      final dir = await _offlineCacheDir();
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    } catch (_) {}
    await _db.clearAllOfflinePins();
    _statusMessage = 'Removed all offline copies.';
    await _reloadItems();
  }

  /// Returns total bytes used by FerroGram's local preview/thumbnail caches.
  Future<int> getLocalCacheSizeBytes() async {
    var total = 0;
    try {
      final tempDir = await getTemporaryDirectory();
      for (final name in const [
        'ferrogram_media_cache',
        'ferrogram_thumb_cache',
        'ferrogram_tdlib_staging',
      ]) {
        final dir = Directory(p.join(tempDir.path, name));
        if (!await dir.exists()) continue;
        await for (final entity in dir.list(
          recursive: true,
          followLinks: false,
        )) {
          if (entity is File) {
            try {
              total += await entity.length();
            } catch (_) {}
          }
        }
      }
    } catch (_) {}
    return total;
  }

  /// Clears local cached previews and thumbnails without affecting Telegram files
  /// or your SQLite metadata index.
  Future<void> clearLocalCache() async {
    try {
      final tempDir = await getTemporaryDirectory();
      for (final name in const [
        'ferrogram_media_cache',
        'ferrogram_thumb_cache',
        'ferrogram_tdlib_staging',
      ]) {
        final dir = Directory(p.join(tempDir.path, name));
        if (await dir.exists()) {
          await dir.delete(recursive: true);
        }
      }
    } catch (_) {}
    _thumbnailCache.clear();
    _thumbnailChecked.clear();
    _thumbnailQueue.clear();
    _statusMessage = 'Local cache cleared.';
    notifyListeners();
  }

  // -------------------- VERSION HISTORY --------------------

  List<FileRevision> _archivePreviousRevision(
    DriveItem previous,
    DateTime savedAt,
  ) {
    final snapshot = FileRevision(
      id: _uuid.v4(),
      name: previous.name,
      size: previous.size,
      sha256: previous.sha256,
      encrypted: previous.encrypted,
      chunks: previous.chunks,
      savedAt: previous.updatedAt,
    );
    final updated = [snapshot, ...previous.revisions];
    return updated.length > DriveItem.maxRevisions
        ? updated.sublist(0, DriveItem.maxRevisions)
        : updated;
  }

  Future<void> _cleanupUnreferencedChunks(Set<int> candidateMsgIds) async {
    final channel = _session?.channel;
    if (channel == null || candidateMsgIds.isEmpty) return;
    final stillReferenced = await _db.collectReferencedMessageIds();
    final toDelete = candidateMsgIds
        .where((id) => !stillReferenced.contains(id))
        .toList();
    if (toDelete.isEmpty) return;
    try {
      await _ensureConnected();
      await _telegram.deleteChannelMessages(
        channel: channel,
        messageIds: toDelete,
      );
    } catch (_) {}
  }

  Future<void> restoreRevision(DriveItem item, FileRevision revision) async {
    final now = DateTime.now().toUtc();
    final archivedCurrent = FileRevision(
      id: _uuid.v4(),
      name: item.name,
      size: item.size,
      sha256: item.sha256,
      encrypted: item.encrypted,
      chunks: item.chunks,
      savedAt: item.updatedAt,
    );
    final remaining = item.revisions.where((r) => r.id != revision.id).toList();
    final nextRevisions = [archivedCurrent, ...remaining];
    final capped = nextRevisions.length > DriveItem.maxRevisions
        ? nextRevisions.sublist(0, DriveItem.maxRevisions)
        : nextRevisions;

    final updated = item.copyWith(
      size: revision.size,
      sha256: revision.sha256,
      encrypted: revision.encrypted,
      chunks: revision.chunks,
      revisions: capped,
      updatedAt: now,
    );
    await _db.upsert(updated);

    // Clear stale cached/offline preview so restored content downloads cleanly.
    try {
      final tempDir = await getTemporaryDirectory();
      final safeName = item.name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
      final cacheFile = File(
        p.join(tempDir.path, 'ferrogram_media_cache', '${item.id}_$safeName'),
      );
      if (await cacheFile.exists()) await cacheFile.delete();
      if (item.pinnedOffline) {
        await _removeOfflineFile(item);
        await _db.setPinnedOffline(item.id, false);
      }
    } catch (_) {}

    await _reloadItems();
    _statusMessage = 'Restored version of "${item.name}"';
    _scheduleAutoPush();
    notifyListeners();
  }

  Future<void> deleteRevision(DriveItem item, FileRevision revision) async {
    final nextRevisions = item.revisions
        .where((r) => r.id != revision.id)
        .toList();
    final updated = item.copyWith(
      revisions: nextRevisions,
      updatedAt: DateTime.now().toUtc(),
    );
    await _db.upsert(updated);
    await _cleanupUnreferencedChunks(
      revision.chunks.map((c) => c.messageId).toSet(),
    );
    await _reloadItems();
    _statusMessage = 'Deleted saved revision of "${item.name}"';
    _scheduleAutoPush();
    notifyListeners();
  }

  Future<void> resolveSyncConflict(
    SyncConflict conflict,
    SyncConflictResolution resolution,
  ) async {
    final local = await _db.getById(conflict.itemId) ?? conflict.localItem;
    final remote = conflict.remoteItem;
    final resolvedAt = DateTime.now().toUtc();

    DriveItem keepVersion(DriveItem selected, DriveItem other) {
      final revisions = [...selected.revisions];
      if (other.sha256 != null &&
          other.sha256 != selected.sha256 &&
          !revisions.any((revision) => revision.sha256 == other.sha256)) {
        revisions.add(
          FileRevision(
            id: _uuid.v4(),
            name: other.name,
            size: other.size,
            sha256: other.sha256,
            encrypted: other.encrypted,
            chunks: other.chunks,
            savedAt: resolvedAt,
          ),
        );
      }
      revisions.sort((a, b) => b.savedAt.compareTo(a.savedAt));
      return selected.copyWith(
        revisions: revisions.take(DriveItem.maxRevisions).toList(),
        updatedAt: resolvedAt,
      );
    }

    switch (resolution) {
      case SyncConflictResolution.keepLocal:
        await _db.upsert(keepVersion(local, remote));
      case SyncConflictResolution.useRemote:
        _thumbnailCache.remove(local.id);
        _thumbnailChecked.remove(local.id);
        final tempDir = await getTemporaryDirectory();
        final safeName = local.name.replaceAll(RegExp(r'[^a-zA-Z0-9._-]'), '_');
        for (final cachePath in [
          p.join(
            tempDir.path,
            'ferrogram_media_cache',
            '${local.id}_$safeName',
          ),
          p.join(tempDir.path, 'ferrogram_thumb_cache', '${local.id}.jpg'),
        ]) {
          final cacheFile = File(cachePath);
          if (await cacheFile.exists()) await cacheFile.delete();
        }
        final offlineFile = await _offlineFileFor(local);
        if (await offlineFile.exists()) await offlineFile.delete();
        await _db.upsert(
          keepVersion(remote, local).copyWith(pinnedOffline: false),
        );
      case SyncConflictResolution.keepBoth:
        final desiredName = '${remote.name} (conflict copy)';
        final name = await _db.generateUniqueName(
          remote.parentId,
          desiredName,
          isFolder: false,
        );
        await _db.upsert(keepVersion(local, remote));
        await _db.upsert(
          keepVersion(
            remote,
            local,
          ).copyWith(id: _uuid.v4(), name: name, pinnedOffline: false),
        );
    }

    await _db.removeSyncConflict(conflict.itemId);
    _statusMessage = switch (resolution) {
      SyncConflictResolution.keepLocal =>
        'Kept this device’s version of "${local.name}".',
      SyncConflictResolution.useRemote =>
        'Used the other device’s version of "${remote.name}".'
            '${local.pinnedOffline ? ' Removed the old offline copy.' : ''}',
      SyncConflictResolution.keepBoth =>
        'Kept both versions of "${local.name}".',
    };
    _scheduleAutoPush();
    await _reloadItems();
  }

  // -------------------- LOCAL INDEX EXPORT / IMPORT --------------------

  Future<Uint8List> buildIndexBackupBytes({bool encrypt = false}) async {
    final items = await _db.listAll();
    final tombstones = await _db.listTombstones();
    final payload = jsonEncode({
      'app': 'ferrogram',
      'schema': 2,
      'exportedAt': DateTime.now().toUtc().toIso8601String(),
      'encrypted': encrypt,
      'items': items.map((e) => e.toJson()).toList(),
      'tombstones': tombstones.map((t) => t.toJson()).toList(),
    });
    var bytes = Uint8List.fromList(utf8.encode(payload));
    if (encrypt) {
      final passphrase = _passphrase;
      if (passphrase == null || passphrase.isEmpty) {
        throw TelegramAuthException(
          'Set an encryption passphrase before exporting an encrypted backup.',
        );
      }
      bytes = await _crypto.encrypt(bytes, passphrase);
    }
    return bytes;
  }

  Future<void> exportIndexJson(String filePath, {bool encrypt = false}) async {
    final bytes = await buildIndexBackupBytes(encrypt: encrypt);
    await File(filePath).writeAsBytes(bytes, flush: true);
    _statusMessage = 'Exported index backup.';
    notifyListeners();
  }

  Future<IndexMergeResult> importIndexJson(String filePath) async {
    var bytes = await File(filePath).readAsBytes();
    if (_crypto.isEncryptedBlob(bytes)) {
      final passphrase = _passphrase;
      if (passphrase == null || passphrase.isEmpty) {
        throw TelegramAuthException(
          'This backup is encrypted. Set your encryption passphrase first.',
        );
      }
      bytes = await _crypto.decrypt(bytes, passphrase);
    }
    final decoded = jsonDecode(utf8.decode(bytes));
    if (decoded is! Map<String, dynamic>) {
      throw const FormatException('Invalid FerroGram index backup file.');
    }
    final rawItems = (decoded['items'] as List<dynamic>? ?? const []);
    final importedItems = rawItems
        .whereType<Map<String, dynamic>>()
        .map(DriveItem.fromJson)
        .toList();
    final rawTombstones = (decoded['tombstones'] as List<dynamic>? ?? const []);
    final importedTombstones = rawTombstones
        .whereType<Map<String, dynamic>>()
        .map(IndexTombstone.fromJson)
        .toList();

    final localItems = await _db.listAll();
    final localTombstones = await _db.listTombstones();
    final merged = IndexMergeService.merge(
      localItems: localItems,
      remoteItems: importedItems,
      localTombstones: localTombstones,
      remoteTombstones: importedTombstones,
    );
    await _db.replaceSyncConflicts(merged.conflicts);
    await _db.replaceAll(merged.items, preserveOfflinePins: true);
    await _db.replaceTombstones(merged.tombstones);
    await _reloadItems();
    if (merged.conflicts.isEmpty) _scheduleAutoPush();
    _statusMessage = merged.conflicts.isEmpty
        ? 'Imported backup (+${merged.addedFromRemote} added, ${merged.updatedFromRemote} updated).'
        : 'Imported backup with ${merged.conflicts.length} sync conflict(s) to review.';
    notifyListeners();
    return merged;
  }

  // -------------------- PINNED INDEX SYNC --------------------

  Future<void> pushIndexToTelegram() async {
    final session = _session;
    final channel = session?.channel;
    if (session == null || channel == null) return;

    if ((await _db.listSyncConflicts()).isNotEmpty) {
      _statusMessage = 'Review sync conflicts before syncing changes.';
      notifyListeners();
      return;
    }

    if (_syncing) {
      _scheduleAutoPush(delay: const Duration(seconds: 1));
      _statusMessage = 'Sync already in progress — queued latest changes.';
      notifyListeners();
      return;
    }

    _busy = true;
    _syncing = true;
    _autoPushTimer?.cancel();
    _autoPushFirstPendingAt = null;
    final targetVersion = _localMutationVersion;
    _error = null;
    notifyListeners();

    final gen = _sessionGeneration;
    try {
      await _ensureConnected();
      final items = await _db.listAll();
      final tombstones = await _db.listTombstones();
      final msgId = await _telegram.pushIndexSnapshot(
        channel: channel,
        items: items,
        tombstones: tombstones,
        passphrase: _encryptByDefault ? _passphrase : null,
        previousIndexMessageId: session.indexMessageId,
      );
      if (_disposed || gen != _sessionGeneration) return;
      final current = _session;
      if (current == null || current.channel?.id != channel.id) return;
      final updated = current.copyWith(indexMessageId: msgId);
      _session = updated;
      await _prefs.saveSession(updated);
      _autoPushRetries = 0;
      if (_localMutationVersion == targetVersion) {
        _pendingAutoPush = false;
      } else {
        _scheduleAutoPush(delay: const Duration(seconds: 1), isRetry: true);
      }
      _statusMessage =
          'Synced ${items.length} items to pinned index in "${channel.title}".';
    } catch (e) {
      _error = 'Index backup failed: $e';
    } finally {
      _syncing = false;
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> pullIndexFromTelegram() async {
    final session = _session;
    final channel = session?.channel;
    if (session == null || channel == null) return;

    if (_syncing || activeTransferCount > 0) {
      _statusMessage = activeTransferCount > 0
          ? 'Wait for active transfers to finish before restoring.'
          : 'Sync already in progress.';
      notifyListeners();
      return;
    }

    _busy = true;
    _syncing = true;
    _autoPushTimer?.cancel();
    _error = null;
    notifyListeners();

    final gen = _sessionGeneration;
    try {
      await _ensureConnected();
      final snapshot = await _telegram.pullLatestIndexSnapshot(
        channel: channel,
        passphrase: _passphrase,
      );
      if (_disposed || gen != _sessionGeneration) return;
      if (snapshot == null) {
        _statusMessage =
            'No pinned FerroGram index found in "${channel.title}".';
      } else {
        _pendingAutoPush = false;
        _autoPushFirstPendingAt = null;
        _autoPushRetries = 0;
        final localItems = await _db.listAll();
        final localTombstones = await _db.listTombstones();
        final merged = IndexMergeService.merge(
          localItems: localItems,
          remoteItems: snapshot.items,
          localTombstones: localTombstones,
          remoteTombstones: snapshot.tombstones,
        );
        await _db.replaceSyncConflicts(merged.conflicts);
        await _db.replaceAll(merged.items, preserveOfflinePins: true);
        await _db.replaceTombstones(merged.tombstones);
        final current = _session;
        if (current == null || current.channel?.id != channel.id) return;
        final updated = current.copyWith(indexMessageId: snapshot.messageId);
        _session = updated;
        await _prefs.saveSession(updated);
        _currentFolderId = null;
        _breadcrumbs = const [BreadcrumbEntry(id: null, name: 'My Drive')];
        await _reloadItems();
        if (merged.conflicts.isNotEmpty) {
          _statusMessage =
              '${merged.conflicts.length} sync conflict(s) need review before syncing.';
        } else if (merged.localHasNewerChanges) {
          _scheduleAutoPush(delay: const Duration(seconds: 2));
          _statusMessage =
              'Merged ${merged.items.length} items (local edits preserved and queued to sync).';
        } else {
          _statusMessage =
              'Restored & merged ${merged.items.length} items from Telegram.';
        }
      }
    } catch (e) {
      _error = 'Index restore failed: $e';
    } finally {
      _syncing = false;
      _busy = false;
      notifyListeners();
    }
  }

  Future<void> _refreshPendingUploads() async {
    try {
      final channelId = _session?.channel?.id;
      _pendingUploads = await _db.listPendingUploads(channelId: channelId);
      notifyListeners();
    } catch (_) {}
  }

  /// Resumes a persisted interrupted chunked upload from its saved checkpoint.
  Future<bool> resumePendingUpload(PendingUpload pending) async {
    final file = File(pending.filePath);
    if (!await file.exists()) {
      _error = 'Source file no longer exists: ${pending.effectiveName}';
      notifyListeners();
      return false;
    }
    DriveItem? itemToReplace;
    if (pending.itemToReplaceId != null) {
      itemToReplace = await _db.getById(pending.itemToReplaceId!);
    }
    return _uploadPreparedFile(
      pending.filePath,
      effectiveName: pending.effectiveName,
      targetParentId: pending.parentId,
      itemToReplace: itemToReplace,
    );
  }

  /// Discards a persisted upload checkpoint and deletes its orphan Telegram chunks.
  Future<void> discardPendingUpload(PendingUpload pending) async {
    await _db.deletePendingUpload(pending.uploadKey);
    await _refreshPendingUploads();
    final channel = _session?.channel;
    if (channel != null && pending.chunks.isNotEmpty) {
      try {
        await _ensureConnected();
        final referenced = await _db.collectReferencedMessageIds();
        final orphanIds = pending.chunks
            .map((c) => c.messageId)
            .where((id) => !referenced.contains(id))
            .toList();
        if (orphanIds.isNotEmpty) {
          await _telegram.deleteChannelMessages(
            channel: channel,
            messageIds: orphanIds,
          );
        }
      } catch (_) {}
    }
  }

  /// Lists all active Drive files inside [parentId] (for sidecar subtitles, etc.).
  Future<List<DriveItem>> listSiblingItems(String? parentId) async {
    return _db.listChildren(parentId);
  }

  /// Lists all active Markdown notes in the drive (for wikilink resolution).
  Future<List<DriveItem>> listAllMarkdownNotes() async {
    final all = await _db.listActiveFiles();
    return all.where((item) {
      final lower = item.name.toLowerCase();
      final mime = (item.mimeType ?? '').toLowerCase();
      return lower.endsWith('.md') ||
          lower.endsWith('.markdown') ||
          lower.endsWith('.mdown') ||
          mime == 'text/markdown';
    }).toList();
  }

  /// Looks up a Drive item by its ID (used for `ferrogram://item/<id>` embeds).
  Future<DriveItem?> getItemById(String id) => _db.getById(id);

  /// Finds all cached Markdown notes containing a wikilink targeting [target].
  Future<List<({DriveItem item, String excerpt})>> findMarkdownBacklinks(
    DriveItem target,
  ) async {
    final candidates = await _db.loadCachedMarkdownContents();
    final targetName = target.name.toLowerCase();
    final targetStem = _markdownStem(target.name).toLowerCase();
    final linkRe = RegExp(r'\[\[([^\[\]]+)\]\]');
    final hits = <({DriveItem item, String excerpt})>[];
    for (final entry in candidates) {
      if (entry.item.id == target.id) continue;
      String? matchedLine;
      for (final match in linkRe.allMatches(entry.content)) {
        final raw = match.group(1)?.trim() ?? '';
        final targetPart = raw.split('|').first.split('#').first.trim();
        final base = targetPart.contains('/')
            ? targetPart.split('/').last.trim()
            : targetPart;
        final baseLower = base.toLowerCase();
        final baseStem = _markdownStem(base).toLowerCase();
        if (baseLower == targetName ||
            baseLower == targetStem ||
            baseStem == targetStem) {
          final start = entry.content.lastIndexOf('\n', match.start);
          final end = entry.content.indexOf('\n', match.end);
          matchedLine = entry.content
              .substring(
                start < 0 ? 0 : start + 1,
                end < 0 ? entry.content.length : end,
              )
              .trim();
          break;
        }
      }
      if (matchedLine != null) {
        hits.add((item: entry.item, excerpt: matchedLine));
      }
    }
    return hits;
  }

  /// Upserts a Markdown note's text into the cached content index immediately
  /// so FTS5 search and backlinks reflect edits before the next full sweep.
  Future<void> indexCachedTextNow({
    required DriveItem item,
    required String content,
    required String cachePath,
  }) async {
    try {
      await _db.upsertCachedContentIndex(
        itemId: item.id,
        updatedAt: item.updatedAt.millisecondsSinceEpoch,
        modifiedAt: DateTime.now().toUtc().millisecondsSinceEpoch,
        cachePath: cachePath,
        content: content,
      );
    } catch (_) {}
  }

  static String _markdownStem(String name) {
    final trimmed = name.trim();
    final lower = trimmed.toLowerCase();
    for (final ext in const ['.markdown', '.mdown', '.md']) {
      if (lower.endsWith(ext) && trimmed.length > ext.length) {
        return trimmed.substring(0, trimmed.length - ext.length);
      }
    }
    return trimmed;
  }

  @override
  void dispose() {
    _disposed = true;
    _autoPushTimer?.cancel();
    _playbackSyncTimer?.cancel();
    _periodicSyncTimer?.cancel();
    _searchDebounce?.cancel();
    _reloadDebounce?.cancel();
    _transferProgressThrottle?.cancel();
    _cancelAllActiveTransfers();
    audioPlayback.dispose();
    transfersTick.dispose();
    unawaited(_mcpServer.stop().catchError((Object _) {}));
    unawaited(_streamServer.dispose().catchError((Object _) {}));
    unawaited(_background.stop().catchError((Object _) {}));
    unawaited(_telegram.disconnect().catchError((Object _) {}));
    unawaited(_db.close().catchError((Object _) {}));
    super.dispose();
  }
}
