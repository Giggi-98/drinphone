# 2026-12-01 — Revisione del porting Android (commit 24d3a7f..55ad83b) e UI telefono

**Oggetto.** Revisione in sola lettura del codice Android scritto il 30/11–1/12
(`LinphoneSipBridge.kt`, `CallForegroundService.kt`, `MainActivity.kt`,
`AndroidAudioBridge.kt`, `AndroidVideoViewFactory.kt`, manifest, gradle,
`linphone_android_engine.dart`, `peer_discovery.dart`, `peer_presence.dart`),
più la nuova struttura telefono (`mobile_shell.dart`, `call_window.dart`), che
non attraversa confini nuovi (nessuna credenziale, rete o permesso in più).

**Metodo.** Lettura incrociata dei due lati di ogni canale (nomi dei metodi,
chiavi, tipi), thread, ciclo di vita, permessi, log, componenti esportati.
Non è il run della skill `security-audit` (profilo `quick`) richiesto da
CLAUDE.md §9: **quello resta da fare**. Nessuna prova su telefono reale.

## Esito: a posto

- Thread: Core creato e iterato sul main looper; ogni handler ed `emit()` sul main.
- Contratto dei canali Kotlin ↔ Dart: nessuna differenza di nomi, chiavi o tipi.
- `EventSink` azzerato in `onCancel`; servizio `exported=false`; `PendingIntent`
  espliciti e `FLAG_IMMUTABLE`; nessun `Log.*`/`print` di password.
- Link `tel:`/`sip:` sempre con dialogo di conferma.

## Riscontri e correzioni

| # | Gravità | Riscontro | Stato |
|---|---|---|---|
| 1 | Alta (§9) | Log liblinphone a `LogLevel.Message` anche senza debug: belle-sip scrive i messaggi SIP interi, quindi SDP con `a=crypto … inline:` (chiavi SRTP SDES) e header `Authorization` finiscono in `linphone.log` (e logcat). Il report 2026-11-30 lo dava "OK" perché cercava solo `Log.*`. | **Corretto**: `Warning` senza debug (`LinphoneSipBridge.kt`, `handleStart`). Il log di debug può ancora contenerle: va attivato solo per diagnosi e cancellato dopo. |
| 2 | Alta | "Rispondi" nella notifica: trampolino servizio → `startActivity` (bloccato da Android 12) e risposta subordinata anche a `BLUETOOTH_CONNECT`/`POST_NOTIFICATIONS` (dialogo che in background non compare → squillo infinito). | **Corretto**: `PendingIntent.getActivity` → `MainActivity` (`ACTION_ANSWER`) → `onNotificationAnswer`, con il solo `RECORD_AUDIO`. |
| 3 | Alta | `startForeground(phoneCall\|microphone)` dal background su Android 14 → `SecurityException` non gestita in `onStartCommand` (crash, chiamata persa). | **Corretto**: ripiego su `phoneCall`; il microfono si aggiunge al prossimo aggiornamento in primo piano. |
| 4 | Media | Il Core vive con l'Activity: Indietro (Android ≤ 11) o la distruzione dell'Activity chiudono registrazione e chiamata. | **Mitigato**: `finish()` → `moveTaskToBack`. Correzione vera in F4 (Core nel servizio). |
| 5 | Bassa | Dopo `stop`/`start` i pulsanti della notifica non funzionano (listener azzerato e mai rimesso); mappe account non svuotate. | **Corretto** (`handleStart`, `dispose`). |
| 6 | Bassa | Video acceso a chiamata in corso senza controllare `CAMERA`. | **Corretto**: `setCallVideo(on)` passa da `ensureCameraPermission`. |
| 7 | Bassa | Notifica `VISIBILITY_PUBLIC`: nome e numero di chi chiama sulla schermata di blocco. | **Corretto**: `VISIBILITY_PRIVATE` + versione pubblica "DrinPhone · Chiamata in arrivo". |
| 8 | Bassa | Avvio del servizio dal background (Android 12+) fallisce in silenzio (`catch {}`): nessun avviso di chiamata ad app in background. | **Annotato**: ora si registra il solo tipo di eccezione. Risolve F4 (push FCM + `ConnectionService`). |
| 9 | Bassa | `PeerDiscovery`: niente `MulticastLock` (molti telefoni scartano il multicast in ingresso); `accountPeerHash` = SHA-256 senza sale di `interno@host`, ricavabile per forza bruta da chi è sulla LAN; un host della LAN può fingere un "Desktop presente" (solo indicazione in UI). | **Aperto** (nessun dato sensibile esposto oltre all'interno). |
| 10 | Bassa | Release firmata con la chiave di debug; regole R8 di `org.linphone` da verificare su build release. | **Aperto**: keystore di firma da creare (decisione e custodia: Econnet); build release provata sull'emulatore. |

Nessun riscontro `confirmed` resta aperto fra quelli che toccano credenziali o
chiavi. Da provare su telefono Android 13–15 reale con l'app in background:
2, 3, 4, 8.
