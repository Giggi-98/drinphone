import 'dart:io';

import 'package:drinphone/app/phone_controller.dart';
import 'package:drinphone/core/security/settings_store.dart';
import 'package:drinphone/core/sip/sip_engine.dart';
import 'package:drinphone/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_sip_engine.dart';

const _account = SipAccount(
  username: '305',
  password: 'secret!',
  domain: 'pbx.test',
  displayName: 'Luigi Ruocco',
);

void main() {
  late Directory tmp;
  late FakeSipEngine engine;
  late SettingsStore store;
  late PhoneController phone;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('drinphone_mobile_test');
    engine = FakeSipEngine();
    store = SettingsStore('${tmp.path}${Platform.pathSeparator}settings.json');
    phone = PhoneController(
      engine,
      store,
      engineDataDir: tmp.path,
      logDir: tmp.path,
    );
    await phone.init();
  });

  tearDown(() async {
    await phone.setThemeMode(ThemeMode.system);
    await tmp.delete(recursive: true);
  });

  Future<void> setPhoneSize(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.resetPhysicalSize();
      tester.view.resetDevicePixelRatio();
    });
  }

  Future<void> settleFrames(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  testWidgets('SetupWizard primo avvio su telefono (412x915 e 360x780) senza troncamento', (
    tester,
  ) async {
    await setPhoneSize(tester, const Size(412, 915));
    await tester.pumpWidget(DrinPhoneApp(phone: phone));
    await settleFrames(tester);

    expect(find.text('Benvenuto in DrinPhone'), findsOneWidget);
    expect(find.text('Passo 1 di 5'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await setPhoneSize(tester, const Size(360, 780));
    await settleFrames(tester);
    expect(find.text('Benvenuto in DrinPhone'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('HomeScreen e Preferenze su telefono (412x915): barra in basso, foglio account e nessun overflow', (
    tester,
  ) async {
    await setPhoneSize(tester, const Size(412, 915));
    await tester.runAsync(() async {
      await phone.saveAccount(_account);
      await phone.addExtension(const Extension('Mario', '201'));
      await phone.addExtension(const Extension('Anna', '202'));
    });
    engine.registrationsCtl.add(const RegistrationEvent(RegistrationStatus.ok));

    await tester.pumpWidget(DrinPhoneApp(phone: phone));
    await settleFrames(tester);

    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('Mario'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Navigazione dalla barra in basso, etichette sempre visibili.
    Finder tab(String label) => find.descendant(
      of: find.byType(NavigationBar),
      matching: find.text(label),
    );
    for (final label in [
      'Rubrica',
      'Recenti',
      'Segreteria',
      'Tastiera',
      'Interni',
    ]) {
      expect(tab(label), findsOneWidget);
      await tester.tap(tab(label));
      await settleFrames(tester);
      expect(tester.takeException(), isNull, reason: label);
    }

    // Tastiera: si compone e si chiama.
    await tester.tap(tab('Tastiera'));
    await settleFrames(tester);
    for (final d in ['2', '0', '1']) {
      await tester.tap(find.bySemanticsLabel(d).first);
      await tester.pump();
    }
    expect(find.text('201'), findsWidgets);
    await tester.tap(find.byKey(const ValueKey('dialer_call')));
    await settleFrames(tester);
    expect(engine.log.any((l) => l.startsWith('dial 201')), isTrue);
    engine.callsCtl.add(
      const CallEvent(
        id: 100,
        phase: CallPhase.ended,
        direction: CallDirection.outgoing,
        remoteNumber: '201',
      ),
    );
    await settleFrames(tester);

    // Avatar -> foglio account -> Preferenze (in tema scuro), poi indietro.
    await tester.runAsync(() => phone.setThemeMode(ThemeMode.dark));
    await tester.tap(find.byKey(const ValueKey('account_avatar')));
    await settleFrames(tester);
    expect(find.text('Preferenze'), findsWidgets);

    await tester.tap(find.text('Preferenze').last);
    await settleFrames(tester);
    expect(find.byType(ChoiceChip), findsWidgets);
    expect(find.byType(NavigationBar), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('Indietro'));
    await settleFrames(tester);
    expect(find.byType(NavigationBar), findsOneWidget);
  });

  testWidgets('CallWindow su telefono (360x780): entrante, attiva, tastierino e ridotta', (
    tester,
  ) async {
    await setPhoneSize(tester, const Size(360, 780));
    await tester.runAsync(() => phone.saveAccount(_account));
    engine.registrationsCtl.add(const RegistrationEvent(RegistrationStatus.ok));

    await tester.pumpWidget(DrinPhoneApp(phone: phone));
    await settleFrames(tester);

    // Chiamata entrante
    engine.callsCtl.add(
      const CallEvent(
        id: 11,
        phase: CallPhase.incoming,
        direction: CallDirection.incoming,
        remoteNumber: '201',
        remoteName: 'Mario Rossi',
        remoteVideo: true,
      ),
    );
    await settleFrames(tester);
    expect(find.text('Mario Rossi'), findsOneWidget);
    expect(find.text('Rispondi'), findsOneWidget);
    expect(tester.takeException(), isNull);

    // Risposta -> finestra attiva + apertura tastierino a piena larghezza
    engine.callsCtl.add(
      const CallEvent(
        id: 11,
        phase: CallPhase.active,
        direction: CallDirection.incoming,
        remoteNumber: '201',
        remoteName: 'Mario Rossi',
      ),
    );
    await settleFrames(tester);
    expect(find.text('Termina'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.text('Tastiera').last);
    await settleFrames(tester);
    expect(find.text('Nascondi tastiera'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.bySemanticsLabel('5').last);
    await tester.pump();
    expect(engine.log, contains('dtmf 11 5'));
    await tester.tap(find.text('Nascondi tastiera'));
    await settleFrames(tester);

    // Riduci a barra mini
    await tester.tap(find.byTooltip('Riduci'));
    await settleFrames(tester);
    expect(find.byTooltip('Espandi'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
