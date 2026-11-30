import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drinphone/core/app_paths.dart';
import 'package:drinphone/core/pbx/pbx_cache.dart';
import 'package:drinphone/core/pbx/yeastar_api.dart';
import 'package:drinphone/core/security/api_credential_store.dart';
import 'package:drinphone/core/security/cdr_db_store.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('drin_secure_box');
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Uint8List keyWithByte(int v) =>
      Uint8List.fromList(List<int>.filled(32, v));

  test('AesGcmBox: cifra/decifra, rifiuta manomissione e chiave errata', () async {
    final path = '${tmp.path}${Platform.pathSeparator}secret.box';
    final box = AesGcmBox(path, keyWithByte(7));
    expect(box.exists, isFalse);
    expect(await box.read(), isNull);

    await box.write('segreto-pbx');
    expect(box.exists, isTrue);
    expect(await box.read(), 'segreto-pbx');

    // Chiave errata non apre il file.
    final wrongKey = AesGcmBox(path, keyWithByte(8));
    expect(await wrongKey.read(), isNull);

    // Manomissione del MAC o del ciphertext fa fallire l'autenticazione GCM.
    final j =
        jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
    final cipher = base64Decode(j['cipher'] as String);
    cipher[0] ^= 0xff;
    j['cipher'] = base64Encode(cipher);
    File(path).writeAsStringSync(jsonEncode(j));
    expect(await box.read(), isNull);

    await box.clear();
    expect(box.exists, isFalse);
  });

  test('SecureBoxKey genera una chiave a 256 bit e la riusa', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final first = await SecureBoxKey.loadOrCreate();
    expect(first.length, 32);
    final second = await SecureBoxKey.loadOrCreate();
    expect(second, equals(first));
  });

  test('ApiCredentialStore, CdrDbStore e PbxCache con AesGcmBox (anche Isolate)', () async {
    final sep = Platform.pathSeparator;
    final key = keyWithByte(42);

    final apiPath = '${tmp.path}${sep}api.box';
    final apiStore = ApiCredentialStore(apiPath, box: AesGcmBox(apiPath, key));
    await apiStore.save(
      const ApiCredentials(
        baseUrl: 'https://pbx.example.com',
        clientId: 'cid',
        clientSecret: 'csec',
        ownExtension: '305',
      ),
    );
    final loadedApi = await apiStore.load();
    expect(loadedApi?.baseUrl, 'https://pbx.example.com');
    expect(loadedApi?.clientSecret, 'csec');
    expect(loadedApi?.ownExtension, '305');

    final cdrPath = '${tmp.path}${sep}cdr.box';
    final cdrStore = CdrDbStore(cdrPath, box: AesGcmBox(cdrPath, key));
    await cdrStore.save(
      const CdrDbCredentials(
        host: '10.0.0.5',
        user: 'cdr',
        password: 'pw',
        wholePbx: true,
      ),
    );
    final loadedCdr = await cdrStore.load();
    expect(loadedCdr?.host, '10.0.0.5');
    expect(loadedCdr?.password, 'pw');
    expect(loadedCdr?.wholePbx, isTrue);

    // PbxCache usa Isolate.run() sia su save() sia su load().
    final cachePath = '${tmp.path}${sep}cache.box';
    final cache = PbxCache(cachePath, box: AesGcmBox(cachePath, key));
    await cache.save(
      const [PbxExtension(id: 1, number: '201', name: 'Mario')],
      const [PbxOrg(id: 10, parentId: 0, name: 'Ufficio', depth: 0, extIds: {1})],
      const [
        PbxContact(
          id: 9,
          name: 'Cliente',
          company: 'Acme',
          numbers: [('Cellulare', '3331234567')],
        ),
      ],
      recordCode: '*1',
    );
    await cache.saved;

    final restored = await cache.load();
    expect(restored, isNotNull);
    expect(restored!.directory.single.name, 'Mario');
    expect(restored.orgs.single.name, 'Ufficio');
    expect(restored.contacts.single.numbers.single.$2, '3331234567');
    expect(restored.recordCode, '*1');
  });

  test('AppPaths.forRoot costruisce percorsi coerenti', () {
    final sep = Platform.pathSeparator;
    final p = AppPaths.forRoot(
      '${tmp.path}${sep}app',
      recordingsDir: '${tmp.path}${sep}rec',
    );
    expect(p.recordings, '${tmp.path}${sep}rec');
    expect(p.settingsFile, '${tmp.path}${sep}app${sep}settings.json');
    expect(
      p.apiCredentialsFileFor('a'),
      '${tmp.path}${sep}app${sep}yeastar-api-a.dpapi',
    );
    expect(
      p.pbxCacheFileFor('a'),
      '${tmp.path}${sep}app${sep}pbx-cache-a.dpapi',
    );
  });
}
