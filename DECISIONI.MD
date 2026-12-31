# DECISIONI.MD - Configurazione Server Linux

Sintesi delle decisioni prese e delle informazioni utili per riprendere il progetto.
Questo file va aggiornato a ogni modifica.

Ultimo aggiornamento: 31/12/2026 - pannello versione **0.19.1**

---

## 1. Obiettivo

Script bash per configurare da zero un server **Debian 12 (bookworm) o 13 (trixie)** e un **pannello web**
in PHP per gestirlo. Tutto in italiano: messaggi degli script, interfaccia e documentazione.

## 2. Cartelle

Sul PC (`D:\claude-Code-WorkDir\linux-server-setup\`):

| Percorso | Contenuto |
|----------|-----------|
| `source\` | tutto il codice: script `.sh`, `config\`, `lib\`, `panel\`, `README.md` |
| `Documentazione\` | guide `.docx` e presentazione |
| `AppuntiModifiche.MD` | appunti dell'utente (non va modificato da Claude) |
| `DECISIONI.MD` | questo file |
| `updates\` | zip di aggiornamento, uno per versione (`server-setup-<versione>.zip`) |

Sul server:

| Percorso | Contenuto |
|----------|-----------|
| cartella copiata (es. `/root/setup`) | copia di `source`, da cui si lanciano gli script e `install-panel.sh` |
| `/opt/server-setup` | copia stabile degli script usata dal pannello |
| `/opt/server-panel` | file del pannello |
| `/var/lib/server-panel` | database SQLite del pannello e sessioni |
| `/etc/server-setup/sites/<host.dominio>.conf` | dati dei siti (scritti da `add-site.sh`, letti dal pannello) |
| `/etc/server-setup/panel-mfa.key` | chiave che cifra le chiavi delle app di autenticazione: creata una volta, mai sovrascritta |
| `/etc/server-setup/install-state` | servizi scelti in `install.sh`: `todo` (da completare) o `ok` |
| `/etc/server-setup/panel-source` | cartella da cui aggiornare il pannello |
| `/var/lib/server-backup` | impostazioni, credenziali delle destinazioni e registro dei backup (SQLite, solo root) |
| `/var/backups/pannello` | destinazione locale predefinita dei backup |
| `/var/lib/server-schedule` | pianificazioni e registro degli script (SQLite, solo root) |
| `/var/lib/server-tasks` | cartella dell'utente `server-tasks`, che esegue gli script generali |
| `/root/.server-setup-secrets` | password generate (mai mostrate a video) |
| `/var/log/server-panel/job.log` | registro delle operazioni lunghe (aggiornamento, pacchetti) |

## 3. Script

| Script | Funzione |
|--------|----------|
| `install.sh` | prima installazione guidata: chiede servizi e impostazioni, scrive `server.conf`, lancia gli script 01-06 |
| `01-ssh-webmin.sh` | SSH sicuro, firewall ufw, fail2ban, Webmin |
| `02-web-stack.sh` | Apache, PHP-FPM multi versione (repo Sury), MariaDB, phpMyAdmin, pannello |
| `03-mail-server.sh` | Postfix + Dovecot su MariaDB, DKIM, quote |
| `04-ftp-server.sh` | Pure-FTPd con FTPS, SFTP con chiave |
| `05-docker.sh` | Docker Engine e Compose |
| `06-dns-server.sh` | PowerDNS autorevole su MariaDB |
| `add-site.sh` / `site-ctl.sh` | crea/aggiorna siti; sospendi, riattiva, elimina, moduli richiesti |
| `db-admin.sh` | database e utenti MariaDB, accesso remoto, database di sistema |
| `mail-admin.sh` | domini, caselle, alias, protocolli, risponditore automatico |
| `ftp-admin.sh` | account FTP |
| `docker-admin.sh` | container, app Compose, console comandi |
| `dns-admin.sh` | zone e record |
| `file-admin.sh` | file di siti, app Docker e percorsi FTP (file manager), in ambiente isolato |
| `backup-admin.sh` | backup di siti, database, app Docker e zone DNS: destinazioni, pianificazione, coda, registro |
| `schedule-admin.sh` | script pianificati dei siti e generali: orari, esecuzione, registro |
| `panel-admin.sh` | utenti del pannello: autenticazione a due fattori, elenco dei diritti, nomina di un amministratore |
| `sys-admin.sh` | aggiornamento pannello, moduli mancanti, installazione pacchetti |

Configurazione in `config/server.conf` (modello in `config/server.conf.example`).

## 4. Regole generali decise

- **Nessun segreto in output**: le password generate vanno in `/root/.server-setup-secrets`.
- L'email dell'utente non va condivisa con servizi esterni.
- Gli script si possono **rilanciare**: le opzioni non indicate restano quelle salvate.
- Le eliminazioni chiedono conferma; senza terminale serve `ASSUME_YES=yes`.
  `ASSUME_YES` impostato dall'esterno (es. dal pannello) vale anche se `server.conf` dice `"no"`.
- Il pannello non esegue comandi di sistema da solo: passa sempre da
  `/usr/local/sbin/server-panel-helper` (unico comando ammesso in sudo), che controlla ogni argomento
  e poi richiama gli script in `/opt/server-setup`.
- Le operazioni lunghe (aggiornamento pannello, installazione pacchetti) girano nel servizio
  `server-panel-job`, così continuano anche se il pannello si riavvia.
- Codice bash: `set -Eeuo pipefail` con trap ERR; controllo con
  `shellcheck -x -e SC2034,SC1091,SC2059,SC2015`.

## 5. Versione del pannello

- Mostrata nella barra del menu, letta da `panel/VERSION`.
- Regola dell'utente: **+0.1 a ogni modifica**, salvo indicazione diversa.
- Storia: 0.4.0 (prima versione numerata) → 0.4.1 (indicata dall'utente) → 0.5.0 → 0.6.0 → 0.7.0 → 0.8.0 → 0.9.0 → 0.9.1 → 0.9.2 → 0.9.3 → 0.10.0 → 0.10.1 → 0.10.2 → 0.11.0 → 0.11.1 → 0.11.2 → 0.11.3 → 0.12.0 → 0.13.0 → 0.14.0 → 0.14.1 → 0.15.0 → 0.15.1 → 0.15.2 → 0.15.3 → 0.15.4 → 0.15.5 → 0.15.6 → 0.15.7 (indicata dall'utente) → 0.16.0 → 0.17.0 → 0.18.0 → 0.18.1 → 0.19.0 → **0.19.1** (indicata dall'utente).

## 6. Decisioni per area

### Prima installazione (dalla 0.15.0)
- `install.sh` non installa nulla da solo: scrive `config/server.conf` e lancia gli script 01-06, che restano utilizzabili
  uno per uno. Sei voci, una per script; Webmin, phpMyAdmin e pannello sono domande dentro la voce relativa.
- Domande in testo semplice (niente `whiptail`): funziona su ogni terminale. Tutte le domande prima, l'installazione dopo.
- Preselezionati solo 01 e 02. Senza 01 avvisa che il firewall non viene attivato.
- I valori `example.com` del modello non finiscono mai in `server.conf`. Senza email Let's Encrypt: `MAIL_SSL` e `FTP_SSL` a "no".
- `server.conf` ha permessi 600; se esiste ne viene salvata una copia e si cambiano solo le chiavi chieste.
- Gli aggiornamenti automatici di Debian (`apt-daily*`) sono fermati durante l'installazione, perché bloccano apt.
- Per un nuovo servizio 07: aggiungerlo a `SERVICES`, `SCRIPT`, `NAME`, `DESC` e `MARK`, più le sue domande.

### Siti web
- Struttura: `/home/web/<dominio>/<host>/{httpdocs,logs,tmp}`, utente `w_<dominio>`, pool PHP-FPM per sito.
- HTTPS con Let's Encrypt (`--ssl`) o certificato autofirmato (`--ssl-self`).
- **Tipi di sito** (dalla 0.16.0, `lib/proxy.sh`; `KIND` nei dati del sito): Sito WEB, Inoltro Porta (app su `127.0.0.1`, `--proxy`),
  Proxy: reverse, Proxy: Balancer, Proxy: FailOver. I siti creati prima non hanno `KIND`: vale Inoltro Porta se c'è `PROXY`, altrimenti Sito WEB.
  Colonna e filtro «Tipo» nell'elenco.
  - Server, controlli e regole in `/etc/server-setup/sites/<fqdn>.proxy` (righe con TAB); certificati accettati in `<fqdn>.ca.pem`.
  - Tutti i proxy usano `balancer://` di Apache: FailOver con `lbset` (ordine), Balancer con `loadfactor` (peso) e cookie `srvroute`.
  - Destinazioni: indirizzi privati liberi, pubblici solo dopo conferma, questo server e indirizzi riservati mai, anche da riga di comando.
  - Server HTTPS autofirmati: il pannello mostra l'impronta, poi è accettato solo quel certificato.
  - Regole di rewrite guidate (niente direttive libere), solo per i tre proxy: i siti web hanno i `.htaccess`. `/.well-known/acme-challenge/` è sempre esclusa.
  - Intestazioni `X-Forwarded-*` del visitatore scartate; `X-Server-Setup-Via` ferma con 508 un sito che richiama sé stesso.
    `install-panel.sh` aggiorna anche gli inoltri già esistenti (`proxy_headers_fix`).
  - Stato dei server letto da una pagina locale protetta da chiave (`/etc/server-setup/status.key`); un ricaricamento di Apache lo azzera.
- **Ripristino di Apache** (dalla 0.16.0, `apache_guard` in `lib/web.sh`): i file modificati sono salvati prima; se la configurazione non è valida
  o Apache non resta attivo dopo il ricaricamento si rimettono quelli di prima. Serve perché `configtest` non vede una porta occupata,
  che al ricaricamento ferma Apache del tutto.
- **Porte dei siti** (dalla 0.17.0, `lib/ports.sh`; `PORT` nei dati del sito): la porta scelta sostituisce 80 e 443.
  - Elenco delle porte ammesse in `/etc/server-setup/web-ports` (porta TAB http|https), da Sistema → Apache o `sys-admin.sh port-add|port-del|port-list`.
  - La porta 80 resta per Let's Encrypt e per il rinvio (302, non 301, perché la porta può cambiare). Lo stesso nome non può avere due siti su porte diverse.
  - `Listen` e regola ufw («Porta siti N») esistono solo finché un sito attivo usa la porta (`ports_apply`, `ports_firewall`).
  - Primo virtual host di ogni porta: accesso negato per i nomi sconosciuti (in HTTPS con il certificato autofirmato `porte.invalid`).
  - HSTS vale per tutte le porte di un nome: con una porta propria si invia `max-age=0`.
  - Porte rifiutate: sotto 1024, servizi del server, FTP passivo, porte in uscita del sistema, app Docker anche ferme, porte bloccate dai browser.
  - `docker-admin.sh` rifiuta i file compose che pubblicano una porta dell'elenco: al riavvio il container potrebbe prenderla prima di Apache.
- **Radice del sito** personalizzabile (`--docroot`), sempre dentro httpdocs; PHP può leggere tutto httpdocs.
- **Nuovo sito dal pannello**: controllo dei campi prima dell'invio, dati ripresentati in caso di errore
  (tranne la password FTP), dominio scelto da elenco o scritto a mano, utente FTP con accesso completo
  creabile insieme al sito. Un sito già esistente viene rifiutato.
- **Elenco siti**: colonne Sito (httpdocs) | Log | Totale (sito+log) | Database (non compreso nel totale).
  Spazio su disco in cache per 10 minuti, con pulsante «Ricalcola ora».
- **Credenziali del database** nella scheda del sito: pulsante «Mostra credenziali» (solo se il sito ha
  `db-credentials.txt`); il contenuto è mostrato **una sola volta** (ricaricando sparisce, pagina non memorizzata
  dal browser) e ogni richiesta è registrata. `site-ctl.sh db-credentials`.
- **Filtri dell'elenco siti**: dominio, PHP, protocollo, stato (scelta multipla), sito (testo, più valori con la
  virgola, cerca anche negli alias), dimensione totale in MB con intervalli `10..20`, `..20`, `10..`.
- **Copia dei certificati** dalla scheda del sito (`site-ctl.sh cert-export`): zip con certificato, catena completa,
  intermedi (solo Let's Encrypt) e LEGGIMI con scadenza e nomi; **chiave privata solo se richiesta** con la casella
  apposita. Il certificato è quello indicato nel vhost. Ogni download è registrato nel registro del pannello.
  Serve il pacchetto `zip` (installato da `02-web-stack.sh` e `install-panel.sh`).
- **Moduli necessari** (dalla 0.15.3): quelli Apache per PHP, HTTPS, inoltro e `.htaccess` attivi sono rilevati da soli; gli altri
  moduli PHP e Apache si indicano a mano (`MODULES_PHP`, `MODULES_APACHE`). Vale anche il nome del pacchetto (`php-mysql`):
  si controllano le estensioni che contiene. Il pannello elenca stato e rimedio, senza installare nulla da solo.
- **`.htaccess`** (dalla 0.15.3): scelta **per sito** (`HTACCESS` yes/no, vuoto = `WEB_ALLOWOVERRIDE`), spenta in partenza.
  - Solo direttive ammesse (`AllowOverrideList`, elenco in `lib/web.sh`); le altre ignorate, non errore 500 (`Nonfatal=All`).
  - **Mai `AllowOverride All`**: provato che con `RewriteRule [H=...,E=PHP_ADMIN_VALUE:open_basedir=/]` un sito diventa utente
    `panel`, quindi root. `fcgi_guard` toglie `PHP_VALUE` e `PHP_ADMIN_VALUE` in un `<Location>` generale e limita anche
    un eventuale `AllowOverride All` già presente; lo lanciano 02, `install-panel.sh` e `add-site.sh --htaccess`.
- **Utente FTP del sito**: nome proposto `host.dominio` (al massimo 32 caratteri); se il sito non ne ha, si crea dalla sua scheda.

### Database
- Più database per sito, chiamati `<prefisso del sito>_<nome>`; database anche non legati a siti.
- Accesso dall'esterno facoltativo (`DB_REMOTE`), con TLS e reti ammesse per ogni utente; regole ufw
  gestite in automatico.
- Database di sistema (mysql, sys, posta, FTP, DNS...) protetti: visibili solo in Sistema.
- Nei `GRANT` il `_` del nome è protetto (dalla 0.11.2), quindi `mysql.db.Db` contiene `nome\_db`: per mostrarlo o
  confrontarlo si tolgono le barre (`DB_NAME_SQL` in `db-admin.sh`) e il client si usa con `-r`, altrimenti le raddoppia.
- `db-admin.sh grants-fix` ripara gli accessi dalla rete creati con le versioni 0.11.2-0.14.0; lo lancia
  `install-panel.sh` a ogni aggiornamento (se non c'è nulla da riparare non cambia niente).

### FTP
- Account **legati a un sito** (tipi di accesso: full, httpdocs, httpdocs-ro, httpdocs-logs, logs, logs-ro)
  e **liberi** con più percorsi, ognuno in sola lettura o lettura e modifica.
- Scadenza con `delete_after` (-1 mai, 0 subito, N minuti dopo) e riattivazione.
- **Disattivazione manuale**: un account disattivato a mano non scade e non viene mai eliminato in automatico.
- SFTP con chiave pubblica facoltativo (`FTP_SFTP`).
- Eliminando un sito si eliminano i suoi account FTP.

### Filtri degli elenchi (dalla 0.9.3)
- Componente unico: `panel/public/assets/filters.js` + `filter_bar()` / `filter_row()` in `app/layout.php`.
  Filtri sul browser (nessuna nuova richiesta al server), applicati mentre si scrive.
- Tipi: testo (più valori separati da virgola, OR), scelta multipla (menu con caselle, OR), intervallo
  (`a..b`, `..b`, `a..`; un numero solo = da quel valore in su; decimali con virgola o punto; suffissi K/M/G/T).
  Filtri diversi si combinano (AND). Stato nell'indirizzo (`?f_<chiave>=...`), pulsante «Azzera filtri», conteggio
  «N di M».
- Usati in: elenco siti, elenco account FTP (utente, tipo, sito, accesso, scadenza, SFTP, stato), caselle del dominio
  di posta (indirizzo, protocolli, occupato, quota, % della quota, stato).

### Posta
- Postfix + Dovecot su MariaDB; Dovecot 2.3 (Debian 12) e 2.4 (Debian 13) con configurazioni separate nello script.
- **POP3** sempre installato e attivo (110/995, solo cifrato); `MAIL_ENABLE_POP3="no"` lo spegne per tutti.
- **Protocolli**: per dominio quelli attivi (`imap`, `pop3`, `smtp`), per casella quelli esclusi. Effettivi = dominio
  meno esclusi. «SMTP» significa invio con utente e password; la ricezione è sempre attiva. I domini nuovi
  partono con tutti i protocolli. Controllo fatto al login da Dovecot.
- **Risponditore automatico** con Sieve `vacation`, gestito **solo dall'amministratore** dal pannello (nessuna
  gestione da parte degli utenti per ora, niente ManageSieve):
  - periodi con data e ora (ora del server), **non sovrapponibili**;
  - modalità **per periodo**: solo alla prima email di ogni mittente nel periodo, oppure a ogni email;
  - regole per mittente: indirizzo esatto → dominio `@miaposta.it` (sottodomini compresi) → primo livello `*.it`
    → generico `*`; vale la più precisa;
  - risposta in **testo semplice**, oggetto per regola (vuoto = «Re: oggetto originale»), mittente = la casella;
  - il filtro guarda il mittente reale (busta), si risponde anche alla posta arrivata tramite alias;
  - attivazione e disattivazione automatiche (lo script confronta l'ora a ogni messaggio, in UTC);
    reset dei mittenti a ogni nuovo periodo (identificativo per periodo, inizio e modalità);
  - non risponde a mailing list, messaggi automatici, avvisi di mancata consegna.
- **Avvisi di spazio** (casella quasi piena / piena):
  - soglie **per dominio** in % della quota (`quota_warn_pct`, `quota_full_pct`; predefinite 80 e 95; 0 = nessun avviso;
    la prima deve essere minore della seconda);
  - controllo con timer systemd ogni 10 minuti (`mail-admin.sh quota-notify`), solo caselle attive con quota;
  - messaggio in italiano alla casella stessa, da `postmaster@<dominio>`, con `Auto-Submitted` (il risponditore non
    risponde); consegnato con `dovecot-lda` senza il blocco della quota, così arriva anche a casella piena;
  - un avviso per superamento: riparte solo se lo spazio torna sotto la soglia (tabella `quota_notices`);
  - pulsante «Controlla ora» nel dominio; nella pagina della casella l'ultimo avviso inviato.
- Aggiornamento di un server esistente: rilanciare `03-mail-server.sh`.

### Docker
- Console comandi nel pannello, con elenco di comandi ammessi e timeout di 60 secondi.
- Creazione app: nome e file compose restano nel modulo in caso di errore; pulsante «Svuota valori».
- **Template delle app** (dalla 0.15.4): tabella `docker_templates` nel database del pannello (`user_version` 4). Identificativo
  unico con più versioni, numerate da 0. Nuova versione: le precedenti diventano superate; eliminazione: la più alta rimasta torna
  in uso. Il numero di versione non si modifica; «superato» si può cambiare a mano. «Clona» chiede un nuovo identificativo.
  - La pagina Docker ha due schede (dalla 0.15.5): Docker e Template (`/docker/templates`, `dk_tabs()`).
  - Scegliendo «nessuno: scrivo il file a mano» il campo torna vuoto; conferma solo se il testo è stato scritto o modificato.
  - In «Nuova app» il template riempie solo il campo del file compose; il controllo del contenuto resta alla creazione dell'app.
  - Nessun legame tra template e app create. Solo amministratori (`docker.manage`): il file può contenere password.

### File manager (dalla 0.10.0)
- Voce «File» del menu, più i collegamenti nella scheda del sito e dell'app. Si parte sempre da un **elemento**: sito
  (`httpdocs`, tutte le operazioni), log del sito (`logs`, sola lettura), app Docker (cartella dell'app). `tmp`,
  `db-credentials.txt` e i **volumi Docker con nome** restano fuori.
- **Isolamento con `bubblewrap`** (`file-admin.sh` + `lib/files-box.sh`): in ogni operazione esiste solo la cartella
  dell'elemento. Motivo: controllare il percorso non basta, un sito compromesso può creare un collegamento verso `/etc`
  tra il controllo e l'uso. Scartati: solo `realpath`; un file manager PHP già pronto (servirebbero diritti ampi a `panel`).
- Nei siti si opera come utente del sito con gruppo `www-data`; nelle app come root con i soli privilegi sui file.
- `compose.yaml` si modifica **solo** dalla pagina dell'app, che ne controlla il contenuto; in uno zip viene ignorato.
- **Eliminazione definitiva** con riepilogo e conferma: niente cestino (occuperebbe disco e andrebbe gestito).
- Spostamento solo dentro lo stesso elemento e senza mai sovrascrivere; nel caricamento si sceglie salta (predefinito) o
  sovrascrivi. Aggiunte rinomina e nuova cartella.
- Zip estratto prima in una cartella provvisoria, poi unito alla destinazione: se è danneggiato non resta nulla a metà.
- Permessi dopo caricamento ed estrazione riportati a 640/2750 (siti) o 644/755 (app); con ACL ereditate (account FTP
  liberi) si ripristina la maschera, altrimenti quegli account perderebbero la scrittura.
- Limiti in `server.conf`: `FILES_MAX_UPLOAD_MB` 1024, `FILES_MAX_ZIP_MB` 2048, `FILES_MAX_EXTRACT_MB` 2048,
  `FILES_MAX_EXTRACT_FILES` 50000.
- Nomi dei file passati all'helper via stdin (base64), mai come argomenti. Caricamento a blocchi da 16 MB: il limite PHP di
  64 MB non cambia. Processi del pannello da 5 a 10.
- I diritti degli utenti limitati valgono per tutti gli elementi; `fm_allowed()` è il punto da estendere se un domani servissero limiti per elemento.
- **Percorsi FTP (dalla 0.10.1)**: in elenco i percorsi degli account FTP **liberi**, uno per cartella anche se usati da più
  account. Se il percorso è la cartella di un sito, dei log o di un'app si apre quell'elemento; dentro `logs` di un sito
  resta la sola lettura. I percorsi che contengono siti, app o parti riservate (es. `/home/web`) sono mostrati ma **non si
  aprono**: esporrebbero `db-credentials.txt` e le cartelle di altri siti.
- Nei percorsi FTP si opera come root con i soli privilegi sui file, perché i file hanno proprietari diversi. File nuovi
  640/750 come quelli caricati via FTP, con il proprietario della cartella; gli account conservano l'accesso con le ACL.
- **Decompressione** (dalla 0.15.4) di archivi già sul server: elenco dei tipi in `archive_format` (`lib/files-box.sh`) e
  `FM_ARCHIVES` (pannello), da tenere uguali. Destinazione: cartella corrente o sottocartella, creata se manca. Rifiutati
  collegamenti (anche hard link), file speciali, percorsi assoluti o con `..`. Esclusi 7z e rar (servirebbero altri programmi).
- **Clic sul nome di un file = Apri** (dalla 0.15.5, prima scaricava); se non è un file di testo, l'avviso offre il download.
- **Editor dei file di testo** (dalla 0.15.4): CodeMirror 5 incluso in `panel/public/assets/codemirror` (MIT, un solo file, nessun
  CDN, compatibile con la Content-Security-Policy). Scartati CodeMirror 6 (richiede un bundler) e Monaco (diversi MB).
  - Testo = senza byte NUL, fino a `FILES_MAX_EDIT_MB` (2 MB). Codifica e fine riga conservati.
  - Il salvataggio riscrive il contenuto senza sostituire il file: restano proprietario, permessi, ACL e bind mount dei container.
  - Impronta SHA-256 del file aperto: se sul server è cambiato, si chiede prima di sovrascrivere.
  - «Salva» chiude la finestra; Ctrl+S salva e la lascia aperta. Permessi: `files.download` per aprire, `files.manage` per salvare.
- **Dimensione delle cartelle** (dalla 0.15.7): calcolata a pagina già aperta (`sizes`, `du -b`), al massimo 15 secondi; oltre, pulsante
  «Calcola» per la singola cartella (50 secondi). Non viene conservata.
- Da valutare in seguito: permessi, volumi Docker con nome.

### Pannello: voce Sistema
- **Aggiorna pannello**: rilancia `install-panel.sh` dalla cartella di origine registrata. La cartella
  deve appartenere a root e non essere modificabile da altri (altrimenti si rifiuta, per sicurezza).
  La prima volta `install-panel.sh` va lanciato a mano per registrare la cartella.
- **Aggiornamento da file zip**: si carica lo zip di `source` (max 64 MB); controllo dei percorsi e scompattazione in
  un'area di prova; il pannello mostra versione, file cambiati e script proposti e **chiede conferma** prima di
  applicare. Applicazione: copia di sicurezza della cartella di origine (`/var/backups/server-setup`, ultime 10),
  copia dei file **senza cancellare** quelli assenti dallo zip, `config/server.conf` mai sovrascritto, rilancio degli
  script scelti (proposti quelli cambiati dei componenti installati, 02-06; **01 mai**), poi aggiornamento del pannello.
- **Confronto delle versioni** (dalla 0.18.0, riga `relation` di `upload-summary`): stessa versione con file identici → in evidenza
  «Scarta lo zip», «Reinstalla comunque» secondario; stessa versione con file diversi o versione più vecchia → avviso e conferma.
  Il ritorno a una versione precedente è permesso, tranne prima della 0.12.0 con utenti limitati. Zip senza `panel/VERSION` rifiutato.
- Mentre `source-apply` è in corso il pannello **non** legge `upload-summary`: l'area di prova viene cancellata durante il lavoro e la
  versione risultava vuota, con il falso avviso sui diritti limitati (corretto nella 0.18.0).
- **Database di sistema** con uso, dimensione e tabelle.
- **Moduli mancanti** di tutti i siti, con i siti che li richiedono; pulsante «Attiva» per i moduli già
  installati; installazione di pacchetti limitata a `phpX.Y-...` e `libapache2-mod-...`.
- **Schede** (dalla 0.15.3): Dashboard (database di sistema, moduli mancanti), Apache (moduli, parametri PHP), Aggiornamenti
  (pannello, file zip, ultima operazione), Utenti pannello (dalla 0.15.4; la pagina resta `/users`, nel modulo `users`). Una nuova sezione va nella scheda adatta (`SYS_TABS`).
- **Moduli Apache**: si attivano e disattivano, tranne quelli necessari al server (`APACHE_REQUIRED`), quelli incompatibili con
  PHP-FPM (mod_php, altri mpm) e quelli usati da un sito. Se la configurazione non è valida o Apache non riparte, si torna
  da soli ai moduli di prima. `02-web-stack.sh` non riattiva `expires` e `remoteip` se disattivati a mano.
- **Parametri PHP**: per versione, validi per tutti i siti; memoria, dimensione dei file e degli invii, file e campi per invio, tempi
  di esecuzione e di ricezione, durata delle sessioni, errori a schermo, fuso orario. Solo i valori diversi dai predefiniti vanno in
  `conf.d/95-server-setup-custom.ini`, che gli aggiornamenti non toccano. Il pannello ha valori propri.

### Pannello: autenticazione a due fattori (dalla 0.11.0)
- Codici TOTP (SHA-1, 6 cifre, 30 secondi: gli unici valori sicuri con Microsoft Authenticator). Solo per il pannello.
- **Obbligatoria per tutti**: senza app associata, l'associazione parte dopo la password. `PANEL_MFA="no"` la spegne in emergenza.
- **IP senza codice** per utente (IP o reti, IPv4 e IPv6): si salta **solo il codice**, mai la password. Senza app, da questi
  IP l'associazione si può rimandare («Più tardi»). La sessione aperta così è legata all'IP. Rifiutate `0.0.0.0/0` e `::/0`,
  avviso per reti ampie. Gli IP del server non valgono mai (un proxy locale li mostrerebbe per tutti).
- **Conferme (dalla 0.14.0): solo il codice, mai la password** (la password vale solo per chi non ha un'app o con la MFA spenta).
  Serve per agire su un amministratore, nominarlo o toglierlo e per modificare il proprio utente (`confirm_needed()`); non serve
  agli amministratori per gli altri utenti e per i gruppi. I gruppi non possono dare l'amministrazione.
- **Cambio password al prossimo accesso**: `users.must_change`; dopo l'accesso `dispatch()` apre solo `/login/password`. Data
  dell'ultimo cambio in `users.password_changed`. Ogni cambio passa da `set_password()` (o da `panel-user.php`).
- **Ogni amministratore gestisce tutti**. Gli altri (dalla 0.12.0)
  gestiscono solo la propria app e i propri codici di recupero; gli IP senza codice li imposta un amministratore.
- **10 codici di recupero** monouso, mostrati una volta. Vie di rientro: codice di recupero, altro utente, console
  (`panel-admin.sh mfa-reset`), `PANEL_MFA="no"`.
- Chiavi cifrate nel database (AES-256-GCM). La chiave di cifratura va considerata nel futuro backup, separata dal database.
- Ogni codice vale una volta; 5 errori in 15 minuti bloccano l'utente. Il tentativo si registra prima della verifica, così
  non si supera il limite con richieste simultanee.
- **Sessioni revocabili**: ogni pagina ricontrolla l'utente nel database. Prima un utente eliminato restava collegato.
- Il nome nell'app comprende quello del server: Microsoft Authenticator sovrascrive gli account con lo stesso nome.
- Scartati: notifiche push di Microsoft (serve Entra ID), servizi esterni per il QR, «ricorda questo dispositivo».

### Pannello: utenti con diritti limitati (dalla 0.12.0)
- Piano: `piani/piano-utenti-diritti-limitati.md`. I diritti **non** sono legati a domini o siti: gli utenti sono personale IT di
  un'unica azienda (supera l'idea di «lista di domini» degli appunti 2.7.1).
- Autorizzazioni assegnate tramite **gruppi** (anche più di uno) o direttamente; si sommano, **nessun divieto**.
- Elenco delle autorizzazioni assegnabili in `PERMS` (`app/perms.php`). Ogni modulo dichiara in `access` l'autorizzazione di ogni
  pagina e azione. **Ciò che non è dichiarato è riservato agli amministratori.** Controllo unico in `dispatch()`; nascondere
  moduli e pulsanti è solo aspetto.
- `*.view` = sola lettura di tutte le sezioni, anche future. Esclusi: credenziali dei database, certificati, file compose (possono
  contenere password), contenuto dei file, utenti e registro. I log di siti e container restano visibili.
- Non rendere mai assegnabili `docker.manage`, `docker.compose`, `files.manage`, `system.manage`, `users.manage`: equivalgono al
  controllo completo del server.
- **FTP temporanei** (`ftp.temp`): limiti imposti da `ftp-admin.sh` (`free-add --temp`, `temp-*`), non solo dal modulo. Dalla 0.14.0:
  cartella fissa `FTP_DATA_ROOT/temporanei/<account>`, scadenza entro `FTP_TEMP_MAX_DAYS` (7) giorni (predefinita la massima), una sola
  proroga di altrettanti giorni (`extended`), eliminazione dopo 7200 minuti (5 giorni). Chi li ha creati può prorogarli, cambiarne la
  password ed eliminarli, e vede solo i propri (`temp`, `created_by`). Dalla 0.15.1 la proroga è possibile solo se mancano meno di 2
  giorni alla scadenza (`TEMP_EXTEND_DAYS`, controllo in `ftp-admin.sh`); dalla 0.15.2 un account scaduto si
  può prorogare solo entro 3 giorni (`TEMP_REVIVE_DAYS`): poi, fino all'eliminazione (5 giorni), lo riattiva solo un amministratore
  impostando una nuova scadenza.
  La scheda dell'account indica se la proroga è stata usata; una scadenza cambiata da un amministratore non conta come proroga. `created_by` si registra per tutti gli account creati dal pannello.
- **Risponditori** (`mail.autoreply`, dalla 0.13.0): tutte le caselle. Riquadri in comune con la pagina della casella
  (`mail_autoreply_html()`); chi non vede la posta usa `/autoreply`.
- Diritti riletti a ogni pagina: la revoca ha effetto subito. Gruppo **Amministratori** fisso; ne deve restare almeno uno; nessuno
  può togliere l'amministrazione a sé stesso.
- `panel-user.php add` senza opzioni crea un utente **senza diritti**. Emergenza: `panel-admin.sh make-admin <utente>`.
- Tornando a una versione precedente alla 0.12.0 gli utenti limitati diventerebbero amministratori: `sys-admin.sh` lo impedisce
  (zip e «Aggiorna pannello»), `install-panel.sh` lanciato a mano da una vecchia cartella no.
- L'helper non sa quale utente del pannello ha chiesto il comando: il controllo dei diritti è solo nel pannello.

### Backup (dalla 0.15.6)
- Piano approvato dall'utente: `piano-backup.md`. Fuori da questa versione: ripristino dal pannello (istruzioni provate nel README),
  posta, certificati, configurazione del server, invio di email in caso di errore.
- `backup-admin.sh` + `lib/backup.sh`; dati in `/var/lib/server-backup/backup.sqlite` (tabelle `dests`, `jobs`, `elements`, `runs`), separati dal
  database del pannello perché contengono le credenziali: il pannello non le legge mai. Pacchetti nuovi: `lftp`, `sqlite3`.
- `server-backup.timer` avvia ogni minuto il servizio, che accoda i backup scaduti e li esegue uno alla volta. Un orario saltato si recupera una volta.
- Con «ogni X ore» gli orari partono dall'ora indicata ogni giorno se X divide 24, altrimenti da un'origine fissa.
- Docker: volumi compresi e app fermata durante la copia, entrambi modificabili. I container fermati sono scritti in
  `/var/lib/server-backup/stopped`: se il backup si interrompe (anche per un riavvio) il servizio li riavvia.
- Lettura dei dati in un ambiente isolato (`bwrap`) in sola lettura. Copia con nome `.part`, rinominata solo alla fine.
- Copie da conservare: 7 predefinite, 0 = tutte. Si eliminano solo le copie del registro, mai per nome o data.
- FTPS: certificato non riconosciuto accettato solo per impronta SHA-1. Cambiando server la password va riscritta.
- Cartelle locali solo dentro `/var/backups/pannello` e `BACKUP_LOCAL_ROOTS`; viene ricordato il disco, se manca il backup fallisce.
- Backup e aggiornamento del pannello non si sovrappongono (controllo in `job-start` dell'helper, in `install-panel.sh` e nel servizio).
- Autorizzazione `backups.manage` non assegnabile: decide che cosa root copia e dove. Solo amministratori.
- `date -d "GIORNO 12:00 +1 day"` legge `+1` come fuso orario: per i giorni usare i secondi.
- **Colonna «Backups»** (dalla 0.15.7) negli elenchi di siti, database, app e zone, con `bk_col()` e simili: «Sì (n)» conta i backup attivi,
  «Disattivati (n)» se ce ne sono ma nessuno è attivo (o l'elemento è sospeso), poi esito e data dell'ultima esecuzione fra tutti. Filtri
  «Backups» e «Ultimo backup», tranne nelle zone DNS, che non hanno filtri. La vede solo chi può aprire «Backup impostati».

### Schedulazione (dalla 0.19.0)
- Scelte dell'utente: per i siti solo file PHP; per gli script generali qualsiasi cosa; di norma non come root; solo periodicità semplici
  (niente sintassi cron per ora); esito solo nel pannello, senza email.
- `schedule-admin.sh` + `lib/schedule.sh`; dati in `/var/lib/server-schedule/schedule.sqlite` (tabelle `jobs`, `runs`), solo root perché
  comandi e output possono contenere password. `next_run` è in `lib/when.sh`, in comune con i backup.
- `server-schedule.timer` ogni minuto avvia `tick`. Ogni esecuzione è in un servizio proprio (`server-sched-<id>`, che scrive il registro) e il
  comando in un altro (`server-sched-<id>-cmd`), con utente, durata massima e chiusura di tutti i processi rimasti. Il nome del servizio
  impedisce due esecuzioni insieme dello stesso script. A differenza dei backup non c'è una coda: uno script lento non ferma gli altri.
- Siti: utente del dominio, `php.ini` e `conf.d` di FPM (non quelli da riga di comando) e `php_admin_value` riletti dal pool a ogni esecuzione,
  perché da riga di comando il pool non vale. Il file viene controllato con l'utente del sito, mai da root.
- Generali: utente `server-tasks` senza privilegi e con `NoNewPrivileges`; `root` si può scegliere, con un avviso nel modulo. Gli indirizzi web mai come root.
- Il comando passa sempre da un file in `/run/server-schedule`, non dagli argomenti di `systemd-run`, che interpreterebbe `$` e `%`.
- Autorizzazione `schedules.manage` non assegnabile: equivale al controllo del server. Con `schedules.view` comandi, argomenti e output non si vedono.
- L'aggiornamento del pannello non aspetta gli script in corso; durante l'aggiornamento non ne partono di nuovi.

### Pannello: regole per il codice (dalla 0.11.3)
- Ogni nuova pagina o azione va dichiarata in `access`; i moduli scritti a mano si racchiudono in `only('/azione', ...)`.
- `open_basedir` vieta al pannello di vedere `/usr/bin` e `/dev`: non controllare i programmi con `is_executable()` e in
  `proc_open` usare `['null']`, non il file `/dev/null`. Eseguire i programmi invece è permesso.
- Ogni `<script>` nella pagina deve avere `nonce="' . csp_nonce() . '"`, altrimenti il browser lo blocca senza avvisi.

### Pannello: pagina Stato
- Riquadro in cima (dalla 0.15.7, `sys-admin.sh overview`): sistema operativo, processore, pacchetti da aggiornare, data e ora.
  - Pacchetti: simulazione di `apt-get dist-upgrade` sugli elenchi già scaricati, senza collegarsi; risultato conservato in
    `/run/server-setup-updates` finché non cambiano elenchi o pacchetti. Il pannello non installa aggiornamenti.
  - L'ora è quella del server, con il suo fuso, e avanza nella pagina; indica se è sincronizzata.
- Avvisi di schedulazioni e backup non riusciti all'inizio della pagina, prima delle informazioni sul server (dalla 0.19.1).

### Interfaccia
- Barra del menu sempre visibile in alto.
- Dopo un errore i moduli conservano i dati inseriti; pulsante «Svuota valori» dove serve.

## 7. Come aggiornare il server di test

Modo consigliato (dalla 0.9.0): comprimi la cartella `source` in uno zip e caricalo da Sistema →
«Aggiornamento da file zip», controlla il riepilogo e premi «Applica aggiornamento».

A mano:
1. Copia il contenuto di `source` nella cartella di lavoro sul server (es. `/root/setup`), come root
   (oppure poi `chown -R root:root /root/setup && chmod -R go-w /root/setup`).
2. Dal pannello: Sistema → «Aggiorna pannello». In alternativa: `sudo bash panel/install-panel.sh`.
3. Se sono cambiati gli script di installazione di un servizio, rilancia lo script relativo (es. `04-ftp-server.sh`).

La prima volta (o su un server con pannello precedente alla 0.9.0) serve un aggiornamento a mano, perché il
caricamento dei file è attivo solo dalla 0.9.0.

## 8. Versionamento con git

- Repository git **locale** nella cartella principale del progetto sul PC (`D:\claude-Code-WorkDir\linux-server-setup`),
  ramo `main`. Esiste un remote su GitHub gestito dall'utente: Claude fa **solo commit locali, mai
  push**, e lavora come se il remote non esistesse.
- Un commit per ogni modifica completata, con messaggio in italiano che riporta la versione del pannello.
- Nel repository: `source\`, `Documentazione\`, `DECISIONI.MD`, `AppuntiModifiche.MD` (salvato così com'è).
  Esclusi (`.gitignore`): file temporanei di Word (`~$*`), `source/config/server.conf` (configurazione reale)
  e file di segreti.
- Fine riga sempre LF (`.gitattributes`), perché script e pannello girano su Linux.
- Per vedere la storia: `git log --oneline` nella cartella del progetto.

### Zip di aggiornamento

- A **ogni nuova versione** si crea lo zip di aggiornamento in `updates\server-setup-<versione>.zip`
  (cartella principale del progetto), da caricare in Sistema → «Aggiornamento da file zip».
- Si crea dopo il commit, dal contenuto di `source` nel commit:
  `git archive --format=zip --prefix=source/ -o updates/server-setup-<versione>.zip HEAD:source`.
  Così contiene solo file versionati: mai `config/server.conf`, segreti o file temporanei.
- La cartella `updates\` è esclusa da git (`.gitignore`): gli zip si possono sempre ricreare dal commit.

## 9. Test

- Ogni modifica è provata in container Debian 13 e Debian 12 con systemd, sia da riga di comando sia
  attraverso il pannello (script di prova automatici), più screenshot del pannello.

## 10. Non ancora incluso

- Backup: ripristino dal pannello, posta, certificati, configurazione del server, avvisi via email
- Schedulazione: sintassi di cron, avvisi via email
- Antispam / antivirus (es. Rspamd, ClamAV)
- Webmail (es. Roundcube)

## 11. Registro delle modifiche recenti

| Versione | Modifiche |
|----------|-----------|
| 0.4.0 | versione mostrata nella barra del menu; console Docker; correzione eliminazione app Docker |
| 0.4.1 | Docker: dati conservati dopo un errore, «Svuota valori» |
| 0.5.0 | radice del sito, spazio su disco, utente FTP alla creazione del sito, disattivazione FTP manuale |
| 0.6.0 | nuovo sito: controllo campi, dati conservati, scelta dominio; colonna Database; moduli richiesti |
| 0.7.0 | voce Sistema: aggiornamento pannello, database di sistema, moduli mancanti e pacchetti |
| 0.7.0 | (nessuna modifica al codice) creato DECISIONI.MD; avviato il repository git locale |
| 0.8.0 | posta: POP3, protocolli per dominio e casella, risponditore automatico con periodi e regole per mittente |
| 0.9.0 | Sistema: aggiornamento da file zip con riepilogo, copia di sicurezza e rilancio degli script cambiati |
| 0.9.1 | Sistema: aggiornamento del pannello, da file zip e ultima operazione riuniti in «Comandi di sistema»; dettagli dell'ultima operazione comprimibili (aperti se in corso o fallita) |
| 0.9.2 | Siti web: download dei certificati (zip, chiave privata facoltativa); Posta: avvisi di casella quasi piena e piena con soglie per dominio |
| 0.9.3 | Filtri negli elenchi di siti, account FTP e caselle; credenziali del database nella scheda del sito; corretto lo spazio occupato delle caselle che spariva con una casella disattivata nel dominio |
| 0.10.0 | File manager: file di siti, log e app Docker con navigazione, ordinamento, filtri, download anche in zip, caricamento a blocchi con estrazione degli zip, spostamento, rinomina, nuova cartella ed eliminazione, in ambiente isolato |
| 0.10.1 | File: anche i percorsi degli account FTP liberi, con collegamento dalla scheda dell'account. Corrette le barre di riempimento (memoria, disco, quota delle caselle), bloccate dalla Content-Security-Policy: ora sono elementi `<progress>`, rosse dal 90%. Corretto l'errore 500 con due accessi al pannello nello stesso istante |
| 0.10.2 | Docker: nella scheda dell'app, pulsante «Apri nel file manager» accanto al percorso della cartella |
| 0.11.0 | Autenticazione a due fattori: app TOTP con codice QR, codici di recupero, IP senza codice, scheda dell'utente, `panel-admin.sh`; le sessioni si chiudono quando l'utente viene eliminato, azzerato o cambia password; controllo dell'orologio del server |
| 0.11.1 | Sicurezza (3 problemi critici trovati con l'analisi del 23/12): `.htaccess` nei siti disattivato per default (`WEB_ALLOWOVERRIDE`, era `All`), così un sito non può più dirottare il proprio PHP sul processo del pannello (utente `panel` = root via sudo) né su quello di un altro sito; `open_basedir` anche sul pool del pannello e sul pool predefinito/phpMyAdmin, come seconda barriera che regge anche con `.htaccess` riattivato (lo spazio dei dischi nella dashboard passa ora dall'helper `disk-usage`); cartella dei log dei siti di proprietà di `root` (prima del sito), per bloccare la scrittura di file di root tramite link simbolici; estesa la lista `disable_functions` dei pool dei siti |
| 0.11.2 | Sicurezza (problemi medi/bassi dell'analisi del 23/12, esclusi phpMyAdmin/SSH/Webmin, da sistemare in seguito). Pannello: risolto lo stallo dell'helper con flussi grandi (stdout/stderr letti e stdin scritto in parallelo); `Content-Security-Policy` senza `'unsafe-inline'`, con nonce sugli script; `session.use_strict_mode`; confronto password a tempo costante anche quando l'utente non esiste; potatura periodica della tabella di audit; nessuna chiamata sudo prima del login; titolo pagina con escape. Nuovo sito: blocco se l'utente di sistema o il database collidono con un altro dominio. Database: nei `GRANT` il `_` del nome è trattato come carattere letterale (prima era un jolly, così l'utente di `a_b` poteva entrare anche in `axb`). Docker: controlli compose più severi (socket Docker/`use_api_socket`, `volumes_from`, `provider`, `network_mode`/`pid` `container:`, build privilegiata o con contesti/entitlement extra, hook di ciclo di vita privilegiati). `PANEL_ALLOWED_IPS` di default solo locale (`127.0.0.1 ::1`, prima aperto alle reti private). Posta: rifiutati gli indirizzi con `..` o punto iniziale/finale; file del risponditore scritto con nome casuale (niente scrittura di root tramite link simbolico); sessioni chiuse alla disattivazione della casella; corretto il refuso `mynetworks` (`127.0.0.0/9`→`/8`). Firewall: le vecchie regole ufw con lo stesso commento vengono rimosse prima di riscriverle, così cambiando porta o lista di IP non resta aperta la precedente |
| 0.11.3 | Corretto il codice QR dell'app di autenticazione, che non compariva più dalla 0.11.1 (`open_basedir`). Corretti gli script delle pagine bloccati dalla 0.11.2 (nonce mancante): avanzamento e scelta dei pacchetti in Sistema, regole del risponditore in Posta, «Aggiungi il mio IP» e «Copia» negli utenti |
| 0.12.0 | Utenti con diritti limitati: gruppi e autorizzazioni («Gestire i servizi», «Vedere tutte le pagine»), pagina «Il tuo profilo», controllo unico per ogni pagina e azione; chi esisteva già resta amministratore; blocco del ritorno a versioni precedenti se esistono utenti limitati; `panel-admin.sh users` e `make-admin` |
| 0.13.0 | Autorizzazioni «Creare account FTP temporanei» (pagina «FTP temporanei», `FTP_TEMP_MAX_DAYS`, `ftp-admin.sh free-add --temp` e `temp-list`) e «Gestire i risponditori» (pagina «Risponditori») |
| 0.14.0 | Utenti: password modificabile dalla scheda, «Cambio password al prossimo accesso», data dell'ultimo cambio; conferma con il solo codice e solo per amministratori e proprio utente. FTP temporanei: cartella fissa, scadenza massima predefinita, proroga una volta sola, password, eliminazione, 5 giorni prima dell'eliminazione automatica; chi ha creato l'account visibile agli amministratori. Stato: «Posta (IMAP/POP3)» |
| 0.14.1 | Database: corretti i nomi mostrati con le barre rovesciate in «Accesso a» (`asset\\_mynet\\_local`), con il collegamento che dava «Nome database non valido», e l'elenco «Utenti con accesso» vuoto nella scheda del database. Gli utenti abilitati da una rete con le versioni 0.11.2-0.14.0 non avevano accesso al database: corretto, e gli accessi già creati vengono riparati con l'aggiornamento (`db-admin.sh grants-fix`). «Togli accesso» toglie anche i permessi creati prima della 0.11.2 |
| 0.15.0 | Nuovo `install.sh`: prima installazione guidata con scelta dei servizi, domande con controlli, riepilogo, ripresa dopo un errore o un'interruzione. Corretta l'installazione del pannello, che dalla 0.11.2 si fermava con il firewall attivo se `PANEL_ALLOWED_IPS` era vuoto (regola IPv6 verso un indirizzo IPv4), e l'accesso tramite tunnel SSH, che veniva rifiutato |
| 0.15.1 | FTP temporanei: proroga solo quando mancano meno di 2 giorni alla scadenza; nella scheda dell'account FTP è indicato se la scadenza è stata prorogata. Utenti pannello: campo «Il tuo codice MFA per autorizzazione modifica» |
| 0.15.2 | FTP temporanei: chi ha creato un account scaduto può prorogarlo solo entro 3 giorni dalla scadenza; dopo lo riattiva solo un amministratore con una nuova scadenza |
| 0.15.3 | Scheda del sito: creazione dell'utente FTP se manca, `.htaccess` attivabili per sito, moduli Apache necessari rilevati e verificati; corretto `php-mysql` segnalato come mancante anche se installato (e gli altri nomi di pacchetto). Nuovo sito: utente FTP proposto `host.dominio`. Sistema diviso in schede (Dashboard, Apache, Aggiornamenti), con moduli Apache da attivare o disattivare e parametri PHP. Sicurezza: con `WEB_ALLOWOVERRIDE="All"` un sito poteva ancora arrivare al processo del pannello, corretto |
| 0.15.4 | «Utenti pannello» è una scheda di Sistema; nuove voci Backups e Schedulazione (segnaposto). File: «Decomprimi» per gli archivi già sul server e «Apri» per vedere e modificare i file di testo, con sintassi colorata e finestra disancorabile. Docker: template delle app con versioni, categorie e filtri |
| 0.15.5 | Pagina Docker divisa nelle schede Docker e Template. Nuova app: scegliendo di scrivere il file a mano il campo del file compose torna al valore iniziale. File: il clic sul nome apre il file invece di scaricarlo |
| 0.15.6 | Backup di siti, database, app Docker e zone DNS: pianificazione, destinazioni locali, FTP e FTPS, archivio o file singoli, copie da conservare, registro nella pagina Backups, riquadro nella scheda di ogni elemento, avviso in Stato. Nuovi `backup-admin.sh`, `lib/backup.sh`, servizio e timer `server-backup`. DNS: corretto `zone-export`, che toglieva `$ORIGIN` e dava un file non ricaricabile |
| 0.15.7 | Stato: sistema operativo, processore, pacchetti da aggiornare, data e ora. Colonna «Backups» in Siti web, Database, Docker e DNS, con filtri (nuovi per database e app). File: dimensione delle cartelle. Nuova app Docker: «Avvia subito» non spuntato. Corretto: una destinazione di backup locale in una cartella non ancora esistente non si poteva salvare |
| 0.16.0 | Tipi di sito con colonna e filtro: Sito WEB, Inoltro Porta, Proxy reverse, Balancer e FailOver. Server collegati con stato, controllo periodico e prova; regole di rewrite; certificati interni autofirmati con impronta. Ripristino automatico di Apache dopo un errore, blocco dei siti che richiamano sé stessi, intestazioni non falsificabili. Backup dei siti con le impostazioni |
| 0.17.0 | Porta dei siti al posto di 80 e 443, da un elenco di porte ammesse in Sistema → Apache: apertura e chiusura automatica in Apache e nel firewall, rinvio dalla porta 80, filtro «Porta» nell'elenco dei siti. Le app Docker non possono usare queste porte |
| 0.18.0 | Aggiornamento da file zip: confronto con la versione installata (uguale, più vecchia, più recente) con avvisi e pulsanti adatti; zip senza numero di versione rifiutato. Corretto il falso avviso «non conosce i diritti limitati» che poteva comparire mentre l'aggiornamento era in corso |
| 0.18.1 | Corretto l'elenco dei siti: con nomi lunghi (database, dominio, alias, destinazione) la tabella usciva dal riquadro e «apri» finiva fuori schermo. I nomi ora vanno a capo e, se non basta, la tabella scorre nel riquadro |
| 0.19.0 | Schedulazione: script PHP dei siti (con utente, versione e limiti di PHP del sito) e script generali (comandi o indirizzi web, con l'utente senza privilegi `server-tasks` o come root). Periodicità a minuti, ore, giorni, settimana e mese, «Esegui ora», interruzione, durata massima, registro con output, riquadro nella scheda del sito, avviso in Stato. Nuovi `schedule-admin.sh`, `lib/schedule.sh`, `lib/when.sh`, servizio e timer `server-schedule` |
| 0.19.1 | Stato: le schedulazioni terminate in errore sono segnalate all'inizio della pagina, con nome, sito e collegamento all'esecuzione; lì anche l'avviso dei backup. Schedulazione: la sezione per creare una nuova pianificazione è sotto l'elenco |
