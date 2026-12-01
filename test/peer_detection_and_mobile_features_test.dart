import 'dart:convert';
import 'dart:io';

import 'package:drinphone/app/l10n.dart';
import 'package:drinphone/app/phone_controller.dart';
import 'package:drinphone/core/platform/peer_discovery.dart';
import 'package:drinphone/core/security/settings_store.dart';
import 'package:drinphone/core/sip/peer_presence.dart';
import 'package:drinphone/core/sip/sip_engine.dart';
import 'package:drinphone/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_sip_engine.dart';

const _account = SipAccount(
  username: '305',
  password: 'secret!',
  domain: 'pbx.test:5060',
  displayName: 'Luigi Ruocco',
);

void main() {
  group('parseReginfoXml e impronte peer', () {
    test('estrae desktop peer attivo, ignora se stesso e terminati', () {
      final selfId = peerFingerprint('install-mobile-1');
      final desktopId = peerFingerprint('install-desktop-1');
      expect(selfId, isNotEmpty);
      expect(selfId, isNot(desktopId));

      final xml = '''
<?xml version="1.0"?>
<reginfo xmlns="urn:ietf:params:xml:ns:reginfo" version="1" state="full">
  <registration aor="sip:305@pbx.test" id="r1" state="active">
    <contact id="c1" state="active" event="registered"
             uri="sip:305@10.0.0.10:5060;x-dp=mobile;x-dp-id=$selfId" />
    <contact id="c2" state="active" event="registered"
             uri="sip:305@10.0.0.11:5061;transport=tls;x-dp=desktop;x-dp-id=$desktopId" />
    <contact id="c3" state="terminated" event="expired"
             uri="sip:305@10.0.0.12:5060;x-dp=desktop;x-dp-id=deadbeef1234" />
    <contact id="c4" state="active" event="registered"
             uri="sip:305@10.0.0.13:5060">
      <unknown-param name="x-dp">desktop</unknown-param>
      <unknown-param name="x-dp-id">aa11bb22cc33</unknown-param>
    </contact>
  </registration>
</reginfo>
''';

      final peers = parseReginfoXml(xml, accountId: 'main', selfPeerId: selfId);
      expect(peers, hasLength(2));
      expect(peers[0].role, PeerRole.desktop);
      expect(peers[0].peerId, desktopId);
      expect(peers[0].source, PeerSource.sipReginfo);
      expect(peers[1].peerId, 'aa11bb22cc33');
    });

    test('scarta documenti con DOCTYPE/ENTITY (protezione XXE)', () {
      const evil = '''
<!DOCTYPE reginfo [<!ENTITY xxe SYSTEM "file:///etc/passwd">]>
<reginfo><registration state="active"><contact state="active" uri="sip:305@1.2.3.4;x-dp=desktop;x-dp-id=123"/></registration></reginfo>
''';
      expect(parseReginfoXml(evil), isEmpty);
    });

    test('accountPeerHash normalizza host/porta e distingue interni/server', () {
      final h1 = accountPeerHash('305', 'PBX.Test:5060');
      final h2 = accountPeerHash('305', 'pbx.test');
      final h3 = accountPeerHash('306', 'pbx.test');
      final h4 = accountPeerHash('305', 'other.test');
      expect(h1, h2);
      expect(h1, isNot(h3));
      expect(h1, isNot(h4));
    });
  });

  group('PeerDiscovery su rete locale', () {
    test('accetta solo stesso accountHash, esclude self e gestisce offline/TTL', () async {
      var now = DateTime(2026, 12, 1, 12, 0);
      final discovery = PeerDiscovery(
        peerTtl: const Duration(seconds: 45),
        clock: () => now,
      );
      final emitted = <List<PeerClientInfo>>[];
      final sub = discovery.peers.listen(emitted.add);

      final hash = accountPeerHash('305', 'pbx.test:5060');
      discovery.updateAccounts([
        RegisteredPeerAccount(accountId: 'main', accountHash: hash),
      ]);

      // Ignora altro interno/server.
      discovery.ingestPacket(
        jsonEncode({
          'v': 1,
          'role': 'desktop',
          'peer': 'desk999',
          'acct': accountPeerHash('306', 'pbx.test'),
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(emitted, isEmpty);

      // Rileva DrinPhone Desktop sullo stesso interno e server SIP.
      discovery.ingestPacket(
        jsonEncode({
          'v': 1,
          'role': 'desktop',
          'peer': 'desk001',
          'acct': hash,
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(emitted.last, hasLength(1));
      expect(emitted.last.single.role, PeerRole.desktop);
      expect(emitted.last.single.source, PeerSource.lanPeer);

      // Scade oltre il TTL.
      now = now.add(const Duration(seconds: 46));
      discovery.pruneExpired();
      await Future<void>.delayed(Duration.zero);
      expect(emitted.last, isEmpty);

      // Ritorna online e poi invia offline esplicito.
      discovery.ingestPacket(
        jsonEncode({
          'v': 1,
          'role': 'desktop',
          'peer': 'desk001',
          'acct': hash,
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(emitted.last, hasLength(1));

      discovery.ingestPacket(
        jsonEncode({
          'v': 1,
          'role': 'desktop',
          'peer': 'desk001',
          'acct': hash,
          'offline': true,
        }),
      );
      await Future<void>.delayed(Duration.zero);
      expect(emitted.last, isEmpty);

      await sub.cancel();
      await discovery.dispose();
    });
  });

  group('PhoneController + UI: desktop peer, vivavoce e mobile CRM', () {
    late Directory tmp;
    late FakeSipEngine engine;
    late SettingsStore store;
    late PeerDiscovery discovery;
    late PhoneController phone;

    setUp(() async {
      FlutterSecureStorage.setMockInitialValues({});
      appLang.value = AppLang.it;
      tmp = await Directory.systemTemp.createTemp('drinphone_peer_test');
      engine = FakeSipEngine();
      store = SettingsStore('${tmp.path}${Platform.pathSeparator}settings.json');
      discovery = PeerDiscovery();
      phone = PhoneController(
        engine,
        store,
        engineDataDir: tmp.path,
        logDir: tmp.path,
        installId: 'mobile-install-uuid',
        peerDiscovery: discovery,
      );
      await phone.init();
      await phone.saveAccount(_account);
    });

    tearDown(() async {
      await phone.setThemeMode(ThemeMode.system);
      phone.dispose();
      await tmp.delete(recursive: true);
    });

    test('rileva desktop via SIP o LAN quando account e registrato', () {
      expect(engine.peerId, peerFingerprint('mobile-install-uuid'));
      expect(phone.desktopPeerOnline, isFalse);

      // Non ancora RegistrationStatus.ok: ignorato.
      engine.peerClientsCtl.add([
        PeerClientInfo(
          accountId: 'main',
          role: PeerRole.desktop,
          peerId: 'desk111',
          source: PeerSource.sipReginfo,
          seenAt: DateTime.now(),
        ),
      ]);
      expect(phone.desktopPeerOnline, isFalse);

      engine.registrationsCtl.add(
        const RegistrationEvent(RegistrationStatus.ok, '', 'main'),
      );
      expect(phone.desktopPeerOnline, isTrue);
      expect(phone.desktopPeerStatusText, contains('SIP'));

      // Aggiunge anche peer LAN: unisce le fonti, si azzera se cade registrazione.
      discovery.ingestPacket(
        jsonEncode({
          'v': 1,
          'role': 'desktop',
          'peer': 'desk111',
          'acct': accountPeerHash(_account.username, _account.host),
        }),
      );
      engine.registrationsCtl.add(
        const RegistrationEvent(RegistrationStatus.cleared, '', 'main'),
      );
      expect(phone.desktopPeerOnline, isFalse);
    });

    testWidgets('HomeScreen mostra pillola Desktop e CallWindow il pulsante Vivavoce', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      engine.speakerAvailableFlag = true;
      engine.registrationsCtl.add(
        const RegistrationEvent(RegistrationStatus.ok, '', 'main'),
      );
      engine.peerClientsCtl.add([
        PeerClientInfo(
          accountId: 'main',
          role: PeerRole.desktop,
          peerId: 'desk222',
          source: PeerSource.sipReginfo,
          seenAt: DateTime.now(),
        ),
      ]);

      await tester.pumpWidget(DrinPhoneApp(phone: phone));
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.computer_rounded), findsOneWidget);

      // Simula chiamata attiva e verifica pulsante Vivavoce.
      engine.callsCtl.add(
        const CallEvent(
          id: 7,
          phase: CallPhase.active,
          direction: CallDirection.outgoing,
          remoteNumber: '201',
          accountId: 'main',
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Vivavoce'), findsOneWidget);
      await tester.tap(find.text('Vivavoce'));
      await tester.pump();
      expect(phone.speakerOn, isTrue);
      expect(engine.speakerEnabled, isTrue);
    });
  });
}
