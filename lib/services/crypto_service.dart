import 'dart:convert';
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
  static const int _headerLength = 4 + 1 + _saltLength + _nonceLength + _macLength;
  static const int _pbkdf2Iterations = 100000;

  final AesGcm _aesGcm = AesGcm.with256bits();
  final Pbkdf2 _pbkdf2 = Pbkdf2(
    macAlgorithm: Hmac.sha256(),
    iterations: _pbkdf2Iterations,
    bits: 256,
  );
  final Random _random = Random.secure();

  Uint8List _randomBytes(int length) {
    final out = Uint8List(length);
    for (var i = 0; i < length; i++) {
      out[i] = _random.nextInt(256);
    }
    return out;
  }

  Future<SecretKey> _deriveKey(String passphrase, List<int> salt) {
    return _pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(passphrase)),
      nonce: salt,
    );
  }

  bool isEncryptedBlob(Uint8List data) {
    if (data.length < _headerLength) return false;
    for (var i = 0; i < _magic.length; i++) {
      if (data[i] != _magic[i]) return false;
    }
    return data[4] == _version;
  }

  Future<Uint8List> encrypt(Uint8List plaintext, String passphrase) async {
    final salt = _randomBytes(_saltLength);
    final nonce = _randomBytes(_nonceLength);
    final key = await _deriveKey(passphrase, salt);

    final box = await _aesGcm.encrypt(
      plaintext,
      secretKey: key,
      nonce: nonce,
    );

    final out = BytesBuilder(copy: false)
      ..add(_magic)
      ..addByte(_version)
      ..add(salt)
      ..add(nonce)
      ..add(box.mac.bytes)
      ..add(box.cipherText);
    return out.toBytes();
  }

  Future<Uint8List> decrypt(Uint8List envelope, String passphrase) async {
    if (!isEncryptedBlob(envelope)) {
      throw const FormatException('Not a valid FerroGram encrypted payload.');
    }
    final saltStart = 5;
    final nonceStart = saltStart + _saltLength;
    final macStart = nonceStart + _nonceLength;
    final cipherStart = macStart + _macLength;

    final salt = envelope.sublist(saltStart, nonceStart);
    final nonce = envelope.sublist(nonceStart, macStart);
    final macBytes = envelope.sublist(macStart, cipherStart);
    final cipherText = envelope.sublist(cipherStart);

    final key = await _deriveKey(passphrase, salt);
    final secretBox = SecretBox(
      cipherText,
      nonce: nonce,
      mac: Mac(macBytes),
    );
    final clear = await _aesGcm.decrypt(secretBox, secretKey: key);
    return Uint8List.fromList(clear);
  }

  static String sha256Hex(List<int> bytes) {
    return crypto.sha256.convert(bytes).toString();
  }

  static String md5Hex(List<int> bytes) {
    return crypto.md5.convert(bytes).toString();
  }
}
