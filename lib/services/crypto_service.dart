import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';

/// Pure-Dart AES-256-GCM encryption helper for FerroGram file chunks
/// and pinned index snapshots.
///
/// Envelope format (binary):
///   [0..4)   magic bytes: "FGEM"
///   [4]      format version: 0x01
///   [5..21)  16-byte random PBKDF2 salt
///   [21..33) 12-byte random AES-GCM nonce
///   [33..49) 16-byte AES-GCM authentication tag
///   [49..)   ciphertext
class CryptoService {
  static final Uint8List _magic = Uint8List.fromList(utf8.encode('FGEM'));
  static const int _version = 1;
  static const int _saltLength = 16;
  static const int _nonceLength = 12;
  static const int _macLength = 16;
  static const int headerLength = 4 + 1 + _saltLength + _nonceLength + _macLength;
  static const int _headerLength = headerLength;
  static const int _pbkdf2Iterations = 100000;

  final Random _random = Random.secure();

  Uint8List _randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _random.nextInt(256);
    }
    return out;
  }

  bool isEncryptedBlob(Uint8List data) {
    if (data.length < _headerLength) return false;
    for (var i = 0; i < _magic.length; i++) {
      if (data[i] != _magic[i]) return false;
    }
    return data[4] == _version;
  }

  /// `cryptography_flutter` accelerates PBKDF2 + AES-GCM on native platform
  /// threads (Android Conscrypt/BoringSSL, iOS/macOS CryptoKit) only when
  /// invoked from the root isolate where MethodChannels are registered.
  static bool get _useNativePlatformCrypto =>
      Platform.isAndroid || Platform.isIOS || Platform.isMacOS;

  Future<Uint8List> encrypt(Uint8List plaintext, String passphrase) async {
    final salt = _randomBytes(_saltLength);
    final nonce = _randomBytes(_nonceLength);
    if (_useNativePlatformCrypto) {
      try {
        return await _encryptRaw(plaintext, passphrase, salt, nonce);
      } catch (_) {
        // Fall through to pure-Dart isolate path if native channel unavailable.
      }
    }
    // Run PBKDF2 (100k iterations) + AES-256-GCM off the UI isolate using
    // TransferableTypedData to avoid extra multi-MB copies across isolates.
    final inputTransfer = TransferableTypedData.fromList([plaintext]);
    final outTransfer = await Isolate.run(
      () => _encryptInIsolate(inputTransfer, passphrase, salt, nonce),
    );
    return outTransfer.materialize().asUint8List();
  }

  static Future<TransferableTypedData> _encryptInIsolate(
    TransferableTypedData inputTransfer,
    String passphrase,
    Uint8List salt,
    Uint8List nonce,
  ) async {
    final plaintext = inputTransfer.materialize().asUint8List();
    final out = await _encryptRaw(plaintext, passphrase, salt, nonce);
    return TransferableTypedData.fromList([out]);
  }

  static Future<Uint8List> _encryptRaw(
    Uint8List plaintext,
    String passphrase,
    Uint8List salt,
    Uint8List nonce,
  ) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: _pbkdf2Iterations,
      bits: 256,
    );
    final key = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(passphrase)),
      nonce: salt,
    );
    final box = await AesGcm.with256bits().encrypt(
      plaintext,
      secretKey: key,
      nonce: nonce,
    );

    final cipherBytes = box.cipherText;
    final out = Uint8List(_headerLength + cipherBytes.length);
    var offset = 0;
    out.setRange(offset, offset + _magic.length, _magic);
    offset += _magic.length;
    out[offset++] = _version;
    out.setRange(offset, offset + _saltLength, salt);
    offset += _saltLength;
    out.setRange(offset, offset + _nonceLength, nonce);
    offset += _nonceLength;
    out.setRange(offset, offset + _macLength, box.mac.bytes);
    offset += _macLength;
    out.setRange(offset, offset + cipherBytes.length, cipherBytes);
    return out;
  }

  Future<Uint8List> decrypt(Uint8List envelope, String passphrase) async {
    if (!isEncryptedBlob(envelope)) {
      throw const FormatException('Not a valid FerroGram encrypted payload.');
    }
    if (_useNativePlatformCrypto) {
      try {
        return await _decryptRaw(envelope, passphrase);
      } catch (_) {
        // Fall through to pure-Dart isolate path if native channel unavailable.
      }
    }
    final inputTransfer = TransferableTypedData.fromList([envelope]);
    final outTransfer = await Isolate.run(
      () => _decryptInIsolate(inputTransfer, passphrase),
    );
    return outTransfer.materialize().asUint8List();
  }

  static Future<TransferableTypedData> _decryptInIsolate(
    TransferableTypedData inputTransfer,
    String passphrase,
  ) async {
    final envelope = inputTransfer.materialize().asUint8List();
    final bytes = await _decryptRaw(envelope, passphrase);
    return TransferableTypedData.fromList([bytes]);
  }

  static Future<Uint8List> _decryptRaw(
    Uint8List envelope,
    String passphrase,
  ) async {
    final saltStart = 5;
    final nonceStart = saltStart + _saltLength;
    final macStart = nonceStart + _nonceLength;
    final cipherStart = macStart + _macLength;

    final salt = Uint8List.sublistView(envelope, saltStart, nonceStart);
    final nonce = Uint8List.sublistView(envelope, nonceStart, macStart);
    final macBytes = Uint8List.sublistView(envelope, macStart, cipherStart);
    final cipherText = Uint8List.sublistView(envelope, cipherStart);

    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: _pbkdf2Iterations,
      bits: 256,
    );
    final key = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(passphrase)),
      nonce: salt,
    );
    final secretBox = SecretBox(
      cipherText,
      nonce: nonce,
      mac: Mac(macBytes),
    );
    final clear = await AesGcm.with256bits().decrypt(secretBox, secretKey: key);
    return clear is Uint8List ? clear : Uint8List.fromList(clear);
  }

  static const String passphraseCheckPlaintext = 'FERROGRAM_KEY_CHECK_V1';

  /// Produces a base64-encoded AES-256-GCM verification envelope that can be
  /// used to instantly confirm whether a passphrase matches previously saved data.
  Future<String> createPassphraseCheck(String passphrase) async {
    final encrypted = await encrypt(
      Uint8List.fromList(utf8.encode(passphraseCheckPlaintext)),
      passphrase,
    );
    return base64Encode(encrypted);
  }

  /// Returns `true` if [passphrase] successfully decrypts [encodedCheck].
  Future<bool> verifyPassphraseCheck(
    String encodedCheck,
    String passphrase,
  ) async {
    try {
      final bytes = base64Decode(encodedCheck);
      final clear = await decrypt(bytes, passphrase);
      return utf8.decode(clear) == passphraseCheckPlaintext;
    } catch (_) {
      return false;
    }
  }

  /// Derives a salted PBKDF2-HMAC-SHA256 hash record (`saltB64:hashB64`) for the
  /// local App Lock PIN.
  Future<String> hashPin(String pin) async {
    final salt = _randomBytes(16);
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: 60000,
      bits: 256,
    );
    final key = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(pin)),
      nonce: salt,
    );
    final bytes = await key.extractBytes();
    return '${base64Encode(salt)}:${base64Encode(bytes)}';
  }

  /// Constant-time verification of a local App Lock [pin] against [storedHash].
  Future<bool> verifyPin(String pin, String storedHash) async {
    final parts = storedHash.split(':');
    if (parts.length != 2) return false;
    try {
      final salt = base64Decode(parts[0]);
      final expected = base64Decode(parts[1]);
      final pbkdf2 = Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: 60000,
        bits: 256,
      );
      final key = await pbkdf2.deriveKey(
        secretKey: SecretKey(utf8.encode(pin)),
        nonce: salt,
      );
      final actual = await key.extractBytes();
      if (actual.length != expected.length) return false;
      var diff = 0;
      for (var i = 0; i < actual.length; i++) {
        diff |= actual[i] ^ expected[i];
      }
      return diff == 0;
    } catch (_) {
      return false;
    }
  }

  static String sha256Hex(List<int> bytes) {
    return crypto.sha256.convert(bytes).toString();
  }

  /// Computes a streaming SHA-256 hex digest for [filePath] without loading the
  /// entire file into memory.
  static Future<String> sha256File(String filePath) async {
    final file = File(filePath);
    final digest = await crypto.sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  static String md5Hex(List<int> bytes) {
    return crypto.md5.convert(bytes).toString();
  }

  static Future<String> md5HexAsync(Uint8List bytes) {
    if (bytes.length < 256 * 1024) {
      return Future.value(md5Hex(bytes));
    }
    return Isolate.run(() => crypto.md5.convert(bytes).toString());
  }
}
