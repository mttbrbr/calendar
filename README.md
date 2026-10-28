# Calendar

Calendario Flutter per Android 12+ e iOS 18+, progettato per funzionare senza
account e sincronizzarsi direttamente con CalDAV/Baïkal.

**Stato: prima implementazione di sviluppo, non MVP pronto al rilascio.**
L'app gestisce dati locali e account CalDAV direttamente dall’interfaccia:
discovery, calendari remoti, modifiche offline e sincronizzazione bidirezionale
di eventi e attività semplici. Le funzioni remote avanzate restano protette. Lo stato delle milestone è in [docs/status.md](docs/status.md).

## Disponibile

- Interfaccia minimale monocromatica (chiaro/scuro) in cui i colori dei calendari
  sono l’unica tinta; blocchi evento pieni con testo bianco a contrasto AA.
- Vista a tre giorni con colonne virtualizzate, scorrimento orizzontale che si
  ferma sempre su un giorno intero, scorrimento verticale,
  sovrapposizioni, indicatore dell'ora e area degli eventi di giornata intera.
- Creazione, modifica ed eliminazione locale di eventi e attività.
- Creazione di eventi ricorrenti giornalieri, settimanali, feriali, mensili e annuali,
  con intervallo e numero di occorrenze; regole personalizzate esistenti conservate.
- Trascinamento e ridimensionamento degli eventi non ricorrenti, con “Annulla”
  che non sovrascrive modifiche successive; zoom e controlli alternativi.
- Creazione disegnando: tenere premuto su uno spazio vuoto e trascinare in su o in
  giù seleziona l’intervallo (scorrendo da solo ai bordi); al rilascio l’editor è già
  compilato e basta scrivere il titolo. Può diventare evento o attività.
- Attività completabili con uno swipe verso destra; la timeline si apre sull’ora
  attuale e mostra attenuati gli eventi già conclusi.
- Pianificazione delle attività tramite blocchi collegati, senza cambiare la scadenza.
- Ricorrenza locale dopo completamento, cronologia e prevenzione dei doppi avanzamenti.
- SQLite/Drift con transazioni, revisioni, tombstone, indice FTS5 e struttura outbox.
- Backup/ripristino locale dall’interfaccia, con selettore documenti nativo,
  anteprima e ripristino transazionale in un archivio nuovo.
- Migrazioni SQLite v1/v2/v3/v4→v5, senza cancellare dati o operazioni pendenti.
- Preferenze persistenti per tema, vista, fuso e visibilità dei calendari.
- Vista mese con griglia e indicatori per giorno (scorrimento per cambiare mese)
  e agenda raggruppata per giorno.
- Viste giorno/settimana, mese e agenda con proiezione condivisa delle ricorrenze,
  comprese quelle di giornata intera; temi chiaro/scuro e calendari visibili selezionabili.
- Trasporto DAV con Basic/Digest, discovery, ETag, multiget, inventario e report incrementali.
- Lettura e scrittura iCalendar conservativa; VEVENT/VTODO, eccezioni, metadati
  delle attività e fusi VTIMEZONE con osservanze annuali/RDATE.
- Coordinatore DAV persistente verificato separatamente: invii condizionali,
  ripresa dopo interruzioni, backoff, importazione progressiva e conflitti.
- Collegamento multi-account CalDAV dall’icona nuvola o dalle impostazioni: URL
  HTTPS, nome utente e password nello storage sicuro, discovery e calendari dinamici.
- Creazione/modifica/eliminazione di eventi e attività remote semplici, completamento
  VTODO, ricerca offline, coda persistente e confronto esplicito dei conflitti.
- Sincronizzazione all’apertura/ripresa, dopo le modifiche e periodica in primo piano;
  stato locale/in attesa/errore, pausa account e aggiornamento delle credenziali.
- Parsing dei documenti modificati in isolate, cache delle proiezioni e aggiornamenti
  del drag/resize separati dalle schede e dalla griglia statica.
- Anteprima dell’orario durante il drag, spostamenti animati e ridimensionamento
  continuo, con rispetto della preferenza di riduzione delle animazioni.

La ricorrenza fissa completa, la modifica delle eccezioni, le attività remote dopo
completamento, i blocchi remoti, i nuovi promemoria, il background e i widget restano
milestone aperte. Gli inviti e le attività remote avanzate sono protetti in sola lettura. Non usare questa build come
unica copia di dati importanti.

## Avvio

Installare Flutter **3.47.8** stabile (Dart 3.13.7 incluso), Android SDK 36 e JDK 17.
Per iOS occorrono macOS e una versione di Xcode ammessa da App Store Connect.
Le credenziali del server personale non servono per eseguire l'app.

```sh
flutter pub get --enforce-lockfile
cd apps/calendar
flutter run
```

Per collegare Baïkal aprire l’icona nuvola → “Collega account CalDAV” e inserire
l’indirizzo del server, username e password. Basta il dominio (`calendar.example.org`):
l’app usa HTTPS, prova `/.well-known/caldav` e, se manca, `/dav.php/` sulla stessa
origine. Si può anche indicare l’URL completo (`https://calendar.example.org/dav.php/`).
I calendari vengono individuati automaticamente; si possono mostrare/nascondere
nel pannello “Calendari e impostazioni”. L’editor distingue i calendari CalDAV
ed usa l’ultima scelta come predefinita. I dati locali preesistenti restano locali;
il trasferimento tra archivi richiede una funzione separata. In HTTPS il server deve
avere un certificato attendibile dal dispositivo. Per server raggiungibili solo in
`http://` (per esempio via Tailscale) attivare “Connessione HTTP” nel modulo: con
il solo indirizzo l’app usa allora HTTP. Senza una rete già cifrata la password
viaggerebbe in chiaro.

Il primo avvio è vuoto. “Esplora con dati di esempio” inserisce dati soltanto
su richiesta e soltanto in un archivio ancora vuoto. Il fuso iniziale è Europe/Rome,
modificabile nel pannello dei calendari.

Per un SDK isolato nel repository, si può clonare il tag ufficiale e aggiungerlo
al PATH della shell: `git clone --depth 1 --branch 3.47.8 https://github.com/flutter/flutter.git .tools/flutter`,
quindi `export PATH="$PWD/.tools/flutter/bin:$PATH"`. La cartella `.tools` è ignorata
da Git. Il backup è accessibile da “Calendari e impostazioni” → “Backup e ripristino”.
I file esportati contengono i dati in chiaro e non includono credenziali.

## Verifica

```sh
bash tool/check.sh
docker compose -f infra/baikal/compose.yaml up --build -d --wait
bash tool/check-baikal.sh
docker compose -f infra/baikal/compose.yaml down
```

Il runner Flutter usa un socket di loopback e deve essere autorizzato ad aprirlo.
Lo script verifica anche selettori e gesture con i fusi del processo Europe/Rome
e Pacific/Apia, indipendenti dal fuso scelto nell’app.
Le prove SQLite vanno avviate dalla directory dell'app, come fa lo script,
perché Flutter costruisca gli asset nativi. Su Linux viene usata la SQLite di sistema;
su mobile il pacchetto sqlite3 distribuisce il proprio binario.

Per generare una schermata di revisione:

```sh
cd apps/calendar
CALENDAR_CAPTURE=/tmp/calendar-preview.png flutter test --no-pub test/calendar_test.dart --plain-name 'seeded timeline renders and can produce a review artifact'
```

## Documentazione

- [Architettura e invarianti](docs/architecture.md)
- [Piano e criteri delle milestone](docs/plan.md)
- [Stato, prove e limitazioni](docs/status.md)
- [Formato delle estensioni](docs/extensions.md)
- [Decisioni tecniche](docs/decisions.md)
- [Laboratorio Baïkal](infra/baikal/README.md)

Il database non viene mai cancellato automaticamente per risolvere un errore.
Le funzionalità remote non validate non vengono presentate come disponibili.
