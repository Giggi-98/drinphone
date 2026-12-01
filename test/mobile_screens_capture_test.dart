// Fotografie delle schermate da telefono (CLAUDE.md §8): rende gli stati
// principali a 360×780 nei due temi e li salva come PNG nella cartella
// indicata da DRIN_SHOTS. Senza DRIN_SHOTS il test controlla solo che ogni
// stato si costruisca senza overflow (gira nella suite normale).
//
//   $env:DRIN_SHOTS="C:\temp\shots"; flutter test test/mobile_screens_capture_test.dart
import 'dart:io';
import 'dart:ui' as ui;

import 'package:drinphone/app/phone_controller.dart';
import 'package:drinphone/app/theme.dart';
import 'package:drinphone/core/security/settings_store.dart';
import 'package:drinphone/core/sip/sip_engine.dart';
import 'package:drinphone/main.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_sip_engine.dart';

const _account = SipAccount(
  username: '305',
  password: 'secret!',
  domain: 'pbx.test',
  displayName: 'Luigi Ruocco',
);

final _out = Platform.environment['DRIN_SHOTS'];

Future<void> _loadFonts() async {
  Future<void> load(String family, String path) async {
    final f = File(path);
    if (!f.existsSync()) return;
    final bytes = f.readAsBytesSync();
    await (FontLoader(
      family,
    )..addFont(Future.value(ByteData.view(bytes.buffer)))).load();
  }

  await load('Onest', 'assets/fonts/Onest.ttf');
  await load('Bricolage Grotesque', 'assets/fonts/BricolageGrotesque.ttf');
  await load('Red Hat Mono', 'assets/fonts/RedHatMono.ttf');
  // Icone Material dal SDK Flutter (senza, i test mostrano quadratini).
  final sdk = Platform.environment['FLUTTER_ROOT'];
  if (sdk != null) {
    await load(
      'MaterialIcons',
      '$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
    );
  }
}

void main() {
  late Directory tmp;
  late FakeSipEngine engine;
  late PhoneController phone;

  setUpAll(() async {
    if (_out != null) await _loadFonts();
  });

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    tmp = await Directory.systemTemp.createTemp('drinphone_shots');
    engine = FakeSipEngine();
    phone = PhoneController(
      engine,
      SettingsStore('${tmp.path}${Platform.pathSeparator}settings.json'),
      engineDataDir: tmp.path,
      logDir: tmp.path,
    );
    await phone.init();
  });

  tearDown(() async {
    // Niente salvataggi qui: un salvataggio rimasto in coda nella zona finta
    // del test non si completerebbe mai.
    appThemeMode.value = ThemeMode.system;
    try {
      await tmp.delete(recursive: true);
    } catch (_) {}
  });

  Future<void> shot(WidgetTester tester, String name) async {
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.takeException(), isNull, reason: name);
    final out = _out;
    if (out == null) return;
    final boundary = tester.renderObject<RenderRepaintBoundary>(
      find.byKey(const ValueKey('shot')),
    );
    await tester.runAsync(() async {
      final img = await boundary.toImage(pixelRatio: 2);
      final png = await img.toByteData(format: ui.ImageByteFormat.png);
      Directory(out).createSync(recursive: true);
      File(
        '$out${Platform.pathSeparator}$name.png',
      ).writeAsBytesSync(png!.buffer.asUint8List());
    });
  }

  Future<void> boot(WidgetTester tester, ThemeMode mode) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1.0;
    tester.view.padding = const FakeViewPadding(top: 24, bottom: 16);
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      await phone.setThemeMode(mode);
      await phone.saveAccount(_account);
      await phone.addExtension(const Extension('Mario Rossi', '201'));
      await phone.addExtension(const Extension('Anna Bianchi', '202'));
      await phone.addExtension(const Extension('Centralino', '200'));
    });
    engine.registrationsCtl.add(const RegistrationEvent(RegistrationStatus.ok));
    await tester.pumpWidget(
      RepaintBoundary(
        key: const ValueKey('shot'),
        child: DrinPhoneApp(phone: phone),
      ),
    );
    await tester.pump();
    // Un po' di registro: una persa e una risposta.
    for (final (id, number, name, answered) in [
      (1, '202', 'Anna Bianchi', false),
      (2, '3331234567', '', true),
    ]) {
      CallEvent ev(CallPhase ph) => CallEvent(
        id: id,
        phase: ph,
        direction: CallDirection.incoming,
        remoteNumber: number,
        remoteName: name,
      );
      engine.callsCtl.add(ev(CallPhase.incoming));
      await tester.pump();
      if (answered) {
        engine.callsCtl.add(ev(CallPhase.active));
        await tester.pump(const Duration(seconds: 2));
      }
      engine.callsCtl.add(ev(CallPhase.ended));
      await tester.pump(const Duration(seconds: 1));
    }
    await tester.pump(const Duration(seconds: 10));
  }

  for (final mode in [ThemeMode.light, ThemeMode.dark]) {
    final t = mode.name;
    testWidgets('schermate telefono ($t)', (tester) async {
      await boot(tester, mode);
      await shot(tester, '${t}_01_home');

      Finder tab(String label) => find.descendant(
        of: find.byType(NavigationBar),
        matching: find.text(label),
      );
      for (final (label, name) in [
        ('Recenti', '03_recenti'),
        ('Rubrica', '04_rubrica'),
        ('Segreteria', '05_segreteria'),
        ('Tastiera', '02_tastiera'),
      ]) {
        await tester.tap(tab(label));
        await tester.pump(const Duration(milliseconds: 400));
        await shot(tester, '${t}_$name');
      }
      // Tastiera con un numero che trova un interno.
      for (final d in ['2', '0']) {
        await tester.tap(find.bySemanticsLabel(d).first);
        await tester.pump();
      }
      await shot(tester, '${t}_06_tastiera_digitata');

      // Foglio dell'account dall'avatar in alto.
      await tester.tap(find.byKey(const ValueKey('account_avatar')));
      await tester.pump(const Duration(milliseconds: 600));
      await shot(tester, '${t}_07_account');
      await tester.tapAt(const Offset(180, 60));
      await tester.pump(const Duration(milliseconds: 600));
      await tester.tap(tab('Interni'));
      await tester.pump(const Duration(milliseconds: 400));

      engine.callsCtl.add(
        const CallEvent(
          id: 11,
          phase: CallPhase.incoming,
          direction: CallDirection.incoming,
          remoteNumber: '201',
          remoteName: 'Mario Rossi',
        ),
      );
      await tester.pump();
      await shot(tester, '${t}_10_in_arrivo');

      engine.callsCtl.add(
        const CallEvent(
          id: 11,
          phase: CallPhase.active,
          direction: CallDirection.incoming,
          remoteNumber: '201',
          remoteName: 'Mario Rossi',
        ),
      );
      await tester.pump();
      await shot(tester, '${t}_11_in_chiamata');

      await tester.tap(find.text('Tastiera').last);
      await tester.pump(const Duration(milliseconds: 400));
      await shot(tester, '${t}_13_in_chiamata_tastiera');
      await tester.tap(find.text('Nascondi tastiera'));
      await tester.pump(const Duration(milliseconds: 400));

      await tester.tap(find.text('Altro'));
      await tester.pump(const Duration(milliseconds: 600));
      await shot(tester, '${t}_14_in_chiamata_altro');
      await tester.tapAt(const Offset(180, 60));
      await tester.pump(const Duration(milliseconds: 600));

      engine.callsCtl.add(
        const CallEvent(
          id: 11,
          phase: CallPhase.paused,
          direction: CallDirection.incoming,
          remoteNumber: '201',
          remoteName: 'Mario Rossi',
        ),
      );
      await tester.pump();
      await shot(tester, '${t}_12_in_attesa');

      engine.callsCtl.add(
        const CallEvent(
          id: 11,
          phase: CallPhase.ended,
          direction: CallDirection.incoming,
          remoteNumber: '201',
          remoteName: 'Mario Rossi',
        ),
      );
      await tester.pump(const Duration(seconds: 1));
      engine.registrationsCtl.add(
        const RegistrationEvent(RegistrationStatus.failed, 'Timeout'),
      );
      await tester.pump(const Duration(seconds: 1));
      await shot(tester, '${t}_20_errore_registrazione');
    });
  }
}
