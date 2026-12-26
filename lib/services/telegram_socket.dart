import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:tg/tg.dart' as tg;

/// `dart:io` TCP socket adapter for `tg`'s [tg.SocketAbstraction].
///
/// `tg` subscribes to [receiver] twice on the same socket: once during
/// `Client.authorize()` (unencrypted DH exchange) and again when constructing
/// `Client` (encrypted transport). Because `dart:io`'s [Socket] is a
/// single-subscription stream, this adapter fans it out through a single
/// broadcast [StreamController] so the underlying socket stays open across
/// both subscriptions.
class TelegramIoSocket extends tg.SocketAbstraction {
  TelegramIoSocket(this._socket, {this.onDisconnected}) {
    _controller = StreamController<Uint8List>.broadcast();
    _subscription = _socket.listen(
      (data) {
        if (!_controller.isClosed) {
          _controller.add(data);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        // Close the broadcast stream cleanly instead of forwarding socket
        // errors into tg's listener (which attaches no onError handler and
        // would otherwise throw an uncaught async exception).
        if (!_controller.isClosed) {
          unawaited(_controller.close());
        }
        _notifyDisconnected();
      },
      onDone: () {
        if (!_controller.isClosed) {
          _controller.close();
        }
        _notifyDisconnected();
      },
      cancelOnError: false,
    );
    // Asynchronous write failures (e.g. broken pipe / reset by peer) surface
    // on Socket.done rather than throwing synchronously from Socket.add().
    unawaited(
      _socket.done.catchError((Object _) {
        _notifyDisconnected();
      }),
    );
  }

  final Socket _socket;
  final void Function()? onDisconnected;
  late final StreamController<Uint8List> _controller;
  late final StreamSubscription<Uint8List> _subscription;
  bool _closed = false;
  bool _notified = false;

  void _notifyDisconnected() {
    if (_notified || _closed) return;
    _notified = true;
    _closed = true;
    try {
      _socket.destroy();
    } catch (_) {}
    unawaited(_subscription.cancel().catchError((Object _) {}));
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
    onDisconnected?.call();
  }

  @override
  Stream<Uint8List> get receiver => _controller.stream;

  @override
  Future<void> send(List<int> data) {
    if (_closed) {
      return Future.error(StateError('Telegram socket is closed.'));
    }
    try {
      // Queue directly onto the dart:io Socket without awaiting flush() per
      // packet so parallel MTProto requests pipeline over TCP instead of
      // head-of-line stalling behind each flush completion.
      _socket.add(data);
      return Future.value();
    } catch (error, stackTrace) {
      return Future.error(error, stackTrace);
    }
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    _notified = true;
    try {
      _socket.destroy();
    } catch (_) {}
    try {
      await _subscription.cancel().timeout(const Duration(seconds: 1));
    } catch (_) {}
    if (!_controller.isClosed) {
      unawaited(_controller.close());
    }
  }
}
