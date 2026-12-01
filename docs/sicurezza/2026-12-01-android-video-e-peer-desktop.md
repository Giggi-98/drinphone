# Audit di sicurezza — Video Android, Vivavoce, ScreenPop mobile e Peer Discovery (2026-12-01)

Oggetto: completamento funzionalità foreground Android (`TextureView`/`CaptureTextureView`, `setSpeaker`, disattivazione `crmAutoOpen` su mobile) e rilevamento peer `DrinPhone Desktop` sullo stesso interno e server SIP (`RFC 3680` `reginfo+xml` + UDP locale `PeerDiscovery`).
File toccati:
- `android/app/src/main/kotlin/it/econnet/drinphone/AndroidVideoViewFactory.kt`
- `android/app/src/main/kotlin/it/econnet/drinphone/LinphoneSipBridge.kt`
- `android/app/src/main/kotlin/it/econnet/drinphone/MainActivity.kt`
- `lib/core/platform/video_surface.dart`
- `lib/features/call/native_video_view.dart`
- `lib/core/sip/peer_presence.dart`
- `lib/core/platform/peer_discovery.dart`
- `lib/core/sip/sip_engine.dart`
- `lib/core/sip/linphone_ffi_engine.dart`
- `lib/core/sip/linphone_android_engine.dart`
- `lib/app/phone_controller.dart`
- `lib/features/call/call_window.dart`
- `lib/features/preferences/preferences_view.dart`
- `lib/features/shell/home_screen.dart`

Confini attraversati: rendering camera locale (`Manifest.permission.CAMERA` runtime check su `setCameraPreview`), parsing XML SIP in ingresso (`application/reginfo+xml`), datagrammi UDP LAN/VPN sulla porta `47832`, visibilità stato peer in UI.

## Rivisto
| Punto | Esito | Evidenza |
|---|---|---|
| Protezione XXE su `parseReginfoXml` | OK | I documenti contenenti `<!DOCTYPE` o `<!ENTITY` sono scartati prima del parsing; si leggono solo tag `<registration>`/`<contact>`/`<unknown-param>` con regex dedicate |
| Dati esposti nel SIP `Contact` e su rete locale (`PeerDiscovery`) | OK | In `REGISTER` si aggiungono solo `x-dp=desktop\|mobile` e `x-dp-id` (primi 12 hex di SHA-256 su `installId`). Nei datagrammi UDP `47832` viaggiano solo `v`, `role`, `peer` (12 hex) e `acct` (24 hex di `SHA-256("drinphone-peer\|v1\|username@host")`): nessun numero interno, dominio SIP, hostname o password in chiaro |
| Validazione datagrammi UDP in ingresso | OK | Datagrammi `> 512` byte, non UTF-8, JSON malformati o con `acct` non corrispondente ad account `RegistrationStatus.ok` sono ignorati silenziosamente |
| Permesso `CAMERA` su anteprima webcam Android | OK | `setCameraPreview(true)` in `LinphoneSipBridge.kt` verifica/richiede `Manifest.permission.CAMERA` a runtime prima di aprire `CaptureTextureView` |
| ScreenPop su smartphone | OK | `crmAutoOpen` non scatta automaticamente su `Platform.isAndroid` per evitare che il browser copra la schermata di risposta; resta il solo click manuale su `Apri CRM` |

## Riscontri
- **confirmed**: nessuno.
- Run automatizzato della skill `security-audit`: **non eseguito** in questa sessione (skill non disponibile tra le skill installate dell'agente).

## Da validare su dispositivo fisico / emulatore
- Videochiamata reale H264/VP8 nei due versi su dispositivo fisico Android e "Prova webcam" con camera hardware.
- Rilevamento `DrinPhone Desktop` dal vivo: via SIP `Event: reg` (solo su server/proxy compatibili RFC 3680; su Yeastar/Asterisk `489 Bad Event` è previsto e gestito senza retry) e via `PeerDiscovery` con desktop e smartphone connessi alla stessa rete Wi-Fi/VPN e registrati allo stesso interno/server SIP.
