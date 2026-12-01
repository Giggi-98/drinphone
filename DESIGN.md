# DESIGN — DrinPhone "Squillo"

Fonte unica dello stile visivo. Ogni schermata, componente o funzione nuova
usa **questi** token e queste regole; se qualcosa manca, si aggiunge qui
(nello stesso commit) prima di usarlo nel codice. Riferimento grafico:
`docs/design/drin-design-system.html` (aprirlo nel browser). Decisione:
`DECISIONS.md` 2026-10-30 "Identità visiva Squillo".

**Idea.** "Drin!" è il suono dello squillo: lo squillo è il marchio. Base
**Squillo** (blu DRIN, giallo riservato a ciò che squilla, il "!" del logo
quando qualcuno chiama) con la **densità del Centralino** (righe compatte,
presenze come spie luminose, numeri in evidenza, molti interni a colpo
d'occhio).

## 1. Colore

Token in `lib/app/theme.dart` (`DrinColors`). Mai colori scritti a mano nei
widget.

| Token | Chiaro | Scuro | Uso |
|---|---|---|---|
| `brand` | `#1380C6` | `#4BA9EC` | logo, accenti grandi, selezione, focus |
| `primary` | `#0E6BA8` | `#4BA9EC` | pulsanti e testo d'azione (contrasto AA con `onPrimary`) |
| `onPrimary` | `#FFFFFF` | `#06182A` | testo su `primary` |
| `ink` | `#0B2A43` | `#E8F2FA` | testo principale |
| `muted` | `#4F6478` | `#93AABD` | testo secondario, icone a riposo |
| `ground` | `#EEF3F7` | `#0A1825` | fondo dell'app |
| `surface` | `#FFFFFF` | `#0F2233` | pannelli, finestre |
| `raised` | `#F6F9FC` | `#14293C` | righe, schede, campi |
| `panel` | `#E3EAF0` | `#1A3045` | tasti, chip, fondo delle spie |
| `line` | `#D3DFE8` | `#1E3A52` | bordi e divisori |
| `squillo` | `#FFB800` | `#FFC53D` | **solo** ciò che squilla (chiamata in arrivo, interno che squilla) |
| `onSquillo` | `#3D2C00` | `#2B1F00` | testo su `squillo` |
| `squilloLine` | `#B88300` | `#FFC53D` | bordi e onde dello squillo (il giallo pieno sul bianco non si vede) |
| `free` | `#1A9E68` | `#3CCB8C` | libero, registrato, rispondi |
| `onFree` | `#FFFFFF` | `#06182A` | icona su `free` (es. Rispondi) |
| `busy` | `#DC3E43` | `#FF6B6F` | occupato, errore, termina |
| `onBusy` | `#FFFFFF` | `#06182A` | icona su `busy` (es. Termina) |
| `away` | `#7C8B99` | `#7F93A6` | in attesa, non raggiungibile, offline |
| `presenceAway` | `#D97706` | `#FFA940` | presenza **Assente** (giallo-arancio distinto da `squillo`) |
| `presenceLunch` | `#0D9488` | `#2DD4BF` | presenza **Pausa pranzo** |
| `presenceOffWork` | `#5B5FC7` | `#A5A8FF` | presenza **Fuori ufficio** |

Regole:
- Uno stato = un colore = un significato, ovunque (spia, chip, pulsante).
- Il giallo `squillo` non si usa per avvisi, novità o decorazione.
- Verde solo per "rispondi/libero", rosso solo per "termina/occupato/errore";
  tutte le altre azioni sono neutre (`panel` + `ink`) o `primary`.
- Neutri leggermente blu, mai grigi puri; il tema scuro non è l'inverso del
  chiaro: stessi ruoli, contrasto AA (4.5:1 testo, 3:1 icone e bordi attivi).
  Verificato il 2026-10-30 su tutte le coppie d'uso (testo ≥ 5.05, icone
  ≥ 3.16); un token nuovo si aggiunge solo dopo la stessa verifica.
- `brand` (#1380C6) sul bianco fa 4.26: va bene per icone e testo ≥ 18 px
  grassetto, non per testo piccolo (lì `primary`).

## 2. Carattere

Font inclusi nell'app (`assets/fonts/`, OFL): identici su ogni piattaforma.

| Ruolo (`DrinText`) | Font | Dimensione / interlinea | Peso | Uso |
|---|---|---|---|---|
| `display` | Bricolage Grotesque | 28 / 34 | 800 | nome di chi chiama, titolo di schermata vuota |
| `title` | Bricolage Grotesque | 20 / 26 | 700 | titolo di sezione e di dialogo |
| `heading` | Onest | 15 / 20 | 600 | nome in una riga, intestazioni di gruppo |
| `body` | Onest | 14 / 20 | 400 | testo dell'interfaccia |
| `detail` | Onest | 12.5 / 16 | 400 | testo secondario (`muted`) |
| `label` | Onest | 12 / 16 | 600 | pulsanti piccoli, chip, badge |
| `number` | Red Hat Mono | 13 / 18 | 500 | interni e numeri nelle righe (cifre tabulari) |
| `numberLarge` | Red Hat Mono | 22 / 28 | 600 | numero in composizione, interno di chi chiama |
| `numberDisplay` | Red Hat Mono | 30 / 36 | 500 | tastiera del telefono: numero composto e cifre dei tasti |

Regole:
- Solo questi nove stili; niente `fontSize` scritto nei widget.
- Bricolage solo per `display` e `title`: è la voce del marchio, va dosata.
- Numeri (interni, telefoni, durate) sempre in `number`/`numberLarge`.
- Niente maiuscolo spaziato per le etichette, niente parola evidenziata in un
  titolo.

## 3. Spazio, densità, forme

- Griglia da 4: `s1`=4, `s2`=8, `s3`=12, `s4`=16, `s5`=24, `s6`=32 (`DrinSpace`).
- **Taglie pulsanti (`DrinButtonSize` / `DrinButtons`):** quattro ruoli sulla griglia da 4 con icone proporzionate (`xs` 24/14, `sm` 32/16, `md` 36/18, `lg` 44/20 con puntatore; salgono a `24/36/40/48` su touch senza mouse) e spaziatura coerente (`s1` per `xs`/`sm`, `s2` per `md`/`lg`). Su puntatore i pulsanti a icona usano `tapTargetSize: shrinkWrap` per evitare ingombri invisibili 48×48; nelle tessere/toolbar strette scalano automaticamente (`adaptiveForWidth`) così i bottoni affiancati hanno identico diametro.
- **Densità Centralino** con il puntatore (desktop): righe da 40, spaziatura
  `s2`. **Al tocco** (telefono, tablet): righe da 52 e bersagli da almeno 48
  (Material) / 44 pt (Apple). La densità si sceglie dal tipo di input, non
  dalla piattaforma.
- Raggi per ruolo (`DrinRadius`): controllo 8, riga/scheda 10, pannello 14,
  foglio e dialogo 20, pillola 999. Mai lo stesso raggio su tutto.
- Ombra solo per ciò che sta **sopra** (finestra di chiamata, dialoghi, menu);
  righe e schede si separano con `line` e `raised`, non con ombre.

## 4. Spie di presenza

Pallino da 8 con alone morbido del suo colore quando lo stato è vivo
(`free`, `busy`, `squillo`); `away` senza alone. L'interno che squilla usa
`squillo` con un impulso lento (non lampeggio). Cambio di stato: il pallino
si riempie in `fast`.

## 5. Movimento (`DrinMotion`)

| Token | Durata | Curva | Uso |
|---|---|---|---|
| `fast` | 120 ms | `easeOutCubic` | stati, spie, hover, pressione |
| `base` | 200 ms | `easeOutCubic` | pannelli, liste, chip, comparsa di elementi |
| `wide` | 320 ms | `easeInOutCubicEmphasized` | cambio schermata, finestra di chiamata |
| `ring` | 900 ms ciclo | oscillazione smorzata | avatar che squilla (±9° che si spegne) |
| `wave` | 1600 ms ciclo | `easeOut` | onde `squillo` attorno all'avatar |

Regole:
- Il movimento risponde a un'azione o a uno squillo; niente animazioni
  decorative in loop, niente entrate a cascata delle sezioni.
- Ovunque: pressione dei pulsanti (leggera molla), comparsa/scomparsa
  (dissolvenza + 4 px), cambio sezione (dissolvenza `base`), apertura della
  chiamata (`wide`).
- Finestra di chiamata: cresce (scala 0,2 → 1 e dissolvenza, `wide`
  enfatizzata) dal punto premuto che l'ha avviata, se recente (2 s),
  altrimenti dal centro; passaggi normale/ridotta/schermo intero e chiusura
  in dissolvenza con scala 0,96.
- Con "riduci movimento" del sistema (`MediaQuery.disableAnimations`) tutto
  diventa immediato e lo squillo resta solo colore.

## 6. Componenti chiave

- **Chiamata in arrivo**: avatar `brand` con oscillazione `ring`, due onde
  `squilloLine`, il "!" del logo in `squilloLine`, bordo `squilloLine`;
  Rispondi `free`/`onFree`, Rifiuta `busy`/`onBusy`; nome in `display`,
  interno in `numberLarge`.
- **Riga interno** (densa): spia, nome `heading`, stato `detail`, interno
  `number` allineato a destra, azioni che compaiono all'hover (sempre visibili
  al tocco).
- **Controlli di chiamata**: tasti rotondi `panel`, attivo = `primary`;
  Termina `busy` sempre a destra (desktop) o al centro in basso (telefono).
- **Badge**: pillola `label`; non letti in `busy`, "nuovo" in `primary`.
- **Tabella chiamate** (registro di questo PC e CDR del PBX): intestazione
  `label` in `muted` su riga da 36 con bordo `line` e la stessa spaziatura
  orizzontale delle righe (`s3` a sinistra, `48` riservati a destra per
  Richiama); righe da 52 separate da `line`, hover `raised` con raggio riga;
  Ora in `number` con il giorno sotto in `detail`; Tipo come sola icona
  (entrante `freeText`, persa `busyText`, uscente e interna `primary`) con la
  parola nel tooltip; nomi `heading` con numero
  sotto in `number` (se manca il nome il numero è sulla prima riga in `number`,
  mai in `heading`; se c'è anche la riga secondaria "risposto da" il numero
  sta accanto al nome in `number` `muted`); "risposto da" di gruppi e code in
  `detail` con freccia `primary`; esito come pillola `label` con spia
  (risposta `freeText`, persa/abbandonata/non riuscita `busyText`, casella
  vocale `primary`, occupato e altro `away`, fondo al 14%); durate allineate a
  destra in `number` (`m:ss`, `h:mm:ss`, "—" se zero); Richiama all'hover.
  Sotto una certa larghezza spariscono prima Durata e Tipo, poi Conversazione;
  i filtri vanno a capo sotto il titolo.
  Nel CDR del PBX, come nella pagina CDR del PBX: intestazioni ordinabili
  (testo `primary` e freccia sulla colonna attiva, doppia freccia `muted`
  sulle altre, allineate a destra sulle colonne numeriche; di default Ora
  dalla più recente); sopra la tabella il numero di chiamate in `label`
  `muted`, Aggiorna, scelta delle colonne (menu con spunte) ed "Esporta CSV"
  (pulsante bordato); sotto le pagine con "righe per pagina". Coda / gruppo /
  IVR con l'icona del passaggio in `primary` (IVR, call flow, coda, gruppo) e
  "+n" in `label` `muted`. Clic sulla riga: dialogo **"Dettagli chiamata"** a
  tre pannelli affiancati (impilati sotto 900 px):
  1. **Riepilogo** (`raised`, a sinistra): `ID` e `Ora` in `number`, `Tipo`,
     `Da`, `A` e `Ultimo partecipante` come pillole `panel` con avatar
     circolare (`brand`/`primary`), `Esito` (`OutcomePill`), `Chiuso da` e i
     soli campi aggiuntivi valorizzati (trunk, DID/DOD, registrazione).
  2. **Timeline** (`raised`, al centro): cronologia verticale divisa per
     `Leg 1`, `Leg 2`… con offset `mm:ss` in `number` `muted`, linea verticale
     `line`, nodi con icona di stato (`primary` per avvio/instradamento,
     `free` per risposta, `busy` per riaggancio), gruppo di interni che
     squillano in parallelo espandibile/collassabile ("Assegnata a n interni")
     e "Fine chiamata" in chiusura.
  3. **Ripartizione tempi** (`raised`, a destra): `Durata totale`, `Squillo` e
     `Conversazione` in `number` (`hh:mm:ss`), grafico ad anello (`squillo` per lo
     squillo, `free` per la conversazione, `away` per l'attesa in linea:
     corretto il 2026-11-11, prima il giallo marcava la conversazione)
     e legenda con durate e percentuali.
- **Filtro a pillola** (sopra le tabelle): alto 36, raggio `pill`, testo
  `label` "Etichetta: valore" con freccia; a riposo fondo `raised` e bordo
  `line`, etichetta `muted`, valore `ink`; con un valore diverso dal
  predefinito bordo e valore `primary`, fondo `primary` al 14%. Accanto,
  "Azzera filtri" (pulsante testo) solo se un filtro è attivo.
- **Menu** (account, tasto destro): fondo `surface`, bordo `line`, raggio
  `panel`, ombra; righe da 40 con icona `muted` a sinistra, testo `body`,
  spunta `primary` a destra per la voce scelta. Il tasto destro su interni,
  numeri e righe del registro offre sempre Chiama/Richiama e Copia numero
  (avviso "Copiato").
- **Conferma pericolosa**: dialogo con icona di avviso `busy`, Annulla
  (testo) e azione in `busy`/`onBusy`. Obbligatoria per ciò che non si
  annulla (rimuovere il PBX, svuotare il registro, uscire dall'account).
- **Legenda degli stati**: dialogo dal "?" accanto ai filtri; anello
  dell'avatar = linea (`free`, `busy`, `squillo`, `line` se non registrato),
  simbolo = presenza.
- **Vista a righe degli interni**: righe da 52 su più colonne (larghe fino a
  520), avatar 32, azioni a destra; alternativa alla vista a schede.
- **Sezione a griglia** (Preferenze, dati in sola lettura): campi su 2
  colonne sopra i 640 px, 1 sotto; stessa larghezza; sì/no come ✓ `freeText`
  / ✕ `muted`, elenchi brevi come chip `panel` in `label`; valore troncato
  intero nel tooltip.
- **Scorciatoie**: tutte con Ctrl (vedi `shortcuts.dart`), F1 le elenca con
  tasti disegnati (`panel`, bordo `line`, `number`); i tooltip del menu
  laterale mostrano la propria.
- **Rubrica**: lista continua (righe da 58 + divisore), niente pagine;
  indice A–Z a destra con le sole lettere presenti in `label` `primary`
  (le cifre e il resto sotto "#"), salto animato in `base`; sotto la lista
  "sola lettura dal PBX" e il numero di contatti.
- **Scheda al passaggio** (avatar di un interno): tooltip ricco con nome in
  `heading`, stato linea e presenza, email e cellulare dal PBX con icona.
- **Avviso con Annulla**: per le azioni che tolgono qualcosa senza conferma
  (togliere un preferito); l'avviso offre "Annulla" per qualche secondo.
- **Caricamento**: righe segnaposto `panel` ferme (`SkeletonRows`) al posto
  dello spinner nelle tabelle; elementi nuovi in lista con `FadeIn`
  (dissolvenza + 4 px in `base`, una volta); badge che cambiano numero con
  una piccola scala; pulsanti di chiamata con pressione a molla (0,94).
- **Barra Salva / Annulla** (Preferenze): fissa in fondo al pannello, compare
  in `base` solo con modifiche in sospeso o un errore; resta visibile mentre
  si scorre. La navigazione delle Preferenze resta la colonna a sinistra (non
  anche le schede orizzontali).
- **Intervallo di date**: dialogo (non pagina intera) largo fino a 760;
  scorciatoie a sinistra (Oggi, Ieri, Ultimi 7 giorni, Questa settimana,
  Settimana scorsa, Ultimi 30 giorni, Questo mese, Mese scorso, Ultimi 90
  giorni), due mesi affiancati con settimana da lunedì; estremi pieni
  `primary`, fascia `primary` al 14%, oggi con anello, giorni futuri spenti;
  sotto le date scelte in `number`, Annulla e Applica.
- **Segnalino dal vivo** (interni in chiamata, eventi 30011): pillola col
  colore dello stato (in conversazione `busy`, squilla `squilloLine`, sta
  chiamando `primary`, in attesa `away`) al 14%, nome dell'altro capo in
  `label` e durata che scorre in `number`; nelle liste strette solo simbolo
  e durata. Stessi simboli e colori nella tabella Chiamate in corso.
- **Segnalino "Chiamate in corso"** (menu laterale): pillola con spia ferma
  con alone e numero delle conversazioni contemporanee sul PBX (`busy` al
  14%, bordo al 60%); con soli squilli il loro numero in `squilloLine`;
  campanella accanto se ci sono anche squilli; dettaglio nel tooltip;
  sparisce quando il sistema è quieto.
- **Stato vuoto**: icona 40 `muted`, titolo `title`, una riga `detail`; mai
  tabelle vuote a tutta altezza.

## 7. Struttura adattiva

Barra laterale su desktop (≥ 1024), binario di icone su tablet (600–1023),
barra in basso su telefono (< 600). Stessi token in tutte; la chiamata in
corso su telefono occupa lo schermo intero.

**Telefono (< 600, `MobileScaffold`).** Struttura da app telefono, non il
desktop rimpicciolito:
- **Barra in basso** (Material `NavigationBar`, alta 68, fondo `surface`,
  bordo `line` sopra): cinque voci **sempre con etichetta** — Interni,
  Recenti, Tastiera, Rubrica, Segreteria; icona piena `primary` sulla voce
  scelta, contorno `muted` sulle altre, indicatore `primary` al 14 %; badge
  non letti in `busy` (Recenti, Segreteria).
- **Pagina** su `surface` (niente pannelli dentro la pagina).
- **Barra in alto** (56, fondo `surface`, nessun bordo): titolo della
  sezione in `title` a sinistra (s4 dal bordo); a destra le spie (Auto-DND,
  DrinPhone Desktop) come sole icone e l'**avatar dell'account** (36, anello
  = registrazione: `free` registrato, `away` in corso, `busy` errore, nessuno
  se non registrato; simbolo = presenza). Le pagine secondarie (Preferenze,
  Chiamate in corso, Eventi PBX) hanno la freccia indietro al posto della
  barra in basso; il tasto Indietro di sistema torna alla sezione di prima.
- **Foglio dell'account** (bottom sheet, raggio `sheet` in alto, maniglia):
  intestazione con avatar 48, nome `heading`, interno e dominio in `number`
  `muted`, pillola di registrazione; presenza come pillole da toccare (stesso
  colore e simbolo di §4); righe da 52 (icona `muted`, testo `body`): Tasti
  funzione / BLF, Chiamate in corso, Eventi PBX, Preferenze, Rinomina; tema e
  lingua come `SegmentedButton`; "Esci" in `busyText` in fondo.
- **Sezioni a tutta pagina**: niente pannello bordato dentro la pagina; il
  titolo è nella barra in alto, i filtri restano sotto in una riga che
  scorre; margini laterali s4. Interni sempre a righe (niente schede).
  Recenti e CDR (`CallTable` sotto 480 px): niente intestazioni, righe da 76
  su due livelli — contatto sopra, "Oggi 14:57" in `number` `muted`, esito
  e tipo sotto; Richiama a destra.
- **Dopo la chiamata**: striscia sottile sopra la barra in basso (nome,
  "Aggiungi nota", Chiudi); la scheda completa (etichette, nota,
  promemoria) si apre in un foglio.
- **Tastiera**: numero composto in `numberDisplay` centrato (tocco lungo =
  incolla), sopra fino a tre suggerimenti (interni e rubrica) in righe da
  52; tasti rotondi da 72 a fondo `raised` con bordo `line`, cifra in
  `numberDisplay`, lettere in `label` `muted`; sotto, Chiama `free`/`onFree`
  da 64 al centro e Cancella a destra (tocco lungo = svuota). Tocco lungo su
  0 = "+". Chiama a numero vuoto richiama l'ultimo numero composto.
- **Chiamata in arrivo** a schermo intero su `ground`: "Chiamata in arrivo"
  in `label` `muted`, avatar che squilla (§6), nome in `display`, numero in
  `numberLarge`; in basso Rifiuta (`busy`) a sinistra e Rispondi (`free`) a
  destra da 72, Rispondi in video in mezzo se c'è.
- **In chiamata** a schermo intero: in alto Riduci (freccia giù) e le spie
  (qualità, codec, REC, conferenza); al centro avatar 112, nome `display`,
  numero `numberLarge`, durata in pillola; sotto una griglia 3 × 2 di tasti
  da 64 con etichetta (Muto, Tastiera, Vivavoce se c'è, Attesa,
  Trasferisci — o Completa durante la consultazione —, Altro) e Termina
  `busy` da 72 al centro in basso. "Altro" apre un foglio con le
  azioni restanti (Nuova chiamata, Aggiungi partecipante, Unisci, Registra,
  Video, Note, Qualità rete, Apri CRM). La tastiera DTMF usa gli stessi
  tasti rotondi della Tastiera (64) con nome e durata sopra e "Nascondi
  tastiera"; trasferimento, note e qualità prendono il posto dell'avatar
  con un titolo e Chiudi. Con un pannello aperto la griglia sparisce e
  resta solo Termina. Riduci porta a una pillola sopra la barra in basso.

Su desktop l'interfaccia è in scala con la finestra (`DrinScale`): fattore
`larghezza / 1366`, tra 0,9 e 1,3, applicato a tutto (testo, icone, spazi,
colonne), così i caratteri seguono la larghezza e i contenuti occupano
l'intera finestra. Al fattore si moltiplica lo **zoom utente** (`appZoom`):
`Ctrl` + `+` / `Ctrl` + `−` (o `Ctrl` + rotella, che allora non fa scorrere
le liste) a passi del 10 %, da 70 % a 160 %, `Ctrl` + `0` torna al 100 %; vale con la finestra a fuoco, si salva nelle impostazioni e
mostra per 1,2 s una pillola `surface` con la percentuale in `number`
(comparsa `base`). Le larghezze di soglia qui sopra si misurano dopo la
scala e lo zoom. I contenuti non hanno larghezza massima: schede e campi si
allargano fino al bordo.

## 8. Come si verifica

Ogni modifica UI si fotografa (CLAUDE.md §8) nei due temi, a 390 px e a
1280 px, e si confronta con `docs/design/drin-design-system.html`. Un
colore, una misura o un'animazione che non sono qui sono un errore da
correggere, non una variante.
