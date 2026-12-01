# Audit di sicurezza — Android ScreenPop e Call Links (`tel:`/`sip:`) (2026-12-01)

Oggetto: apertura URL CRM (`ScreenPop`) da Android verso il browser predefinito e ricezione intent esterni `tel:`, `callto:`, `sip:`, `sips:` verso `DrinPhone`.
File toccati:
- `android/app/src/main/AndroidManifest.xml`
- `android/app/src/main/kotlin/it/econnet/drinphone/MainActivity.kt`
- `lib/core/platform/screen_pop.dart`
- `lib/core/platform/call_links.dart`
- `lib/main.dart`

Confini attraversati: Intent Android in ingresso da browser/app di terze parti (`EXPORTED` su `MainActivity`), lancio `Intent.ACTION_VIEW` verso app esterne (`CATEGORY_BROWSABLE`), canali `MethodChannel('drinphone/platform')` e `MethodChannel('drinphone/instance')`.

## Rivisto
| Punto | Esito | Evidenza |
|---|---|---|
| Validazione URI ScreenPop (`openExternalUrl`) | OK | Doppio controllo lato Dart (`buildScreenPopUri` / `openAndroidScreenPopUrl`) e nativo Kotlin (`openExternalUrl`): ammessi solo schemi `http` o `https` con `host` non vuoto e lunghezza <= 2048; `Intent.ACTION_VIEW` + `CATEGORY_BROWSABLE`, mai `file://`, `content://`, `javascript:` o componenti interni |
| Gestione assenza browser (`ActivityNotFoundException`) | OK | `openExternalUrl` cattura `ActivityNotFoundException` e restituisce `false` senza crash; in Dart `openAndroidScreenPopUrl` gestisce `MissingPluginException` / `PlatformException` |
| Nessuna chiamata automatica da Intent esterni | OK | Gli intent `ACTION_VIEW`/`ACTION_DIAL` (`tel:`, `callto:`, `sip:`, `sips:`) estraggono solo l'URI (`<= 256` caratteri) verso `numberFromLink(...)` (`[+0-9]` <= 32 cifre, rifiuta `*`/`#` e host SIP) popolando `pendingCallLink`; l'utente deve sempre confermare in `_CallLinkDialog` (`home_screen.dart`) prima che parta `dial()` |
| Ciclo vita `launchMode="singleTop"` e cold/warm start | OK | `onCreate` salva `pendingCallLink` per `getInitialLink` (consumato una sola volta, azzerato alla lettura); `onNewIntent` aggiorna `setIntent` e invia `"open"` su `drinphone/instance` senza doppia consegna |
| `<queries>` Android 11+ | OK | Dichiarati solo `<intent>` specifici per `ACTION_VIEW` su `http`/`https` oltre a `PROCESS_TEXT`, evitando `QUERY_ALL_PACKAGES` |

## Riscontri
- **confirmed**: nessuno.
- Run automatizzato della skill `security-audit`: **non eseguito** in questa sessione (skill non disponibile tra le skill installate dell'agente).

## Da validare su dispositivo fisico / emulatore
- Verifica end-to-end con chiamata reale e URL CRM `https://...` per `ScreenPop` verso Chrome/browser di sistema su dispositivo/emulatore.
- Verifica click su link `tel:`/`sip:` da browser o rubrica di sistema (su emulatore `emulator-5554` è verificabile l'intent via `adb shell am start` fino alla comparsa di `_CallLinkDialog`).
