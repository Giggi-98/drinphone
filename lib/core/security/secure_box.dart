import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'dpapi_box.dart';

/// Contenitore di testo cifrato persistito su file locale.
///
/// Su Windows usa [DpapiBox] (DPAPI utente/PC + sale locale); sulle altre
/// piattaforme (Android, Linux, macOS) usa [AesGcmBox] con chiave master a
/// 256 bit custodita nello storage sicuro di sistema (Keystore / libsecret /
/// Keychain). Entrambe le implementazioni sono inviabili dentro `Isolate.run`.
abstract interface class SecureBox {
  String get path;
  bool get exists;
  Future<void> write(String plain);
  Future<String?> read();
  Future<void> clear();
}

/// Apre il contenitore cifrato predefinito della piattaforma corrente.
///
/// Su Windows usa DPAPI e ignora [masterKey]; fuori Windows richiede
/// [masterKey] ottenuta da [SecureBoxKey.loadOrCreate] sul thread principale.
SecureBox defaultSecureBox(String path, {Uint8List? masterKey}) {
  if (Platform.isWindows) return DpapiBox(path);
  if (masterKey == null || masterKey.length != 32) {
    throw StateError(
      'Chiave master AES-GCM mancante o non valida per SecureBox su '
      '${Platform.operatingSystem}.',
    );
  }
  return AesGcmBox(path, masterKey);
}

/// Scrittura atomica su file temporaneo + rinomina: mai un file a metà.
Future<void> writeSecureEnvelope(
  String path,
  Map<String, Object?> envelope,
) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  final tmp = File('$path.tmp');
  await tmp.writeAsString(jsonEncode(envelope), flush: true);
  await tmp.rename(path);
}

/// Elimina il file se presente.
Future<void> clearSecureFile(String path) async {
  final file = File(path);
  if (await file.exists()) await file.delete();
}

/// Chiave master a 256 bit per [AesGcmBox], generata una sola volta e custodita
/// in [FlutterSecureStorage] (Android Keystore / Keychain / libsecret).
abstract final class SecureBoxKey {
  static const storageKey = 'drinphone_storage_master_key_v1';

  static Future<Uint8List> loadOrCreate({
    FlutterSecureStorage? storage,
  }) async {
    final store = storage ?? const FlutterSecureStorage();
    final existing = await store.read(key: storageKey);
    if (existing != null && existing.isNotEmpty) {
      try {
        final decoded = base64Decode(existing);
        if (decoded.length == 32) return Uint8List.fromList(decoded);
      } catch (_) {}
    }
    final rnd = Random.secure();
    final bytes = Uint8List.fromList(
      List<int>.generate(32, (_) => rnd.nextInt(256)),
    );
    await store.write(key: storageKey, value: base64Encode(bytes));
    return bytes;
  }
}

/// Contenitore cifrato AES-256-GCM portabile (`AESGCM1`), utilizzabile sia sul
/// thread UI sia dentro `Isolate.run` passando la sola chiave [Uint8List].
class AesGcmBox implements SecureBox {
  AesGcmBox(this.path, Uint8List keyBytes)
    : assert(keyBytes.length == 32),
      _keyBytes = Uint8List.fromList(keyBytes);

  @override
  final String path;
  final Uint8List _keyBytes;

  static const _magic = 'AESGCM1';

  @override
  bool get exists => File(path).existsSync();

  @override
  Future<void> write(String plain) async {
    final algo = AesGcm.with256bits();
    final nonce = Uint8List.fromList(
      List<int>.generate(12, (_) => Random.secure().nextInt(256)),
    );
    final box = await algo.encrypt(
      utf8.encode(plain),
      secretKey: SecretKeyData(_keyBytes),
      nonce: nonce,
      aad: utf8.encode(_magic),
    );
    await writeSecureEnvelope(path, {
      'format': _magic,
      'nonce': base64Encode(box.nonce),
      'cipher': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    });
  }

  /// Null se assente, corrotto o cifrato con una chiave diversa.
  @override
  Future<String?> read() async {
    final file = File(path);
    if (!await file.exists()) return null;
    try {
      final j = jsonDecode(await file.readAsString()) as Map<String, dynamic>;
      if (j['format'] != _magic) return null;
      final algo = AesGcm.with256bits();
      final clear = await algo.decrypt(
        SecretBox(
          base64Decode(j['cipher'] as String),
          nonce: base64Decode(j['nonce'] as String),
          mac: Mac(base64Decode(j['mac'] as String)),
        ),
        secretKey: SecretKeyData(_keyBytes),
        aad: utf8.encode(_magic),
      );
      return utf8.decode(clear);
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> clear() => clearSecureFile(path);
}
