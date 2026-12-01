# Audit di sicurezza — CallForegroundService & notifiche chiamata Android (2026-12-01)

Oggetto: servizio in primo piano Android per chiamate VoIP attive/in arrivo (`CallForegroundService`), permessi Android 13–15 e azioni rapide su notifica.
File toccati:
- `android/app/src/main/AndroidManifest.xml`
- `android/app/src/main/kotlin/it/econnet/drinphone/CallForegroundService.kt`
- `android/app/src/main/kotlin/it/econnet/drinphone/LinphoneSipBridge.kt`
- `android/app/src/main/res/drawable/ic_call_notification.xml`

Confini attraversati: ciclo vita `Service` Android, `PendingIntent`, permessi `FOREGROUND_SERVICE` / `FOREGROUND_SERVICE_PHONE_CALL` / `FOREGROUND_SERVICE_MICROPHONE` / `MANAGE_OWN_CALLS` / `POST_NOTIFICATIONS`, contenuto notifiche su schermata di blocco.

## Rivisto
| Punto | Esito | Evidenza |
|---|---|---|
| Esportazione componenti | OK | `<service android:name=".CallForegroundService" android:exported="false" ... />`: nessuna app esterna può inviare `ACTION_ANSWER` / `ACTION_DECLINE` / `ACTION_HANGUP` |
| Immutabilità `PendingIntent` | OK | Tutti i `PendingIntent` (`getActivity`, `getService`) usano `PendingIntent.FLAG_UPDATE_CURRENT \| PendingIntent.FLAG_IMMUTABLE` |
| Tipi Foreground Service Android 14+ | OK | `FOREGROUND_SERVICE_TYPE_PHONE_CALL` (con `MANAGE_OWN_CALLS`) sempre usato per chiamate/squillo; `FOREGROUND_SERVICE_TYPE_MICROPHONE` aggiunto **solo** quando `!incoming` e `RECORD_AUDIO` è già concesso |
| Dati esposti nelle notifiche | OK | Mostra solo `displayName`/`username` remoto (o `DrinPhone`) e stato generico (`Chiamata in arrivo` / `Chiamata in corso` / `In attesa`); nessuna credenziale SIP, dominio PBX o payload interno |
| Permesso `POST_NOTIFICATIONS` | OK | Richiesto su Android 13+ in `ensureCallPermissions` senza mai bloccare la chiamata se l'utente rifiuta (solo `RECORD_AUDIO` è requisito bloccante) |

## Riscontri
- **confirmed**: nessuno.
- Run automatizzato della skill `security-audit`: **non eseguito** in questa sessione (skill non disponibile tra le skill installate dell'agente).

## Da validare su dispositivo fisico / emulatore
- Verifica chiamata entrante/uscente su Android 14/15: attivazione `CallForegroundService`, visualizzazione notifica con azioni `Rispondi`/`Rifiuta`/`Riaggancia`, mantenimento audio a schermo bloccato e arresto del servizio a fine chiamata.
