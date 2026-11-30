import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drinphone/app/phone_controller.dart';
import 'package:drinphone/core/pbx/pbx_cache.dart';
import 'package:drinphone/core/pbx/pbx_cdr.dart';
import 'package:drinphone/core/pbx/pbx_connection.dart';
import 'package:drinphone/core/pbx/pbx_sync.dart';
import 'package:drinphone/core/pbx/yeastar_api.dart';
import 'package:drinphone/core/platform/audio_player.dart';
import 'package:drinphone/core/security/api_credential_store.dart';
import 'package:drinphone/core/security/cdr_db_store.dart';
import 'package:drinphone/core/security/settings_store.dart';
import 'package:drinphone/core/sip/sip_engine.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_sip_engine.dart';
import 'pbx_cdr_test.dart' show FakeCdrDb;

const _id = 'CLIENT-ID-123';
const _secret = 'CLIENT-SECRET-xyz';

/// Finto PBX Yeastar: registra le richieste e risponde come da documentazione.
class FakePbx {
  late HttpServer server;
  final requests = <HttpRequest>[];
  final bodies = <String>[];

  /// Ultimo WebSocket eventi aperto dal client e messaggi ricevuti.
  WebSocket? events;
  final eventMessages = <String>[];

  /// Risposte di call/query per tipo; null = errore (PBX senza la funzione).
  Map<String, List<Map<String, Object>>>? calls;
  List<Map<String, Object>> conferences = const [];
  bool rejectExtendedTopics = false;

  /// extension/list in errore (token valido ma elenco negato).
  bool failExtensionList = false;

  /// Se attivo, espone i permessi di monitoraggio del gruppo interni per il 305.
  bool allowMonitor305 = false;
  bool include305InQueue = false;

  /// Richiesta a [holdPath] trattenuta finché [release] non completa.
  String? holdPath;
  final holdArrived = Completer<void>();
  final release = Completer<void>();

  String get baseUrl => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      if (req.uri.path == '/openapi/v1.0/subscribe' &&
          WebSocketTransformer.isUpgradeRequest(req)) {
        final ws = await WebSocketTransformer.upgrade(req);
        events = ws;
        ws.listen((m) {
          eventMessages.add('$m');
          if ('$m'.contains('topic_list')) {
            if (rejectExtendedTopics && '$m'.contains('30015')) {
              ws.add(jsonEncode({'errcode': 40002, 'errmsg': 'UNSUPPORTED'}));
            } else {
              ws.add(jsonEncode({'errcode': 0, 'errmsg': 'SUCCESS'}));
            }
          }
        });
        return;
      }
      requests.add(req);
      final body = await utf8.decoder.bind(req).join();
      bodies.add(body);
      if (req.uri.path == holdPath) {
        if (!holdArrived.isCompleted) holdArrived.complete();
        await release.future;
      }
      if (req.uri.path.startsWith('/openapi/v1.0/audio/')) {
        req.response
          ..statusCode = 200
          ..headers.contentType = ContentType('audio', 'wav')
          ..add(utf8.encode('RIFF-FAKE-WAV-${req.uri.path.split('/').last}'));
        await req.response.close();
        return;
      }
      Map<String, Object> reply;
      switch (req.uri.path) {
        case '/openapi/v1.0/get_token':
          final b = jsonDecode(body) as Map<String, dynamic>;
          reply = b['username'] == _id && b['password'] == _secret
              ? {
                  'errcode': 0,
                  'errmsg': 'SUCCESS',
                  'access_token_expire_time': 1800,
                  'access_token': 'AT1',
                  'refresh_token_expire_time': 86400,
                  'refresh_token': 'RT1',
                }
              : {'errcode': 10004, 'errmsg': 'FAILURE'};
        case '/openapi/v1.0/extension/list' when failExtensionList:
          reply = {'errcode': 10001, 'errmsg': 'FAILURE'};
        case '/openapi/v1.0/extension/list':
          final page = int.parse(req.uri.queryParameters['page']!);
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'total_number': 3,
            'data': page == 1
                ? [
                    {
                      'id': 11,
                      'number': '301',
                      'caller_id_name': 'Paolo Guerra',
                      'presence_status': 'available',
                    },
                    {'id': 15, 'number': '305', 'caller_id_name': 'Giggi'},
                  ]
                : [
                    {
                      'id': 50,
                      'number': '350',
                      'caller_id_name': 'Jack Egards',
                      'email_addr': 'j@x.it',
                    },
                  ],
          };
        case '/openapi/v1.0/organization/list':
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'organization_list': [
              {
                'id': 1,
                'name': 'Econnet',
                'parent_id': 0,
                'ext_list': [11, 15, 50],
                'children': [
                  {
                    'id': 2,
                    'name': 'Commerciale',
                    'parent_id': 1,
                    'ext_list': [11],
                  },
                ],
              },
            ],
          };
        case '/openapi/v1.0/company_contact/list':
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'total_number': 1,
            'data': [
              {
                'id': 7,
                'contact_name': 'Mario Rossi',
                'company': 'Fornitore Srl',
                'business': '02 5550 1234',
                'mobile': '',
                'business_fax': '02 5550 9999',
                'phonebook_list': [
                  {'id': 1, 'name': 'Fornitori'},
                ],
              },
            ],
          };
        case '/openapi/v1.0/call/query' when calls != null:
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'data': calls![req.uri.queryParameters['type']] ?? const [],
          };
        case '/openapi/v1.0/conference/query_in_session':
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'data': conferences,
          };
        case '/openapi/v1.0/extension/get':
          final id = int.parse(req.uri.queryParameters['id'] ?? '15');
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'data': {
              'id': id,
              'number': const {11: '301', 15: '305', 50: '350'}[id] ?? '',
              'presence_status': 'available',
              'custom_presence_status': 'Ufficio',
              'enb_vm': 1,
              'enb_vm_pin': 1,
              'vm_pin': '6666',
              'new_vm_notification': 'with_attach',
              'vm_after_notification': 'mark_read',
              'reg_password': 'segreta',
              'enb_all_busy_mode_for_endpoints': 1,
              'presence_list': [
                {
                  'status': 'available',
                  'enb_in_always_forward': 0,
                  'ring_timeout': 60,
                  'enb_ring_mobile': 0,
                  'enb_accept_call_from_rg': 1,
                },
                {
                  'status': 'off_work',
                  'enb_ex_always_forward': 1,
                  'ex_always_forward_dest': 'extension',
                  'ex_always_forward_value': '11',
                  'enb_in_busy_forward': 1,
                  'in_busy_forward_dest': 'ext_vm',
                },
              ],
            },
          };
        case '/openapi/v1.0/extension/update':
          reply = {'errcode': 0, 'errmsg': 'SUCCESS'};
        case '/openapi/v1.0/feature_code/get':
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'feature_code': {
              'enb_auto_record': 1,
              'auto_record': '*4',
              'enb_park': 1,
              'park': '*5',
              'enb_ext_pickup': 1,
              'ext_pickup': '*04',
              'enb_pickup': 1,
              'pickup': '*4',
              'enb_park_on_slots': 1,
              'park_start': '6000',
              'park_end': '6002',
              'enb_listen': 1,
              'enb_whisper': 1,
              'enb_barge_in': 1,
            },
          };
        case '/openapi/v1.0/ringgroup/list':
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'total_number': 1,
            'data': [
              {
                'id': 1,
                'name': 'RING_SKILLWORKS',
                'number': '6300',
                'members': [11, 15],
              },
            ],
          };
        case '/openapi/v1.0/queue/list':
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'total_number': 1,
            'data': [
              {
                'id': 2,
                'name': 'Econnet Whitelist',
                'number': '6400',
                'static_agent_list': [11, if (include305InQueue) 15],
                'dynamic_agent_list': [50],
              },
            ],
          };
        case '/openapi/v1.0/vm_group/list':
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'total_number': 1,
            'data': [
              {
                'id': 3,
                'name': 'Segreteria Yeastar Academy',
                'number': '6120',
              },
            ],
          };
        case '/openapi/v1.0/extensiongroup/list':
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'data': [
              {'id': 1, 'name': 'DefaultExtensionGroup'},
            ],
          };
        case '/openapi/v1.0/extensiongroup/query':
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'data': [
              {
                'id': 1,
                'name': 'DefaultExtensionGroup',
                'mgr_enb_monitor': 1,
                'user_enb_monitor': allowMonitor305 ? 1 : 0,
                'members': [
                  {'ext_id': 15, 'ext_num': '305', 'role': 'user'},
                ],
              },
            ],
          };
        case '/openapi/v1.0/call/transfer' ||
            '/openapi/v1.0/call/hangup' ||
            '/openapi/v1.0/call/record_start' ||
            '/openapi/v1.0/call/listen' ||
            '/openapi/v1.0/queue/agent_pause' ||
            '/openapi/v1.0/agent/pause':
          reply = {'errcode': 0, 'errmsg': 'SUCCESS'};
        case '/openapi/v1.0/vm/download':
          final msgId = req.uri.queryParameters['msg_id'] ?? 'm1';
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'file': 'vm_$msgId.wav',
            'download_resource_url': '/openapi/v1.0/audio/vm_$msgId.wav',
          };
        case '/openapi/v1.0/recording/list':
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'total_number': 1,
            'data': [
              {
                'id': 91,
                'uid': 'UID-REC-1',
                'file': 'rec_2026.wav',
                'time': '2026/11/10 15:39:03',
                'duration': 42,
                'size': 256000,
                'call_from': 'Mario<301>',
                'call_to': 'Luigi<305>',
              },
            ],
          };
        case '/openapi/v1.0/recording/download':
          final id = req.uri.queryParameters['id'] ?? '91';
          reply = {
            'errcode': 0,
            'errmsg': 'SUCCESS',
            'file': 'rec_$id.wav',
            'download_resource_url': '/openapi/v1.0/audio/rec_$id.wav',
          };
        case '/openapi/v1.0/del_token':
          reply = {'errcode': 0, 'errmsg': 'SUCCESS'};
        default:
          reply = {'errcode': 1, 'errmsg': 'FAILURE'};
      }
      req.response
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(reply));
      await req.response.close();
    });
  }
}

void main() {
  late FakePbx pbx;
  late Directory tmp;

  setUp(() async {
    pbx = FakePbx();
    await pbx.start();
    tmp = await Directory.systemTemp.createTemp('drinphone_api');
  });

  tearDown(() async {
    await pbx.server.close(force: true);
    await tmp.delete(recursive: true);
  });

  test('token, User-Agent, paginazione e revoca come da specifica', () async {
    final api = YeastarApi(
      ApiCredentials(
        baseUrl: pbx.baseUrl,
        clientId: _id,
        clientSecret: _secret,
      ),
    );
    await api.connect();
    final list = await api.listExtensions();
    await api.close();

    expect(list.map((e) => e.number), ['301', '305', '350']);
    expect(list.first.presence, 'available');
    final paths = pbx.requests.map((r) => r.uri.path).toList();
    expect(paths, [
      '/openapi/v1.0/get_token',
      '/openapi/v1.0/extension/list',
      '/openapi/v1.0/extension/list',
      '/openapi/v1.0/del_token',
    ]);
    expect(
      pbx.requests.every(
        (r) => r.headers.value('user-agent') == 'DrinPhone/0.1.0',
      ),
      isTrue,
    );
    expect(
      pbx.requests.first.uri.queryParameters,
      isNot(contains('access_token')),
    );
    expect(pbx.requests[1].uri.queryParameters['access_token'], 'AT1');
    expect(pbx.requests.last.uri.queryParameters['access_token'], 'AT1');
  });

  test(
    'credenziali errate: eccezione senza URL né token nel messaggio',
    () async {
      final api = YeastarApi(
        ApiCredentials(
          baseUrl: pbx.baseUrl,
          clientId: _id,
          clientSecret: 'sbagliato',
        ),
      );
      Object? err;
      try {
        await api.connect();
      } catch (e) {
        err = e;
      }
      expect(err, isA<YeastarApiException>());
      expect(
        '$err',
        allOf(
          contains('get_token'),
          isNot(contains('http')),
          isNot(contains(_secret)),
        ),
      );
      await api.close();
    },
  );

  test(
    'DPAPI: file senza ID/Secret in chiaro, illeggibile se manomesso',
    () async {
      final store = ApiCredentialStore(
        '${tmp.path}${Platform.pathSeparator}api.dpapi',
      );
      await store.save(
        ApiCredentials(
          baseUrl: 'https://pbx.test',
          clientId: _id,
          clientSecret: _secret,
        ),
      );
      final raw = await File(store.path).readAsString();
      expect(
        raw,
        allOf(
          isNot(contains(_id)),
          isNot(contains(_secret)),
          isNot(contains('pbx.test')),
        ),
      );
      final back = await store.load();
      expect(back!.clientSecret, _secret);

      // Sale diverso = entropia diversa: DPAPI rifiuta, load restituisce null.
      final j = jsonDecode(raw) as Map<String, dynamic>;
      j['salt'] = base64Encode(List.filled(32, 7));
      await File(store.path).writeAsString(jsonEncode(j));
      expect(await store.load(), isNull);
    },
    skip: !Platform.isWindows,
  );

  Future<PhoneController> controllerWith(
    FakeSipEngine engine,
    Map<String, String> pbxUrls, {
    PbxCache Function(String id)? cacheFor,
    Map<String, int> sync = const {},
    CdrSourceOpener? cdrOpener,
  }) async {
    FlutterSecureStorage.setMockInitialValues({});
    final sep = Platform.pathSeparator;
    ApiCredentialStore storeFor(String id) =>
        ApiCredentialStore('${tmp.path}${sep}api-$id.dpapi');
    for (final e in pbxUrls.entries) {
      await storeFor(e.key).save(
        ApiCredentials(
          baseUrl: e.value,
          clientId: _id,
          clientSecret: _secret,
          ownExtension: '305',
        ),
      );
    }
    final settings = SettingsStore('${tmp.path}${sep}s.json');
    await settings.save(
      Settings(
        accounts: const [
          SipAccount(username: '305', password: 'p', domain: '127.0.0.1'),
        ],
        extensions: const [
          Extension('Manuale', '400'),
          Extension('Doppione', '301'),
        ],
        pbx: [
          for (final id in pbxUrls.keys)
            PbxConnectionInfo(id, 'PBX $id', sync: sync),
        ],
      ),
    );
    final phone = PhoneController(
      engine,
      settings,
      engineDataDir: tmp.path,
      logDir: tmp.path,
      apiStoreFor: storeFor,
      cacheFor: cacheFor,
      cdrStoreFor: (id) =>
          CdrDbStore('${tmp.path}${Platform.pathSeparator}db-$id.dpapi'),
      cdrOpener: cdrOpener,
    );
    await phone.init();
    await phone.connectionsStarted;
    return phone;
  }

  test('cache dati PBX: cifrata su disco, mostrata subito anche a PBX irraggiungibile', () async {
    final sep = Platform.pathSeparator;
    final path = '${tmp.path}${sep}cache-a.dpapi';
    PbxCache cacheFor(String id) => PbxCache(path);
    var phone = await controllerWith(FakeSipEngine(), {
      'a': pbx.baseUrl,
    }, cacheFor: cacheFor);
    for (var i = 0; i < 50 && !File(path).existsSync(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await phone.shutdown();
    // Nomi di interni e contatti mai in chiaro.
    final raw = await File(path).readAsString();
    expect(raw, isNot(contains('Paolo Guerra')));
    expect(raw, isNot(contains('Mario')));

    // Secondo avvio con il PBX giù: dati della volta scorsa a schermo.
    phone = await controllerWith(FakeSipEngine(), {
      'a': 'http://127.0.0.1:1',
    }, cacheFor: cacheFor);
    final conn = phone.connections.single;
    expect(conn.ok, isFalse);
    expect(conn.directory.map((e) => e.number), contains('301'));
    expect(conn.orgs.length, 2);
    expect(conn.contacts.single.numbers, [('Ufficio', '02 5550 1234')]);
    await phone.shutdown();
  }, skip: !Platform.isWindows);

  test(
    'accesso con cache fresca: rubrica non riscaricata, sì con Sincronizza ora',
    () async {
      final sep = Platform.pathSeparator;
      final path = '${tmp.path}${sep}cache-a.dpapi';
      PbxCache cacheFor(String id) => PbxCache(path);
      int contactReads() => pbx.requests
          .where((r) => r.uri.path.endsWith('company_contact/list'))
          .length;
      final base = contactReads();
      var phone = await controllerWith(FakeSipEngine(), {
        'a': pbx.baseUrl,
      }, cacheFor: cacheFor);
      for (var i = 0; i < 50 && !File(path).existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await phone.shutdown();
      expect(contactReads() - base, 1);

      phone = await controllerWith(FakeSipEngine(), {
        'a': pbx.baseUrl,
      }, cacheFor: cacheFor);
      final conn = phone.connections.single;
      expect(conn.ok, isTrue);
      expect(conn.contacts.single.name, 'Mario Rossi');
      expect(contactReads() - base, 1);

      await phone.resync();
      expect(contactReads() - base, 2);
      await phone.shutdown();
      await cacheFor('a').saved;
    },
    skip: !Platform.isWindows,
  );

  test('sincronizzazione: voci spente mai lette, scelte salvate', () async {
    int reads(String path) =>
        pbx.requests.where((r) => r.uri.path.endsWith(path)).length;
    final contacts0 = reads('company_contact/list');
    final vm0 = reads('vm/get');
    final ext0 = reads('extension/list');
    final phone = await controllerWith(
      FakeSipEngine(),
      {'a': pbx.baseUrl},
      sync: {'contacts': 0, 'voicemail': 0, 'extensions': 0, 'bogus': 5},
    );
    final conn = phone.connections.single;
    expect(conn.ok, isTrue);
    expect(reads('company_contact/list') - contacts0, 0);
    expect(reads('vm/get') - vm0, 0);
    // Gli interni non si spengono: 0 = predefinito.
    expect(reads('extension/list') - ext0, greaterThan(0));
    expect(conn.every(PbxSync.extensions), PbxSync.extensions.byDefault);
    expect(conn.every(PbxSync.orgs), PbxSync.orgs.byDefault);

    // "Sincronizza ora" rispetta le voci spente.
    await phone.resync();
    expect(reads('company_contact/list') - contacts0, 0);

    // Riaccesa: letta subito e salvata in settings.json.
    await phone.setSyncEvery(conn, PbxSync.contacts, const Duration(hours: 24));
    for (var i = 0; i < 50 && conn.syncing; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(reads('company_contact/list') - contacts0, 1);
    final saved = await SettingsStore(
      '${tmp.path}${Platform.pathSeparator}s.json',
    ).load();
    expect(saved.pbx.single.sync['contacts'], 86400);
    expect(saved.pbx.single.sync['voicemail'], 0);
    await phone.shutdown();
  });

  test(
    'controller: interni dal PBX uniti ai manuali, senza il proprio, in BLF',
    () async {
      final engine = FakeSipEngine();
      final phone = await controllerWith(engine, {'a': pbx.baseUrl});
      final conn = phone.connections.single;

      expect(conn.status, 'Sincronizzata · 3 interni, 2 reparti, 1 contatti');
      final mario = conn.contacts.single;
      expect(mario.numbers, [
        ('Ufficio', '02 5550 1234'),
      ]); // fax e vuoti esclusi
      expect(mario.phonebooks, ['Fornitori']);
      expect(phone.nameFor('+390255501234'), 'Mario Rossi');
      expect(phone.nameFor('350'), 'Jack Egards');
      expect(phone.contactsMatching('forn').single.$2.name, 'Mario Rossi');
      final hit = phone.search('mario').single;
      expect(
        (hit.name, hit.number, hit.label),
        ('Mario Rossi', '02 5550 1234', 'Ufficio'),
      );
      expect(phone.allExtensions.map((e) => e.number), ['400', '301', '350']);
      expect(phone.isManual(phone.allExtensions.first), isTrue);
      expect(phone.isManual(phone.allExtensions.last), isFalse);
      expect(conn.orgs.map((o) => (o.name, o.depth, o.parentId)), [
        ('Econnet', 0, 0),
        ('Commerciale', 1, 1),
      ]);
      expect(phone.presenceOf(phone.allExtensions[1]), 'available');

      phone.selectGroup('a:2');
      expect(phone.visibleExtensions.map((e) => e.number), ['301']);
      // Econnet include Commerciale (301): coi soli diretti il 301 sparisce.
      phone.selectGroup('a:1');
      expect(phone.visibleExtensions.map((e) => e.number), contains('301'));
      phone.setDirectMembersOnly(true);
      expect(
        phone.visibleExtensions.map((e) => e.number),
        isNot(contains('301')),
      );
      phone.setDirectMembersOnly(false);
      phone.selectGroup(null);
      expect(phone.visibleExtensions.length, 3);

      engine.registrationsCtl.add(
        const RegistrationEvent(RegistrationStatus.ok),
      );
      expect(engine.watched, {
        '400@127.0.0.1',
        '301@127.0.0.1',
        '350@127.0.0.1',
      });
      await phone.shutdown();
      expect(pbx.requests.last.uri.path, '/openapi/v1.0/del_token');
    },
    skip: !Platform.isWindows,
  );

  test(
    'sync: senza modifiche nessun cambio segnalato, gli id persistono',
    () async {
      final phone = await controllerWith(FakeSipEngine(), {'a': pbx.baseUrl});
      final conn = phone.connections.single;
      final before = pbx.requests.length;
      final changes = <bool>[];
      final probe = PbxConnection(
        id: 'probe',
        label: 'x',
        store: conn.store,
        apiFactory: YeastarApi.new,
        onUpdate: (_, changed) => changes.add(changed),
      );
      await probe.start();
      expect(changes.last, isTrue); // prima lettura
      await probe.sync(force: true);
      expect(changes.last, isFalse); // stessi dati: niente riallineamenti
      await probe.sync(); // < 10 s dall'ultima: saltata
      expect(pbx.requests.length - before, greaterThan(0));
      await probe.stop();
      await phone.shutdown();
    },
    skip: !Platform.isWindows,
  );

  test(
    'due PBX e un interno: resta solo il PBX dell’account (stesso host)',
    () async {
      final other = FakePbx();
      await other.start();
      final engine = FakeSipEngine();
      // 'a' ha host 127.0.0.1 = dominio SIP: è il PBX dell'account.
      final phone = await controllerWith(engine, {
        'a': pbx.baseUrl,
        'b': other.baseUrl.replaceFirst('127.0.0.1', 'localhost'),
      });
      // Un account vivo alla volta: la connessione senza interno resta fuori.
      expect(phone.connections.map((c) => c.id), ['a']);
      expect(phone.primaryConnection!.id, 'a');
      expect(phone.allExtensions.any((e) => e.source == 'b'), isFalse);

      engine.registrationsCtl.add(
        const RegistrationEvent(RegistrationStatus.ok),
      );
      // BLF solo per manuali + PBX dell'account (numeri, senza il proprio 305).
      expect(engine.watched, {
        '400@127.0.0.1',
        '301@127.0.0.1',
        '350@127.0.0.1',
      });
      await phone.shutdown();
      await other.server.close(force: true);
    },
    skip: !Platform.isWindows,
  );

  test('migrazione da connessione singola: credenziali e interni manuali conservati', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final sep = Platform.pathSeparator;
    ApiCredentialStore storeFor(String id) =>
        ApiCredentialStore('${tmp.path}${sep}api-$id.dpapi');
    await storeFor(PhoneController.legacyConnectionId).save(
      ApiCredentials(
        baseUrl: pbx.baseUrl,
        clientId: _id,
        clientSecret: _secret,
      ),
    );
    final settings = SettingsStore('${tmp.path}${sep}s.json');
    await settings.save(
      const Settings(extensions: [Extension('Manuale', '400')]),
    );
    final phone = PhoneController(
      FakeSipEngine(),
      settings,
      engineDataDir: tmp.path,
      logDir: tmp.path,
      apiStoreFor: storeFor,
    );
    await phone.init();
    expect(phone.connections.single.id, 'default');
    final saved = await settings.load();
    expect(saved.pbx.single.id, 'default');
    expect(saved.extensions.single.number, '400');
    await phone.shutdown();
  }, skip: !Platform.isWindows);

  test('eventi WebSocket: sottoscrizione, 30008, presenza 30009, live calls 30011', () async {
    final phone = await controllerWith(FakeSipEngine(), {'a': pbx.baseUrl});
    final conn = phone.connections.single;
    await phone.setRealtime(conn, true);
    for (var i = 0; i < 50 && pbx.eventMessages.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(
      jsonDecode(pbx.eventMessages.first)['topic_list'],
      PbxConnection.eventTopics,
    );
    pbx.events!.add(
      jsonEncode({
        'type': 30039,
        'sn': 'X',
        'msg': {
          'uid': '20261110153903FFA95',
          'leg': 1,
          'time_start': '2026/11/10 15:39:03',
          'call_from': '+493075425583',
          'call_to': 'RING_SKILLWORKS<6300>',
          'status': 'ANSWERED',
          'ring_duration': 4,
          'talk_duration': 27,
        },
      }),
    );
    pbx.events!.add(
      jsonEncode({
        'type': 30008,
        'sn': 'X',
        'msg': jsonEncode({'extension': '301', 'status': 'Ringing'}),
      }),
    );
    pbx.events!.add(
      jsonEncode({
        'type': 30009,
        'msg': {'extension': '350', 'presence_status': 'do_not_disturb'},
      }),
    );
    // Live Calls: entrante da trunk che squilla sul 301, poi risposta, poi BYE.
    Map<String, dynamic> call(String status) => {
      'type': 30011,
      'msg': jsonEncode({
        'call_id': 'C1',
        'members': [
          {
            'inbound': {
              'from': '0612345',
              'to': '301',
              'trunk_name': 'Trunk1',
              'channel_id': 'ch-in',
              'member_status': status == 'RING' ? 'ALERT' : status,
            },
          },
          {
            'extension': {
              'number': '301',
              'channel_id': 'ch-301',
              'member_status': status,
            },
          },
        ],
      }),
    };
    pbx.events!.add(jsonEncode(call('RING')));
    for (var i = 0; i < 50 && conn.liveCalls.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final live = conn.liveCalls['C1']!;
    expect(live.ringing, isTrue);
    expect(live.caller, '0612345');
    expect(live.callee, '301');
    expect(live.trunk, 'Trunk1');
    pbx.events!.add(jsonEncode(call('ANSWERED')));
    for (var i = 0; i < 50 && live.answered == null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(live.talking, isTrue);
    pbx.events!.add(jsonEncode(call('BYE')));
    for (var i = 0; i < 50 && conn.liveCalls.isNotEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(conn.liveCalls, isEmpty);
    for (var i = 0; i < 50 && conn.callStatus.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(conn.eventsConnected, isTrue);
    expect(conn.eventsStatus, 'Eventi in tempo reale attivi');
    expect(conn.callStatus['301'], BlfStatus.ringing);
    expect(conn.callTimelines['20261110153903FFA95']?.single.talk, 27);
    final jack = phone.allExtensions.firstWhere((e) => e.number == '350');
    expect(phone.presenceOf(jack), 'do_not_disturb');
    // Il token resta solo nell'URL del WebSocket, mai nello stato mostrato.
    expect(conn.eventsStatus, isNot(contains('AT1')));
    await phone.setRealtime(conn, false);
    expect(conn.eventsConnected, isFalse);
    await phone.shutdown();
  }, skip: !Platform.isWindows);

  test(
    'dettaglio interno: presenze e inoltri letti, PIN della casella non tenuto',
    () async {
      // Due PBX con host diversi: il principale si riconosce solo dall'host.
      final phone = await controllerWith(FakeSipEngine(), {
        'a': pbx.baseUrl,
        'b': pbx.baseUrl.replaceFirst('127.0.0.1', 'localhost'),
      });
      expect(phone.primaryConnection?.id, 'a');
      final d = phone.ownDetail!;
      expect(d.presence, 'available');
      expect(d.customPresence, 'Ufficio');
      expect(d.id, 15);
      final av = d.settingOf('available')!;
      expect(av.ringTimeout, 60);
      expect(av.acceptRingGroup, isTrue);
      expect(d.flag('enb_vm_pin'), isTrue);
      final off = d.settingOf('off_work')!;
      expect(off.forwards['ex_always']!.enabled, isTrue);
      expect(off.forwards['ex_always']!.dest, 'extension');
      expect(off.forwards['ex_always']!.value, '11');
      expect(off.forwards['in_busy']!.dest, 'ext_vm');
      expect(off.forwards['in_always']!.enabled, isFalse);
      // PIN e password non restano nemmeno in memoria (né in cache).
      expect(jsonEncode(d.toJson()), isNot(contains('6666')));
      expect(jsonEncode(d.toJson()), isNot(contains('segreta')));
      expect(d.toJson().containsKey('enb_vm_pin'), isTrue);
      await phone.shutdown();
    },
    skip: !Platform.isWindows,
  );

  test('proprio interno: si scrivono solo i campi utente cambiati, con i tipi del PBX', () async {
    final phone = await controllerWith(FakeSipEngine(), {'a': pbx.baseUrl});
    final d = phone.ownDetail!;
    final av = d.settingOf('available')!;
    final edited = d
        .withSetting(
          av
              .withValues({'ring_timeout': '30'})
              .withForward(
                'ex_busy',
                const PresenceForward(
                  enabled: true,
                  dest: 'external_num',
                  number: '+39021234',
                ),
              ),
        )
        .withValues({'enb_all_busy_mode_for_endpoints': '0'});
    final changes = edited.changesFrom(d);
    expect(changes.keys, {'enb_all_busy_mode_for_endpoints', 'presence_list'});
    // Tipo originale del PBX: "0"/"30" -> 0/30 (errcode 40002 altrimenti).
    expect(changes['enb_all_busy_mode_for_endpoints'], 0);
    final item = (changes['presence_list'] as List).single as Map;
    expect(item['status'], 'available');
    expect(item['ring_timeout'], 30);
    expect(item['ex_busy_forward_num'], '+39021234');
    // Solo la presenza cambiata; off_work non parte.
    expect(jsonEncode(changes), isNot(contains('off_work')));

    final before = pbx.bodies.length;
    await phone.updateOwnExtension(edited);
    final sent = pbx.requests
        .skip(before)
        .toList()
        .indexWhere((r) => r.uri.path.endsWith('extension/update'));
    final body = jsonDecode(pbx.bodies[before + sent]) as Map<String, dynamic>;
    expect(body['id'], 15);
    expect(body.keys, {
      'id',
      'enb_all_busy_mode_for_endpoints',
      'presence_list',
    });

    // Campi da amministratore: rifiutati prima di partire.
    final api = YeastarApi(
      ApiCredentials(
        baseUrl: pbx.baseUrl,
        clientId: _id,
        clientSecret: _secret,
      ),
    );
    await expectLater(
      api.updateOwnExtension(15, {'reg_password': 'x'}),
      throwsArgumentError,
    );
    await expectLater(
      api.updateOwnExtension(15, {
        'presence_list': [
          {'status': 'available', 'outbound_route_permission': 1},
        ],
      }),
      throwsArgumentError,
    );
    await phone.shutdown();
  }, skip: !Platform.isWindows);

  // Audit 2026-10-30 (run-3): l'utente finale non sceglie su quale interno
  // scrive la chiave dell'amministratore cambiando lo username SIP.
  test(
    'proprio interno: lo username SIP cambiato non sposta letture e scritture',
    () async {
      final phone = await controllerWith(FakeSipEngine(), {'a': pbx.baseUrl});
      expect(phone.ownDetail?.id, 15);
      final a = phone.settings.account!;
      await phone.saveAccount(
        SipAccount(id: a.id, username: '301', password: 'p', domain: a.domain),
      );
      final before = pbx.requests.length;
      await phone.refreshOwnDetail();
      final after = pbx.requests.skip(before).map((r) => r.uri).toList();
      // Né il dettaglio né la casella dell'interno 301 (id 11).
      expect(after.where((u) => u.path.endsWith('extension/get')), isEmpty);
      expect(after.where((u) => u.toString().contains('301')), isEmpty);
      expect(phone.ownDetail, isNull);
      final colleague = PbxExtensionDetail.parse({'id': 11, 'number': '301'});
      await expectLater(
        phone.updateOwnExtension(
          colleague.withValues({'presence_status': 'away'}),
        ),
        throwsStateError,
      );
      expect(
        pbx.requests.where((r) => r.uri.path.endsWith('extension/update')),
        isEmpty,
      );
      await phone.shutdown();
    },
    skip: !Platform.isWindows,
  );

  // CDR (Database Grant): il proprio interno è quello scelto dall'amministratore;
  // lo username SIP cambiato non apre il CDR di un collega.
  test(
    'CDR: solo il proprio interno, lo username cambiato non legge altro',
    () async {
      final db = FakeCdrDb();
      final phone = await controllerWith(FakeSipEngine(), {
        'a': pbx.baseUrl,
      }, cdrOpener: (_) async => db);
      final conn = phone.connections.single;
      expect(conn.cdrConfigured, isFalse);
      await conn.saveCdr(
        const CdrDbCredentials(host: 'pbx.test', user: 'u', password: 'p'),
      );
      expect(conn.cdrConfigured, isTrue);
      final page = await conn.readCdr(const CdrQuery());
      expect(page.rows.single.src, '0496369001');
      expect(db.page.$2, List.filled(6, '305'));
      await expectLater(
        conn.readCdr(const CdrQuery(wholePbx: true)),
        throwsStateError,
      );

      final a = phone.settings.account!;
      await phone.saveAccount(
        SipAccount(id: a.id, username: '301', password: 'p', domain: a.domain),
      );
      final before = db.queries.length;
      expect((await conn.readCdr(const CdrQuery())).rows, isEmpty);
      expect(db.queries.length, before);
      await phone.shutdown();
    },
    skip: !Platform.isWindows,
  );

  // Audit 2026-10-30 (run-3): dopo il cambio di PBX niente id dal PBX vecchio.
  test(
    'cambio PBX: dati e cache del PBX precedente non guidano le scritture',
    () async {
      final sep = Platform.pathSeparator;
      final path = '${tmp.path}${sep}cache-a.dpapi';
      final b = FakePbx()..failExtensionList = true;
      await b.start();
      final phone = await controllerWith(FakeSipEngine(), {
        'a': pbx.baseUrl,
      }, cacheFor: (_) => PbxCache(path));
      final conn = phone.connections.single;
      for (var i = 0; i < 50 && !File(path).existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await conn.saveCdr(
        const CdrDbCredentials(host: 'pbx.a', user: 'u', password: 'p'),
      );
      final edited = phone.ownDetail!.withValues({
        'enb_all_busy_mode_for_endpoints': '0',
      });
      await phone.updateConnection(
        conn,
        creds: ApiCredentials(
          baseUrl: b.baseUrl,
          clientId: _id,
          clientSecret: _secret,
          ownExtension: '305',
        ),
      );
      // Prima lettura sul PBX nuovo (in sottofondo): elenco negato.
      for (var i = 0; i < 100; i++) {
        final asked = b.requests.any(
          (r) => r.uri.path.endsWith('extension/list'),
        );
        if (asked && !conn.syncing) break;
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(conn.directory, isEmpty);
      expect(phone.ownDetail, isNull);
      expect(await PbxCache(path).load(), isNull);
      // Il database CDR era del PBX di prima.
      expect(conn.cdrConfigured, isFalse);
      await expectLater(phone.updateOwnExtension(edited), throwsStateError);
      expect(
        b.requests.where((r) => r.uri.path.endsWith('extension/update')),
        isEmpty,
      );
      await phone.shutdown();
      await b.server.close(force: true);
    },
    skip: !Platform.isWindows,
  );

  // Bug 0.1.2: "Salva e connetti" restava su "Connessione…" finché la prima
  // lettura (rubrica compresa) non finiva. Il salvataggio non aspetta la rete.
  test(
    'nuove credenziali: il salvataggio non aspetta la sincronizzazione',
    () async {
      final phone = await controllerWith(FakeSipEngine(), {'a': pbx.baseUrl});
      final conn = phone.connections.single;
      pbx.holdPath = '/openapi/v1.0/company_contact/list';
      await phone
          .updateConnection(
            conn,
            creds: ApiCredentials(
              baseUrl: pbx.baseUrl,
              clientId: _id,
              clientSecret: _secret,
              ownExtension: '305',
            ),
          )
          .timeout(const Duration(seconds: 2));
      await pbx.holdArrived.future.timeout(const Duration(seconds: 5));
      expect(conn.syncing, isTrue);
      pbx.release.complete();
      for (var i = 0; i < 100 && (conn.syncing || !conn.ok); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(conn.ok, isTrue);
      expect(phone.ownDetail?.id, 15);
      await phone.shutdown();
    },
    skip: !Platform.isWindows,
  );

  // Security test 0.1.3: credenziali non salvate = token vecchio revocato
  // comunque (niente sessione amministrativa orfana) e connessione ripartita.
  test(
    'nuove credenziali non salvabili: token vecchio revocato, si riparte',
    () async {
      final phone = await controllerWith(FakeSipEngine(), {'a': pbx.baseUrl});
      final conn = phone.connections.single;
      expect(conn.ok, isTrue);
      // Il file temporaneo è una cartella: la scrittura fallisce.
      Directory('${tmp.path}${Platform.pathSeparator}api-a.dpapi.tmp')
          .createSync();
      bool revoked() =>
          pbx.requests.any((r) => r.uri.path.endsWith('del_token'));
      expect(revoked(), isFalse);
      await expectLater(
        phone.updateConnection(
          conn,
          creds: ApiCredentials(
            baseUrl: pbx.baseUrl,
            clientId: _id,
            clientSecret: 'altro',
            ownExtension: '305',
          ),
        ),
        throwsA(isA<FileSystemException>()),
      );
      for (var i = 0; i < 100 && !(revoked() && conn.ok); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(revoked(), isTrue);
      // Ripartita con le credenziali rimaste (quelle buone).
      expect(conn.ok, isTrue);
      await phone.shutdown();
    },
    skip: !Platform.isWindows,
  );

  // Audit 2026-10-30 (run-4): un giro ancora in corso sul PBX di prima non
  // rimette i suoi dati dopo il cambio di credenziali.
  test(
    'cambio PBX durante una sync: il giro vecchio non riscrive dati né cache',
    () async {
      final sep = Platform.pathSeparator;
      final path = '${tmp.path}${sep}cache-a.dpapi';
      final b = FakePbx()..failExtensionList = true;
      await b.start();
      final phone = await controllerWith(FakeSipEngine(), {
        'a': pbx.baseUrl,
      }, cacheFor: (_) => PbxCache(path));
      final conn = phone.connections.single;
      for (var i = 0; i < 50 && !File(path).existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final edited = phone.ownDetail!.withValues({
        'enb_all_busy_mode_for_endpoints': '0',
      });
      // Giro su A fermo al dettaglio dell'interno, elenco già letto.
      pbx.holdPath = '/openapi/v1.0/extension/get';
      final running = phone.resync();
      await pbx.holdArrived.future;
      await phone.updateConnection(
        conn,
        creds: ApiCredentials(
          baseUrl: b.baseUrl,
          clientId: _id,
          clientSecret: _secret,
          ownExtension: '305',
        ),
      );
      pbx.release.complete();
      await running;
      // Prima lettura sul PBX nuovo in sottofondo: si aspetta che arrivi.
      bool askedB() =>
          b.requests.any((r) => r.uri.path.endsWith('extension/list'));
      for (var i = 0; i < 100 && (conn.syncing || !askedB()); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      await PbxCache(path).saved;
      expect(conn.directory, isEmpty);
      expect(phone.ownDetail, isNull);
      expect(await PbxCache(path).load(), isNull);
      // Il PBX nuovo è stato interrogato (prima sync non persa).
      expect(
        b.requests.where((r) => r.uri.path.endsWith('extension/list')),
        isNotEmpty,
      );
      await expectLater(phone.updateOwnExtension(edited), throwsStateError);
      expect(
        b.requests.where((r) => r.uri.path.endsWith('extension/update')),
        isEmpty,
      );
      await phone.shutdown();
      await b.server.close(force: true);
    },
    skip: !Platform.isWindows,
  );

  test('live calls: BYE con canale cambiato chiude; call/query riallinea e dà il tipo', () async {
    final phone = await controllerWith(FakeSipEngine(), {'a': pbx.baseUrl});
    final conn = phone.connections.single;
    pbx.calls = {
      'outbound': [
        {
          'call_id': 'OUT1',
          'members': [
            {
              'extension': {
                'number': '305',
                'channel_id': 'a',
                'member_status': 'ANSWERED',
              },
            },
          ],
        },
      ],
    };
    await phone.setRealtime(conn, true);
    for (var i = 0; i < 50 && conn.liveCalls.isEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    // Fotografia iniziale: chiamata uscente anche senza membro `outbound`.
    expect(conn.liveCalls['OUT1']!.outbound, isTrue);

    Map<String, Object> ev(String id, List<Map<String, Object>> m) => {
      'type': 30011,
      'msg': jsonEncode({'call_id': id, 'members': m}),
    };
    Map<String, Object> ext(String n, String ch, String st) => {
      'extension': {'number': n, 'channel_id': ch, 'member_status': st},
    };
    // Interna 305 -> 301; alla risposta il canale cambia, poi BYE di uno solo.
    pbx.events!.add(
      jsonEncode(
        ev('I1', [ext('305', 'c1', 'RING'), ext('301', 'c2', 'ALERT')]),
      ),
    );
    pbx.events!.add(
      jsonEncode(
        ev('I1', [ext('305', 'c1b', 'ANSWERED'), ext('301', 'c2b', 'ANSWER')]),
      ),
    );
    for (var i = 0; i < 50 && conn.liveCalls['I1']?.talking != true; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(conn.liveCalls['I1']!.members.length, 2);
    pbx.events!.add(jsonEncode(ev('I1', [ext('301', 'c2c', 'bye')])));
    for (var i = 0; i < 50 && conn.liveCalls.containsKey('I1'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(conn.liveCalls.containsKey('I1'), isFalse);

    // OUT1 termina senza BYE: la prossima call/query la toglie.
    pbx.calls = {};
    pbx.events!.add(
      jsonEncode(ev('N2', [ext('305', 'z', 'RING'), ext('350', 'y', 'ALERT')])),
    );
    for (var i = 0; i < 200 && conn.liveCalls.containsKey('OUT1'); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(conn.liveCalls.containsKey('OUT1'), isFalse);

    // Stessa conversazione con due id (tratta trunk + tratta dell'interno):
    // una sola riga, quella col trunk. Senza trunk la direzione viene dagli
    // interni noti.
    LiveMember m(
      String kind,
      String st, {
      String n = '',
      String f = '',
      String t = '',
      String trunk = '',
    }) => LiveMember(
      kind: kind,
      channel: '$kind$n$f',
      status: st,
      number: n,
      from: f,
      to: t,
      trunk: trunk,
    );
    conn.liveCalls
      ..clear()
      ..['T'] = LiveCall('T', [
        m('inbound', 'ANSWERED', f: '0612345', t: '301', trunk: 'Trunk1'),
      ])
      ..['E'] = LiveCall('E', [
        m('extension', 'ANSWERED', n: '301'),
        m('internal', 'ANSWERED', f: '301', t: '0612345'),
      ])
      ..['O'] = LiveCall('O', [
        m('extension', 'ANSWERED', n: '305'),
        m('internal', 'ANSWERED', f: '305', t: '3331234567'),
      ]);
    final shown = conn.visibleCalls;
    expect(shown.map((x) => x.id), ['T', 'O']);
    expect(shown.first.outbound, isFalse);
    expect(shown.last.outbound, isTrue);
    await phone.setRealtime(conn, false);
    await phone.shutdown();
  }, skip: !Platform.isWindows);

  test(
    'pannello Live: gruppi, code, parcheggio, trasferimento cieco e monitoraggio condizionale',
    () async {
      final phone = await controllerWith(FakeSipEngine(), {'a': pbx.baseUrl});
      final conn = phone.connections.single;
      expect(conn.ringGroups.single.number, '6300');
      expect(conn.ringGroups.single.name, 'RING_SKILLWORKS');
      expect(conn.queues.single.number, '6400');
      expect(conn.queues.single.agentNumbers, ['11', '50']);
      expect(conn.vmGroups.single.number, '6120');
      expect(conn.parkingSlots, ['6000', '6001', '6002']);
      expect(conn.parkCode, '*5');
      expect(conn.recordCode, '*4');

      // Senza permesso sul gruppo: canMonitor = false, monitorLiveCall bloccato.
      expect(conn.canMonitor, isFalse);
      expect(conn.allowedMonitorModes, isEmpty);
      final call = LiveCall('C-LIVE', const [
        LiveMember(
          kind: 'inbound',
          channel: 'ch-inbound-1',
          status: 'ANSWER',
          from: '0612345',
          to: '301',
          trunk: 'Trunk1',
        ),
        LiveMember(
          kind: 'extension',
          channel: 'ch-ext-301',
          status: 'ANSWERED',
          number: '301',
        ),
      ]);
      conn.liveCalls['C-LIVE'] = call;
      await expectLater(
        conn.monitorLiveCall(call, 'listen'),
        throwsStateError,
      );
      expect(
        pbx.requests.where((r) => r.uri.path.endsWith('call/listen')),
        isEmpty,
      );

      // Trasferimento cieco (drag & drop): usa il canale del chiamante esterno.
      await conn.blindTransferCall(call, '6300');
      final trIdx = pbx.requests.lastIndexWhere(
        (r) => r.uri.path.endsWith('call/transfer'),
      );
      expect(jsonDecode(pbx.bodies[trIdx]), {
        'type': 'blind',
        'channel_id': 'ch-inbound-1',
        'number': '6300',
      });

      // Riaggancia e registra: usano il canale principale dell'interno.
      await conn.hangupLiveCall(call);
      final huIdx = pbx.requests.lastIndexWhere(
        (r) => r.uri.path.endsWith('call/hangup'),
      );
      expect(jsonDecode(pbx.bodies[huIdx]), {'channel_id': 'ch-ext-301'});

      await conn.recordLiveCall(call);
      final rcIdx = pbx.requests.lastIndexWhere(
        (r) => r.uri.path.endsWith('call/record_start'),
      );
      expect(jsonDecode(pbx.bodies[rcIdx]), {'channel_id': 'ch-ext-301'});

      // Abilitando il monitoraggio sul PBX: canMonitor = true e call/listen parte.
      pbx.allowMonitor305 = true;
      await conn.refreshDetail();
      expect(conn.canMonitor, isTrue);
      expect(conn.allowedMonitorModes, {'listen', 'whisper', 'barge'});
      await conn.monitorLiveCall(call, 'whisper');
      final lsIdx = pbx.requests.lastIndexWhere(
        (r) => r.uri.path.endsWith('call/listen'),
      );
      expect(jsonDecode(pbx.bodies[lsIdx]), {
        'monitor': '305',
        'channel_id': 'ch-ext-301',
        'type': 'whisper',
      });
      await phone.shutdown();
    },
    skip: !Platform.isWindows,
  );

  test('download voicemail e registrazioni CDR + rifiuto URL esterni', () async {
    final api = YeastarApi(
      ApiCredentials(
        baseUrl: pbx.baseUrl,
        clientId: _id,
        clientSecret: _secret,
      ),
    );
    await api.connect();
    final vmDl = await api.getVoicemailDownloadUrl('msg-77');
    expect(vmDl.$1, 'vm_msg-77.wav');
    final vmFile = File('${tmp.path}${Platform.pathSeparator}vm.wav');
    await api.downloadResource(vmDl.$2, vmFile);
    expect(
      await vmFile.readAsString(),
      'RIFF-FAKE-WAV-vm_msg-77.wav',
    );
    final dlReq = pbx.requests.last;
    expect(dlReq.uri.queryParameters['access_token'], 'AT1');
    expect(dlReq.headers.value('user-agent'), startsWith('DrinPhone/'));

    final rec = await api.findRecordingByUid('UID-REC-1');
    expect(rec, isNotNull);
    expect(rec!.id, 91);
    final recDl = await api.getRecordingDownloadUrl(id: rec.id);
    final recFile = File('${tmp.path}${Platform.pathSeparator}rec.wav');
    await api.downloadResource(recDl.$2, recFile);
    expect(await recFile.readAsString(), 'RIFF-FAKE-WAV-rec_91.wav');

    // Sicurezza: URL verso un host diverso viene rifiutato.
    await expectLater(
      api.downloadResource(Uri.parse('https://evil.example/steal.wav'), recFile),
      throwsStateError,
    );
    await api.close();
  });

  test('InAppAudioPlayer: play, pause, seek, fine naturale e cleanup file', () async {
    final backend = _FakeAudioBackend();
    final player = InAppAudioPlayer(backend: backend);
    final file1 = File('${tmp.path}${Platform.pathSeparator}a1.wav')
      ..writeAsBytesSync([1, 2, 3]);
    final file2 = File('${tmp.path}${Platform.pathSeparator}a2.wav')
      ..writeAsBytesSync([4, 5, 6]);

    await player.togglePlay('vm:1', () async => file1);
    expect(player.activeKey, 'vm:1');
    expect(player.isPlaying, isTrue);
    expect(player.durationMs, 12000);

    // Pause -> Resume
    await player.togglePlay('vm:1', () async => file1);
    expect(player.isPaused, isTrue);
    await player.togglePlay('vm:1', () async => file1);
    expect(player.isPlaying, isTrue);

    // Seek
    await player.seek(5000);
    expect(player.positionMs, 5000);

    // Completamento naturale
    backend.curPosMs = 12000;
    backend.curMode = 'stopped';
    for (var i = 0; i < 20 && player.state != PlaybackState.idle; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
    expect(player.state, PlaybackState.idle);

    // Cambio traccia e dispose rimuovono i file in cache
    await player.togglePlay('rec:2', () async => file2);
    expect(player.activeKey, 'rec:2');
    player.dispose();
    expect(file1.existsSync(), isFalse);
    expect(file2.existsSync(), isFalse);
  });

  test(
    'Live Slice 2: pickup code, pausa agente code e trasferimento con consultazione',
    () async {
      pbx.include305InQueue = true;
      final phone = await controllerWith(FakeSipEngine(), {'a': pbx.baseUrl});
      final conn = phone.connections.single;

      expect(conn.extPickupCode, '*04');
      expect(conn.groupPickupCode, '*4');
      expect(conn.ownAgentQueues.map((q) => q.number), ['6400']);

      // Pausa / ripresa su singola coda e su tutte le code
      await conn.setOwnQueuePause(pause: true, queue: conn.ownAgentQueues.single);
      expect(conn.pausedQueueIds, {2});
      final qPauseReq = pbx.requests.last;
      expect(qPauseReq.uri.path, '/openapi/v1.0/queue/agent_pause');
      expect(qPauseReq.uri.queryParameters['queue_id'], '2');
      expect(qPauseReq.uri.queryParameters['ext_ids'], '15');
      expect(qPauseReq.uri.queryParameters['operation'], 'pause');

      await conn.setOwnQueuePause(pause: false);
      expect(conn.pausedQueueIds, isEmpty);
      final allUnpauseReq = pbx.requests.last;
      expect(allUnpauseReq.uri.path, '/openapi/v1.0/agent/pause');
      expect(allUnpauseReq.uri.queryParameters['ext_id'], '15');
      expect(allUnpauseReq.uri.queryParameters['operation'], 'unpause');

      // Trasferimento con consultazione + complete/swap
      final call = LiveCall('C-ATT', const [
        LiveMember(
          kind: 'inbound',
          channel: 'ch-in-9',
          status: 'ANSWER',
          from: '0612345',
          to: '305',
        ),
        LiveMember(
          kind: 'extension',
          channel: 'ch-ext-305',
          status: 'ANSWERED',
          number: '305',
        ),
      ]);
      conn.liveCalls['C-ATT'] = call;
      final ch = await conn.attendedTransferCall(call, '350');
      expect(ch, 'ch-ext-305');
      final startIdx = pbx.requests.lastIndexWhere(
        (r) => r.uri.path.endsWith('call/transfer'),
      );
      expect(jsonDecode(pbx.bodies[startIdx]), {
        'type': 'attended',
        'channel_id': 'ch-ext-305',
        'number': '350',
        'dial_permission': '305',
      });

      await conn.operateAttendedTransfer(channelId: ch, operate: 'complete');
      final opIdx = pbx.requests.lastIndexWhere(
        (r) => r.uri.path.endsWith('call/transfer'),
      );
      expect(jsonDecode(pbx.bodies[opIdx]), {
        'type': 'attended',
        'channel_id': 'ch-ext-305',
        'attended_operate': 'complete',
      });

      await phone.shutdown();
    },
    skip: !Platform.isWindows,
  );

  test(
    'eventi estesi (30007/30012-30015/30025/30029/30035), fallback topic, dedup callee e conferenze attive',
    () async {
      final dupCall = LiveCall('DUP', const [
        LiveMember(
          kind: 'inbound',
          channel: 'ch-in',
          status: 'RING',
          from: '306',
          to: '250',
        ),
        LiveMember(kind: 'extension', channel: 'e1', status: 'RING', number: '250'),
        LiveMember(kind: 'extension', channel: 'e2', status: 'RING', number: '250'),
        LiveMember(kind: 'extension', channel: 'e3', status: 'RING', number: '250'),
      ]);
      expect(dupCall.callee, '250');

      pbx.include305InQueue = true;
      pbx.calls = {
        'inbound': [
          {
            'call_id': 'CONF1',
            'members': [
              {
                'extension': {
                  'number': '301',
                  'channel_id': 'ch-301',
                  'member_status': 'ANSWERED',
                  'call_path': 'Conference [144230]',
                },
              },
            ],
          },
        ],
      };
      pbx.conferences = [
        {
          'number': '144230',
          'name': 'Riunione',
          'call_id': 'CONF1',
          'members': [
            {
              'type': 'ext',
              'number': '301',
              'status': 'ANSWERED',
              'member_channel_id': 'ch-301',
            },
          ],
        },
      ];
      final phone = await controllerWith(FakeSipEngine(), {'a': pbx.baseUrl});
      final conn = phone.connections.single;
      await phone.setRealtime(conn, true);
      for (var i = 0; i < 60 && conn.activeConferences.isEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(conn.activeConferences.length, 1);
      expect(conn.activeConferences.single.number, '144230');
      expect(conn.liveCalls['CONF1']!.isConference, isTrue);

      void sendEv(int type, Map<String, Object> body) {
        pbx.events!.add(jsonEncode({'type': type, 'msg': jsonEncode(body)}));
      }

      sendEv(30007, {
        'extension': '301',
        'kind': 'Mobile',
        'status': 'Registered',
      });
      sendEv(30013, {
        'call_id': 'CONF1',
        'from': '301',
        'dest': '350',
      });
      sendEv(30014, {
        'call_id': 'FWD1',
        'extension': '301',
        'dest': '350',
      });
      sendEv(30015, {
        'call_id': 'FAIL1',
        'from': '305',
        'to': '0303581588',
        'reason': 'User Busy',
      });
      sendEv(30025, {
        'agent_number': '305',
        'queue_number': '6400',
      });
      sendEv(30029, {
        'agent_number': '305',
        'queue_number': '6400',
        'status': 'Available',
      });
      sendEv(30035, {
        'event_name': 'SIP Trunk Latency',
        'content': 'RTT high',
      });
      sendEv(30012, {
        'call_id': 'CONF1',
        'status': 'ABANDONED',
        'call_from': '301',
        'call_to': '350',
      });

      for (var i = 0; i < 60 && conn.liveEvents.length < 8; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }

      expect(conn.extRegistrations['301'], {'Mobile'});
      expect(conn.pausedQueueIds, isEmpty);
      expect(conn.liveAlertCount, greaterThanOrEqualTo(3));
      expect(
        conn.liveEvents.any(
          (e) => e.topic == 30015 && e.severity == LiveEventSeverity.error,
        ),
        isTrue,
      );
      expect(
        conn.liveEvents.any((e) => e.topic == 30013 && e.detail.contains('301')),
        isTrue,
      );
      expect(conn.liveCalls.containsKey('CONF1'), isFalse);

      // Fallback automatico su coreEventTopics se il PBX rifiuta topic estesi.
      await phone.setRealtime(conn, false);
      pbx.rejectExtendedTopics = true;
      pbx.eventMessages.clear();
      await phone.setRealtime(conn, true);
      for (var i = 0;
          i < 60 &&
              (pbx.eventMessages.length < 2 ||
                  conn.eventsStatus != 'Eventi in tempo reale attivi');
          i++) {
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(pbx.eventMessages.length, 2);
      expect(conn.eventsStatus, 'Eventi in tempo reale attivi');

      await phone.setRealtime(conn, false);
      await phone.shutdown();
    },
    skip: !Platform.isWindows,
  );
}

class _FakeAudioBackend implements AudioBackend {
  int curDurationMs = 12000;
  int curPosMs = 0;
  String curMode = 'stopped';

  @override
  Future<int> open(String path) async {
    curMode = 'stopped';
    curPosMs = 0;
    return curDurationMs;
  }

  @override
  Future<void> play() async {
    curMode = 'playing';
  }

  @override
  Future<void> pause() async {
    curMode = 'paused';
  }

  @override
  Future<void> resume() async {
    curMode = 'playing';
  }

  @override
  Future<void> seek(int ms) async {
    curPosMs = ms;
    curMode = 'playing';
  }

  @override
  Future<int> positionMs() async {
    if (curMode == 'playing' && curPosMs < curDurationMs) {
      curPosMs += 1000;
    }
    return curPosMs;
  }

  @override
  Future<String> mode() async => curMode;

  @override
  Future<void> close() async {
    curMode = 'stopped';
  }
}
