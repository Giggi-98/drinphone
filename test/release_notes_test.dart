import 'dart:io';

import 'package:drinphone/app/theme.dart';
import 'package:drinphone/core/update/release_notes.dart';
import 'package:drinphone/core/update/updater.dart';
import 'package:drinphone/features/update/release_notes_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('formato: sezioni, voci, righe di continuazione', () {
    final n = ReleaseNotes.parse('1.2.3', '''
# Titolo ignorato
Testo libero prima delle sezioni

## Novità
- Prima voce
  che continua qui
* Seconda voce

## Vuota

## Sicurezza
- Una sola
''');
    expect(n.sections.map((s) => s.title), ['', 'Novità', 'Sicurezza']);
    expect(n.sections[0].items, ['Testo libero prima delle sezioni']);
    expect(n.sections[1].items, [
      'Prima voce che continua qui',
      'Seconda voce',
    ]);
    expect(n.sections[2].items, ['Una sola']);
    expect(ReleaseNotes.parse('1.2.3', '\n## Solo titolo\n').isEmpty, isTrue);
  });

  test('ogni versione di pubspec.yaml ha le sue note di rilascio', () {
    final m = RegExp(
      r'^version:\s*(\d+\.\d+\.\d+)',
      multiLine: true,
    ).firstMatch(File('pubspec.yaml').readAsStringSync())!;
    final f = File('release-notes/${m[1]}.md');
    expect(f.existsSync(), isTrue, reason: 'manca ${f.path}');
    expect(ReleaseNotes.parse(m[1]!, f.readAsStringSync()).isEmpty, isFalse);
  });

  testWidgets('novità mostrate una volta per versione', (tester) async {
    final tmp = Directory.systemTemp.createTempSync('drin_notes');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final seen = '${tmp.path}${Platform.pathSeparator}notes-seen';
    final version = RegExp(
      r'^version:\s*(\d+\.\d+\.\d+)',
      multiLine: true,
    ).firstMatch(File('pubspec.yaml').readAsStringSync())![1]!;
    final u = Updater(
      current: version,
      downloadDir: tmp.path,
      notesSeenFile: seen,
    );
    await tester.runAsync(() async {
      expect((await u.unseenNotes())?.version, version);
      await u.markNotesSeen();
      expect(await u.unseenNotes(), isNull);
      // Build di sviluppo: mai.
      final dev = Updater(
        current: 'dev',
        downloadDir: tmp.path,
        notesSeenFile: '$seen-dev',
      );
      expect(await dev.unseenNotes(), isNull);
    });
  });

  for (final b in Brightness.values) {
    testWidgets('popup novità: sezioni leggibili a 360 px, tema ${b.name}', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final notes = ReleaseNotes.parse('9.9.9', '''
## Novità
- ${'Voce molto lunga che deve andare a capo senza tagli. ' * 3}
## Correzioni
- Una correzione
## Sicurezza
- Una nota di sicurezza
## Da fare dopo l'aggiornamento, con un titolo di sezione molto lungo
- Un passo
''');
      await tester.pumpWidget(
        MaterialApp(
          theme: buildTheme(b),
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => showReleaseNotes(context, notes),
                  child: const Text('apri'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('apri'));
      await tester.pumpAndSettle();
      expect(find.text('Novità'), findsOneWidget);
      expect(find.text('Correzioni'), findsOneWidget);
      expect(find.text('Sicurezza'), findsOneWidget);
      expect(find.text('Una correzione'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Chiudi'));
      await tester.pumpAndSettle();
      expect(find.text('Novità'), findsNothing);
    });
  }

  testWidgets('markdown inline (**grassetto**, *corsivo*, `codice`) renderizzato pulito', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(640, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final notes = ReleaseNotes.parse('0.1.23', '''
## Novità
- **Scala unica (`DrinButtons`):** supporto *Non disturbare* e prefisso *801.
''');
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: ReleaseNotesDialog(notes: notes),
      ),
    );
    await tester.pumpAndSettle();

    // Nessun marcatore grezzo `**` o backtick visibile; l'asterisco isolato *801 resta.
    expect(find.textContaining('**'), findsNothing);
    expect(find.textContaining('`'), findsNothing);
    expect(
      find.text('Scala unica (DrinButtons): supporto Non disturbare e prefisso *801.'),
      findsOneWidget,
    );

    // Verifica presenza span grassetto, monospace codice e corsivo.
    final rich = tester.widget<RichText>(
      find.byWidgetPredicate(
        (w) =>
            w is RichText &&
            w.text.toPlainText().contains('Scala unica (DrinButtons):'),
      ),
    );
    final flattened = <TextSpan>[];
    void walk(InlineSpan s) {
      if (s is TextSpan) {
        if ((s.text ?? '').isNotEmpty) flattened.add(s);
        for (final ch in s.children ?? const <InlineSpan>[]) {
          walk(ch);
        }
      }
    }

    walk(rich.text);
    expect(
      flattened.any(
        (s) => s.text == 'DrinButtons' && s.style?.fontWeight == FontWeight.w700,
      ),
      isTrue,
    );
    expect(
      flattened.any(
        (s) =>
            s.text == 'Non disturbare' &&
            s.style?.fontStyle == FontStyle.italic,
      ),
      isTrue,
    );
  });
}
