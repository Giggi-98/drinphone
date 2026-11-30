import 'dart:io';

import 'package:drinphone/app/phone_controller.dart';
import 'package:drinphone/app/theme.dart';
import 'package:drinphone/core/pbx/pbx_connection.dart';
import 'package:drinphone/core/pbx/yeastar_api.dart';
import 'package:drinphone/core/security/api_credential_store.dart';
import 'package:drinphone/core/security/settings_store.dart';
import 'package:drinphone/core/sip/sip_engine.dart';
import 'package:drinphone/features/call/call_window.dart';
import 'package:drinphone/features/live/live_calls_view.dart';
import 'package:drinphone/features/shell/home_screen.dart';
import 'package:drinphone/features/shell/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_sip_engine.dart';
import 'yeastar_api_test.dart' show FakePbx;

void main() {
  HttpOverrides? prevHttp;
  late FakePbx pbx;
  late Directory tmp;

  setUpAll(() {
    prevHttp = HttpOverrides.current;
    HttpOverrides.global = null;
  });

  tearDownAll(() {
    HttpOverrides.global = prevHttp;
  });

  setUp(() async {
    pbx = FakePbx()..include305InQueue = true;
    await pbx.start();
    tmp = await Directory.systemTemp.createTemp('drinphone_s2_live');
  });

  tearDown(() async {
    await pbx.server.close(force: true);
    await tmp.delete(recursive: true);
  });

  testWidgets(
    'LiveCallsView: pickup su BLF ringing, pausa coda, Riprendi parcheggio',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.runAsync(() async {
        FlutterSecureStorage.setMockInitialValues({});
        final sep = Platform.pathSeparator;
        final engine = FakeSipEngine();
        ApiCredentialStore storeFor(String id) =>
            ApiCredentialStore('${tmp.path}${sep}api-$id.dpapi');
        await storeFor('a').save(
          ApiCredentials(
            baseUrl: pbx.baseUrl,
            clientId: 'CLIENT-ID-123',
            clientSecret: 'CLIENT-SECRET-xyz',
            ownExtension: '305',
          ),
        );
        final settings = SettingsStore('${tmp.path}${sep}s.json');
        await settings.save(
          const Settings(
            accounts: [
              SipAccount(username: '305', password: 'p', domain: '127.0.0.1'),
            ],
            pbx: [PbxConnectionInfo('a', 'PBX', realtime: true)],
          ),
        );
        final phone = PhoneController(
          engine,
          settings,
          engineDataDir: tmp.path,
          logDir: tmp.path,
          apiStoreFor: storeFor,
        );
        await phone.init();
        await phone.connectionsStarted;

        // SIP registrato così canDial è true + interno 301 che squilla via BLF
        engine.registrationsCtl.add(
          const RegistrationEvent(RegistrationStatus.ok),
        );
        engine.dialogsCtl.add(
          const BlfEvent('301@127.0.0.1', BlfStatus.ringing),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final conn = phone.connections.single;
        conn.parkedCalls = const [
          PbxParkedCall(
            slot: '6000',
            parker: '305',
            parkedParty: '02999888',
            channelId: 'ch-p1',
          ),
        ];

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: Scaffold(
              body: LiveCallsView(phone: phone, onOpenPreferences: () {}),
            ),
          ),
        );
        await tester.pump();

        // Pulsante Pickup BLF sul 301 in stato ringing
        expect(find.byIcon(Icons.phone_in_talk_rounded), findsAtLeastNWidgets(1));
        await tester.tap(find.byIcon(Icons.phone_in_talk_rounded).first);
        await tester.pump();
        expect(engine.log.any((x) => x.contains('*04301')), isTrue);

        // Slot parcheggio occupato con azione Riprendi
        expect(find.text('Riprendi'), findsOneWidget);
        await tester.tap(find.text('Riprendi'));
        await tester.pump();
        expect(engine.log.any((x) => x.contains('6000')), isTrue);

        // Pill Code attive -> Pausa su tutte le code
        expect(find.text('Code attive'), findsOneWidget);
        await tester.tap(find.text('Code attive'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 350));
        await tester.tap(find.text('Pausa su tutte le code'));
        for (var i = 0; i < 40 && conn.pausedQueueIds.isEmpty; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
          await tester.pump(const Duration(milliseconds: 25));
        }
        await tester.pump(const Duration(milliseconds: 150));
        expect(conn.pausedQueueIds, {2});
        expect(find.text('In pausa coda'), findsOneWidget);

        await phone.shutdown();
        phone.dispose();
      });
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'Interni per stato: DND senza chiamata va in Non disturbare, non Al telefono',
    (tester) async {
      tester.view.physicalSize = const Size(1440, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.runAsync(() async {
        FlutterSecureStorage.setMockInitialValues({});
        final sep = Platform.pathSeparator;
        final engine = FakeSipEngine();
        ApiCredentialStore storeFor(String id) =>
            ApiCredentialStore('${tmp.path}${sep}api-$id.dpapi');
        await storeFor('a').save(
          ApiCredentials(
            baseUrl: pbx.baseUrl,
            clientId: 'CLIENT-ID-123',
            clientSecret: 'CLIENT-SECRET-xyz',
            ownExtension: '305',
          ),
        );
        final settings = SettingsStore('${tmp.path}${sep}s_dnd.json');
        await settings.save(
          const Settings(
            accounts: [
              SipAccount(username: '305', password: 'p', domain: '127.0.0.1'),
            ],
            pbx: [PbxConnectionInfo('a', 'PBX', realtime: true)],
            view: {'ext.byState': '1'},
          ),
        );
        final phone = PhoneController(
          engine,
          settings,
          engineDataDir: tmp.path,
          logDir: tmp.path,
          apiStoreFor: storeFor,
        );
        await phone.init();
        await phone.connectionsStarted;

        engine.registrationsCtl.add(
          const RegistrationEvent(RegistrationStatus.ok),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final conn = phone.connections.single;
        conn.directory = const [
          PbxExtension(
            id: 20,
            number: '320',
            name: 'Roberto DND',
            presence: 'do_not_disturb',
          ),
          PbxExtension(
            id: 21,
            number: '301',
            name: 'Mario Libero',
            presence: 'available',
          ),
        ];
        conn.callStatus['320'] = BlfStatus.busy;
        conn.callStatus['301'] = BlfStatus.idle;
        conn.extensionCalls.clear();

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: HomeScreen(phone: phone),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(find.text('Non disturbare'), findsAtLeastNWidgets(1));
        expect(find.text('Al telefono'), findsNothing);
        expect(find.text('Roberto DND'), findsOneWidget);
        expect(find.text('Liberi'), findsOneWidget);

        await phone.shutdown();
        phone.dispose();
      });
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'DrinButtons: taglie coerenti e adattive su righe compatte (3 bottoni) e CallWindow',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      expect(
        DrinButtons.adaptiveForWidth(360, count: 3, compact: true),
        DrinButtonSize.sm,
      );
      expect(
        DrinButtons.adaptiveForWidth(240, count: 3, compact: true),
        DrinButtonSize.xs,
      );
      expect(
        DrinButtons.adaptiveForWidth(290, count: 2, compact: false),
        DrinButtonSize.md,
      );

      await tester.runAsync(() async {
        FlutterSecureStorage.setMockInitialValues({});
        final sep = Platform.pathSeparator;
        final engine = FakeSipEngine();
        ApiCredentialStore storeFor(String id) =>
            ApiCredentialStore('${tmp.path}${sep}api-$id.dpapi');
        await storeFor('a').save(
          ApiCredentials(
            baseUrl: pbx.baseUrl,
            clientId: 'CLIENT-ID-123',
            clientSecret: 'CLIENT-SECRET-xyz',
            ownExtension: '305',
          ),
        );
        final settings = SettingsStore('${tmp.path}${sep}settings_btns.json');
        await settings.save(
          const Settings(
            accounts: [
              SipAccount(username: '305', password: 'p', domain: '127.0.0.1'),
            ],
            pbx: [PbxConnectionInfo('a', 'PBX', realtime: true)],
            view: {'ext.rows': '1'},
          ),
        );
        final phone = PhoneController(
          engine,
          settings,
          engineDataDir: tmp.path,
          logDir: tmp.path,
          apiStoreFor: storeFor,
        );
        await phone.init();
        await phone.connectionsStarted;

        engine.registrationsCtl.add(
          const RegistrationEvent(RegistrationStatus.ok),
        );
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final conn = phone.connections.single;
        conn.directory = const [
          PbxExtension(id: 1, number: '250', name: 'Max Sartini'),
        ];
        conn.callStatus['250'] = BlfStatus.ringing;
        conn.extensionCalls['250'] = ExtensionLive(
          LiveState.ringing,
          '306',
          DateTime.now().subtract(const Duration(seconds: 12)),
        );

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: HomeScreen(phone: phone),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        // Tutti e 3 i bottoni nella riga compatta (Pickup, Chiama, Video)
        // devono avere esattamente la stessa misura compatta (32x32).
        final btns = find.byType(CallIconButton);
        expect(btns, findsNWidgets(3));
        for (var i = 0; i < 3; i++) {
          final size = tester.getSize(btns.at(i));
          expect(size, const Size(32, 32));
        }

        // I pulsanti di testata e topbar sono allineati sulla griglia da 4 (32x32).
        expect(
          tester.getSize(
            find.ancestor(
              of: find.byIcon(Icons.help_outline_rounded),
              matching: find.byType(IconButton),
            ),
          ),
          const Size(32, 32),
        );
        expect(
          tester.getSize(
            find.ancestor(
              of: find.byIcon(Icons.dialpad_rounded),
              matching: find.byType(IconButton),
            ),
          ),
          const Size(32, 32),
        );

        // LiveChip ha altezza ottica uniforme da 22 px.
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: Scaffold(
              body: Center(
                child: LiveChip(
                  ExtensionLive(
                    LiveState.ringing,
                    '306',
                    DateTime.now().subtract(const Duration(seconds: 12)),
                  ),
                  otherName: 'Massimo',
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.getSize(find.byType(LiveChip)).height, 22);

        // Toolbar di CallWindow stretta (640 px) con tutti i comandi attivi:
        // nessun overflow RenderFlex.
        engine.callsCtl.add(
          const CallEvent(
            id: 77,
            remoteName: 'Max Sartini',
            remoteNumber: '250',
            direction: CallDirection.outgoing,
            phase: CallPhase.active,
            video: true,
          ),
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: Scaffold(body: Stack(children: [CallWindow(phone: phone)])),
          ),
        );
        tester.view.physicalSize = const Size(640, 520);
        await tester.pump();
        expect(find.text('Termina'), findsOneWidget);

        await phone.shutdown();
        phone.dispose();
      });
    },
    skip: !Platform.isWindows,
  );

  testWidgets(
    'LiveCallsView: telemetria live, dettagli arricchiti, conferenza e cronaca eventi PBX',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.runAsync(() async {
        FlutterSecureStorage.setMockInitialValues({});
        final sep = Platform.pathSeparator;
        final engine = FakeSipEngine();
        ApiCredentialStore storeFor(String id) =>
            ApiCredentialStore('${tmp.path}${sep}api-$id.dpapi');
        await storeFor('a').save(
          ApiCredentials(
            baseUrl: pbx.baseUrl,
            clientId: 'CLIENT-ID-123',
            clientSecret: 'CLIENT-SECRET-xyz',
            ownExtension: '305',
          ),
        );
        final settings = SettingsStore('${tmp.path}${sep}settings_liveev.json');
        await settings.save(
          const Settings(
            accounts: [
              SipAccount(username: '305', password: 'p', domain: '127.0.0.1'),
            ],
            pbx: [PbxConnectionInfo('a', 'PBX', realtime: true)],
          ),
        );
        final phone = PhoneController(
          engine,
          settings,
          engineDataDir: tmp.path,
          logDir: tmp.path,
          apiStoreFor: storeFor,
        );
        await phone.init();
        await phone.connectionsStarted;

        final conn = phone.connections.single;
        conn.liveCalls['C1'] = LiveCall('C1', const [
          LiveMember(
            kind: 'outbound',
            channel: 'ch-out',
            status: 'ANSWERED',
            from: '320',
            to: '3403357504',
            trunk: 'Trunk1',
            path: 'Conference [144230]',
          ),
        ]);
        conn.activeConferences = const [
          PbxActiveConference(
            number: '144230',
            name: 'Sala Riunioni',
            callId: 'C1',
            members: [
              PbxConferenceMember(
                type: 'ext',
                number: '308',
                status: 'ANSWERED',
              ),
              PbxConferenceMember(
                type: 'ext',
                number: '320',
                status: 'HOLD',
              ),
            ],
          ),
        ];
        conn.liveEvents.addAll([
          PbxLiveEvent(
            at: DateTime.now(),
            topic: 30015,
            category: LiveEventCategory.routing,
            severity: LiveEventSeverity.error,
            summary: 'Chiamata fallita: 305 → 0303581588',
            detail: 'User Busy',
            extensions: const ['305'],
          ),
          PbxLiveEvent(
            at: DateTime.now(),
            topic: 30011,
            category: LiveEventCategory.call,
            severity: LiveEventSeverity.info,
            summary: 'In conversazione: 320 → 3403357504',
            extensions: const ['320'],
          ),
        ]);

        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: Scaffold(
              body: LiveCallsView(phone: phone, onOpenPreferences: () {}),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('In conversazione: 1'), findsOneWidget);
        expect(find.text('Conferenze: 1'), findsOneWidget);
        expect(
          find.textContaining('Esterna · Trunk1 · Conference [144230]'),
          findsOneWidget,
        );
        expect(find.textContaining('Sala Riunioni [144230]'), findsOneWidget);
        expect(find.text('Eventi PBX'), findsNothing);

        // La cronaca degli eventi PBX vive ora in una voce dedicata della colonna
        // di sinistra e compare solo quando l'utente la seleziona.
        await tester.pumpWidget(
          MaterialApp(
            theme: buildTheme(Brightness.dark),
            home: HomeScreen(phone: phone),
          ),
        );
        await tester.pump();
        expect(find.text('Eventi PBX'), findsOneWidget);
        expect(
          find.textContaining('Chiamata fallita: 305 → 0303581588'),
          findsNothing,
        );

        await tester.tap(find.text('Eventi PBX'));
        await tester.pump(const Duration(milliseconds: 300));
        expect(
          find.textContaining('Chiamata fallita: 305 → 0303581588'),
          findsOneWidget,
        );
        expect(
          find.textContaining('In conversazione: 320 → 3403357504'),
          findsOneWidget,
        );

        // Filtro "Avvisi (1)" nasconde eventi info e mostra solo errori/warning.
        await tester.tap(find.text('Avvisi (1)'));
        await tester.pump();
        expect(
          find.textContaining('Chiamata fallita: 305 → 0303581588'),
          findsOneWidget,
        );
        expect(
          find.textContaining('In conversazione: 320 → 3403357504'),
          findsNothing,
        );

        await tester.pumpWidget(const SizedBox());
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await phone.shutdown();
        phone.dispose();
      });
    },
    skip: !Platform.isWindows,
  );
}
