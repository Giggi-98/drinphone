# Audit di sicurezza — Bridge SIP Android (`LinphoneSipBridge` / `LinphoneAndroidEngine`) (2026-11-30)

Oggetto: integrazione della piattaforma Android (`it.econnet.drinphone`) e del bridge `SipEngine` verso `org.linphone:linphone-sdk-android:5.5.39` tramite Platform Channels (`drinphone/sip`, `drinphone/sip_events`).
File toccati:
- `lib/core/sip/linphone_android_engine.dart`
- `lib/main.dart` (`registerMobileSipEngine`)
- `android/app/src/main/kotlin/it/econnet/drinphone/LinphoneSipBridge.kt`
- `android/app/src/main/kotlin/it/econnet/drinphone/MainActivity.kt`
- `android/app/src/main/AndroidManifest.xml`
- `android/build.gradle.kts`, `android/app/build.gradle.kts`

Confini attraversati: passaggio credenziali SIP/TURN tra storage sicuro Dart (`flutter_secure_storage` / `AesGcmBox`) e bridge nativo Android; permessi Android (`RECORD_AUDIO`, `CAMERA`, `BLUETOOTH_CONNECT`, `INTERNET`, `ACCESS_NETWORK_STATE`, `MODIFY_AUDIO_SETTINGS`, `WAKE_LOCK`); parsing XML `dialog-info` BLF; file di log e registrazioni locali.

## Rivisto
| Punto | Esito | Evidenza |
|---|---|---|
| Credenziali SIP e TURN in memoria | OK | `Factory.createCore(null, null, applicationContext)` gira senza `linphonerc`; `password` e `turnPassword` passano solo sul `MethodChannel` locale `drinphone/sip` in `setAccounts`, mai salvate su file dal core |
| Log senza segreti | OK | Nessun `Log.*` o `debugPrint` in `LinphoneSipBridge.kt` o `LinphoneAndroidEngine` stampa password SIP, password TURN o segreti; `linphone.log` usa `LogLevel.Debug` solo quando l'utente abilita il debug esplicito (stesso confine noto di `ARCHITECTURE.md` §6) |
| Parsing XML BLF (`dialog-info`) | OK | `LinphoneSipBridge.kt` inoltra il testo `body?.utf8Text` a Dart; il parsing avviene interamente in `DialogInfoTracker` (`lib/core/sip/dialog_info.dart`), che scarta `<!DOCTYPE` e `<!ENTITY` |
| Sanitizzazione nomi file di registrazione | OK | `applyRecordFile` sanitizza `number` con `[^0-9A-Za-z+_-] -> _`, prevenendo path traversal da Caller-ID arbitrari |
| Encoding userinfo URI SIP | OK | `encodeSipUser` codifica i caratteri non sicuri nella parte userinfo prima di `createAddress`/`interpretUrl` |
| Permessi Android | OK | Dichiarati solo permessi VoIP essenziali (`INTERNET`, `ACCESS_NETWORK_STATE`, `RECORD_AUDIO`, `MODIFY_AUDIO_SETTINGS`, `WAKE_LOCK`, `BLUETOOTH`/`BLUETOOTH_CONNECT`, `CAMERA` opzionale con `required="false"`). A runtime `RECORD_AUDIO` è richiesto solo su `dial`/`answer` e `CAMERA` solo con `video = true` |
| Dipendenze e repository upstream | OK | Versione fissata `org.linphone:linphone-sdk-android:5.5.39` dal repository ufficiale `https://download.linphone.org/maven_repository`; licenza GPLv3 / commerciale (release blocker invariato prima di distribuire, `docs/licenze-e-compliance.md`) |

## Riscontri
- **confirmed**: nessuno.
- Run automatizzato della skill `security-audit`: **non eseguito** in questa sessione (skill non disponibile tra le skill installate dell'agente; la cartella output `~/security-audit-skill/drinphone` è presente). Da includere nel prossimo run mirato su WSL prima della distribuzione mobile.

## Da validare su dispositivo fisico Android
- Prompt runtime permessi `RECORD_AUDIO` / `CAMERA` / `BLUETOOTH_CONNECT` su Android 13–15 (concessione e rifiuto).
- Verifica reale di registrazione SIP (TLS/TCP), chiamata entrante/uscente, audio bidirezionale, BLF e assenza di credenziali in chiaro in `logcat` e `filesDir`.
