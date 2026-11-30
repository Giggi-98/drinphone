// Credenziali OpenAPI Yeastar (Client ID/Secret).
//
// ─── PERCHÉ NON BASTA flutter_secure_storage ───
// Su Windows flutter_secure_storage tiene la chiave AES nel Gestore
// credenziali: qualunque processo dello stesso utente la legge con CredRead.
// Su Windows usiamo DPAPI ([DpapiBox]) legato a utente + PC + entropia
// applicativa + sale casuale (DECISIONS 2026-10-28). Su Android e altre
// piattaforme [AesGcmBox] cifra in AES-256-GCM con chiave master a 256 bit
// custodita nello storage sicuro della piattaforma (Keystore/Keychain/libsecret).
//
// Sola scrittura per la UI: l'unico lettore è [load], usato dal client API.
import 'dart:convert';

import 'secure_box.dart';

export 'dpapi_box.dart' show DpapiBox;
export 'secure_box.dart'
    show AesGcmBox, SecureBox, SecureBoxKey, defaultSecureBox;

class ApiCredentials {
  const ApiCredentials({
    required this.baseUrl,
    required this.clientId,
    required this.clientSecret,
    this.ownExtension = '',
  });

  /// Es. `https://drin.ras.yeastar.com` o `https://192.168.1.10:8088`.
  final String baseUrl;
  final String clientId;
  final String clientSecret;

  /// Interno dell'utente su questo PBX, scelto da chi inserisce le
  /// credenziali: l'unico che l'app legge e modifica con questa chiave, e solo
  /// se coincide con lo username SIP (DECISIONS 2026-10-30 "Modello di
  /// fiducia"). '' = nessuno (credenziali salvate prima di questa versione).
  final String ownExtension;

  // Mai stampare ID o Secret.
  @override
  String toString() => 'ApiCredentials($baseUrl)';
}

class ApiCredentialStore {
  ApiCredentialStore(this.path, {SecureBox? box})
    : _box = box ?? defaultSecureBox(path);

  final String path;
  final SecureBox _box;

  bool get isSet => _box.exists;

  Future<void> save(ApiCredentials c) => _box.write(
    jsonEncode({
      'baseUrl': c.baseUrl,
      'clientId': c.clientId,
      'clientSecret': c.clientSecret,
      'ownExtension': c.ownExtension,
    }),
  );

  /// Unico punto di lettura: il client API all'avvio. Null se assenti o se il
  /// file non è decifrabile da questo utente/PC/app.
  Future<ApiCredentials?> load() async {
    final plain = await _box.read();
    if (plain == null) return null;
    try {
      final m = jsonDecode(plain) as Map<String, dynamic>;
      return ApiCredentials(
        baseUrl: m['baseUrl'] as String,
        clientId: m['clientId'] as String,
        clientSecret: m['clientSecret'] as String,
        ownExtension: m['ownExtension'] as String? ?? '',
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> clear() => _box.clear();
}
