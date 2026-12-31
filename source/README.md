# Script di configurazione server Debian

Script bash per configurare una Debian 12 o 13 appena installata con:

1. **SSH sicuro, firewall, fail2ban e Webmin** (`01-ssh-webmin.sh`)
2. **Apache + PHP-FPM multi versione + MariaDB + phpMyAdmin** (`02-web-stack.sh`), con `add-site.sh` per creare i siti e Let's Encrypt e `db-admin.sh` per i database
3. **Posta con Postfix + Dovecot**, domini e caselle su MariaDB (`03-mail-server.sh`), con `mail-admin.sh` per gestirli
4. **Server FTPS con Pure-FTPd** e SFTP con chiave, account legati ai siti o liberi con scadenza (`04-ftp-server.sh`), con `ftp-admin.sh` per gestirli
5. **Docker Engine e Compose** (`05-docker.sh`), con `docker-admin.sh` per container e app
6. **Server DNS autorevole PowerDNS**, zone su MariaDB (`06-dns-server.sh`), con `dns-admin.sh` per zone e record
7. **Pannello web** per gestire siti, database, FTP, posta, Docker e DNS, installato insieme al web server su `https://PANEL_IP:8085`

Testati in container Debian 12 (bookworm) e Debian 13 (trixie) con systemd.

## Struttura

```
linux-server-setup/
├── install.sh                prima installazione guidata: chiede i servizi e lancia gli script 1-6
├── 01-ssh-webmin.sh          script 1
├── 02-web-stack.sh           script 2
├── 03-mail-server.sh         script 3
├── 04-ftp-server.sh          script 4
├── 05-docker.sh              script 5
├── 06-dns-server.sh          script 6
├── add-site.sh               crea/aggiorna un sito
├── site-ctl.sh               sospende, riattiva o elimina un sito
├── sys-admin.sh              operazioni di sistema (aggiornamento pannello, moduli, pacchetti)
├── db-admin.sh               gestisce database e utenti MariaDB
├── mail-admin.sh             gestisce domini, caselle e alias
├── ftp-admin.sh              gestisce gli account FTP
├── docker-admin.sh           gestisce container e app Docker Compose
├── dns-admin.sh              gestisce zone e record DNS
├── file-admin.sh             file di siti, app Docker e percorsi FTP (file manager del pannello)
├── backup-admin.sh           backup di siti, database, app Docker e zone DNS
├── schedule-admin.sh         esecuzione pianificata di script dei siti e generali
├── panel-admin.sh            azzera l'app di autenticazione degli utenti del pannello
├── panel/                    pannello web (installato da 02-web-stack.sh)
├── config/server.conf.example
└── lib/
    ├── common.sh             funzioni comuni (log, apt, backup, password)
    ├── web.sh                funzioni Apache / PHP / Let's Encrypt
    ├── proxy.sh              tipi di sito: server collegati, regole, stato
    ├── ports.sh              porte dei siti oltre a 80 e 443
    ├── mail.sh               funzioni DKIM e record DNS della posta
    ├── backup.sh             funzioni dei backup (copie, destinazioni)
    ├── schedule.sh           funzioni della schedulazione (esecuzione, registro)
    ├── when.sh               calcolo degli orari di backup e schedulazione
    └── files-box.sh          operazioni sui file, eseguite nell'ambiente isolato
```

## Prima installazione guidata

```bash
# copia la cartella sul server (es. con scp in /root/setup) e poi:
cd /root/setup
sudo bash install.sh
```

`install.sh` chiede quali servizi installare (base e sicurezza, web e pannello, posta, FTP, Docker, DNS), poi solo
le impostazioni che servono a quei servizi, con un valore già proposto. Mostra un riepilogo e, dopo la conferma,
scrive `config/server.conf` e lancia nell'ordine gli script da `01` a `06`.

- **Controlli**: ogni risposta viene verificata. Avvisa se le scelte su SSH potrebbero chiuderti fuori (il tuo IP non
  è nell'elenco degli ammessi, nessun utente amministratore) e se il firewall non verrebbe attivato.
- **Errori e interruzioni**: se uno script fallisce si può riprovare, saltarlo o fermarsi. Rilanciando `install.sh`
  vengono riproposte le risposte già date e i servizi mancanti (stato in `/etc/server-setup/install-state`).
- **Aggiungere un servizio in seguito**: rilancia `install.sh` e scegli solo quello. I servizi già installati sono
  segnalati e non vengono rilanciati, a meno di sceglierli.
- **Certificati**: senza un'email per Let's Encrypt, posta e FTP usano certificati autofirmati.
- **Cartella**: se gli script si trovano in un percorso modificabile da altri utenti propone di copiarli in
  `/root/setup`, perché altrimenti il pannello non potrebbe aggiornarsi da lì.
- `sudo bash install.sh --config-only` prepara solo `config/server.conf`, senza installare nulla.

Le impostazioni non richieste (es. limiti, percorsi, quote) restano quelle di `config/server.conf` e si cambiano lì.
Chi preferisce fare tutto a mano può seguire i passi qui sotto.

## Preparazione a mano

```bash
# copia la cartella sul server (es. con scp) e poi:
cd linux-server-setup
sed -i 's/\r$//' *.sh lib/*.sh config/*   # solo se i file arrivano da Windows (CRLF)
cp config/server.conf.example config/server.conf
nano config/server.conf                    # imposta i tuoi valori
```

Esegui sempre gli script come root, nell'ordine:

```bash
sudo bash 01-ssh-webmin.sh
sudo bash 02-web-stack.sh
sudo bash 03-mail-server.sh
sudo bash 04-ftp-server.sh
sudo bash 05-docker.sh
sudo bash 06-dns-server.sh
```

Gli script si possono rilanciare: rigenerano le configurazioni e non toccano dati, siti e caselle.
Prima di modificare un file di sistema ne salvano una copia in `/root/server-setup-backup/`.
Le password generate (utente admin, `dbadmin`, utente del database di posta) sono in `/root/.server-setup-secrets` (leggibile solo da root).
Il log di tutte le operazioni è in `/var/log/server-setup.log`.
Con `ASSUME_YES="yes"` gli script non fanno domande e confermano anche le eliminazioni (es. `mail-admin.sh domain-del`).

## Script 1: SSH e Webmin

- Hostname, fuso orario, aggiornamento del sistema e aggiornamenti di sicurezza automatici.
- Utente amministratore (`ADMIN_USER`) nel gruppo sudo, con la tua chiave pubblica (`ADMIN_SSH_PUBKEY`).
- SSH configurato in `/etc/ssh/sshd_config.d/00-server-setup.conf`: porta, login di root, password sì/no.
  **Protezione:** se imposti `SSH_PASSWORD_AUTH="no"` ma nessun utente ha una chiave autorizzata, lo script lascia attive le password.
- Firewall ufw (solo SSH e Webmin aperti, eventualmente limitati a `ADMIN_ALLOWED_IPS`) e fail2ban.
- Webmin dal repository ufficiale, su `https://IP:10000`. Si accede con root o con un utente sudo.

> Prima di chiudere la sessione SSH, apri un secondo terminale e verifica di riuscire ad entrare.

## Script 2: web

- Apache con `mpm_event` e PHP tramite PHP-FPM (`proxy_fcgi`), niente mod_php.
- Versioni PHP in `PHP_VERSIONS` (es. `"8.4 8.3"`). La versione inclusa in Debian (8.4 su Debian 13, 8.2 su Debian 12)
  non richiede repository esterni; le altre vengono dal repository Sury (`packages.sury.org`), aggiunto solo se serve.
  Nota: secondo php.net i pacchetti Sury contengono patch non ufficiali, tra cui telemetria nei moduli Apache e FPM.
- MariaDB: root accede solo da `sudo mariadb`; per phpMyAdmin viene creato l'utente `dbadmin`.
- phpMyAdmin su `PHPMYADMIN_ALIAS` (default `/phpmyadmin`, meglio cambiarlo), eventualmente limitato a `PHPMYADMIN_ALLOWED_IPS`.

### Creare un sito

```bash
sudo bash add-site.sh <dominio> <host> [opzioni]

sudo bash add-site.sh esempio.it www --ssl --db      # www.esempio.it + esempio.it, HTTPS, database
sudo bash add-site.sh esempio.it blog --php 8.3      # blog.esempio.it con PHP 8.3
sudo bash add-site.sh esempio.it static --no-php     # sito statico
sudo bash add-site.sh esempio.it www --php 8.4       # rilanciato: cambia versione PHP
sudo bash site-ctl.sh esempio.it www disable          # sospende il sito
sudo bash site-ctl.sh esempio.it www enable           # lo riattiva
sudo bash site-ctl.sh esempio.it www delete --delete-files --drop-db
sudo bash site-ctl.sh esempio.it www modules --php "intl gd" --apache "rewrite headers"   # moduli richiesti
sudo bash site-ctl.sh esempio.it www modules-check    # indica i moduli mancanti e come attivarli
sudo bash add-site.sh esempio.it www --htaccess       # legge i file .htaccess del sito (--no-htaccess: li ignora)
sudo bash site-ctl.sh esempio.it www cert-export --key  # zip con certificato HTTPS, catena e chiave privata
sudo bash site-ctl.sh esempio.it www db-credentials     # credenziali del database principale del sito
```

**Filtri degli elenchi** (siti, account FTP, caselle di un dominio): sopra la tabella, applicati subito.
Nei campi di testo si possono scrivere più valori separati da virgola (basta che uno sia contenuto); nei menu si
possono scegliere più valori. Le dimensioni accettano intervalli: `10..20` (da 10 a 20), `..20` (fino a 20), `10..`
(da 10 in su), `10` (da 10 in su), con decimali (`2,5`) e suffissi `K`, `M`, `G` (`1G..`). I filtri restano
nell'indirizzo della pagina, quindi si possono salvare nei preferiti.

**Copia dei certificati.** `cert-export` (o «Scarica certificati» nella scheda del sito) crea uno zip con il
certificato HTTPS usato dal sito, Let's Encrypt o autofirmato: `<sito>-cert.pem`, `<sito>-fullchain.pem`,
`<sito>-chain.pem` (solo Let's Encrypt) e `LEGGIMI.txt` con emittente, scadenza e nomi coperti. Con `--key` aggiunge
`<sito>-privkey.pem`. Da riga di comando lo zip viene salvato nella cartella corrente (permessi 600).

**File .htaccess.** Sono ignorati finché non si attivano per il singolo sito (`--htaccess`, o «Attiva .htaccess» nella
scheda del sito). `WEB_ALLOWOVERRIDE="All"` in `server.conf` li attiva per tutti i siti senza una scelta propria. Valgono solo
le direttive ammesse (riscritture, reindirizzamenti, intestazioni, pagine di errore, cache, tipi di file, password: elenco in
`lib/web.sh`); le altre, come `SetHandler` o `php_value`, vengono ignorate senza errori. Con `AllowOverride All` senza
limiti un sito poteva eseguire il proprio codice nel processo del pannello: il file
`/etc/apache2/conf-available/server-setup-fcgi.conf` chiude questa strada e non va tolto.

**Moduli necessari al sito.** I moduli Apache che servono alla configurazione (PHP, HTTPS, inoltro) e ai `.htaccess` attivi
sono rilevati da soli. Per gli altri, con `site-ctl.sh modules` (o dalla scheda del sito nel pannello) si salva l'elenco
dei moduli PHP e Apache di cui il sito ha bisogno, anche con il nome del pacchetto (`php-mysql`). `modules-check` li verifica: i moduli PHP sulla versione PHP del
sito (`php-fpmX.Y -m`), quelli Apache con `apache2ctl -M`. Per ogni modulo mancante indica se è presente ma non
attivo (con il comando `phpenmod` o `a2enmod` da lanciare) o se va installato (con il pacchetto `phpX.Y-...`).
Lo script non installa né attiva nulla da solo.

**Operazioni di sistema** (`sys-admin.sh`, usate dalla voce Sistema del pannello):

```bash
sudo bash sys-admin.sh modules-missing                 # moduli mancanti di tutti i siti, con i siti che li richiedono
sudo bash sys-admin.sh pkg-install php8.4-intl php8.4-redis   # solo pacchetti phpX.Y-... e libapache2-mod-...
sudo bash sys-admin.sh mod-enable php 8.4 calendar     # attiva un modulo già installato
sudo bash sys-admin.sh mod-enable apache headers
sudo bash sys-admin.sh mod-disable apache status       # non quelli necessari al server o ai siti
sudo bash sys-admin.sh apache-modules                  # moduli Apache installati, attivi o no
sudo bash sys-admin.sh php-params 8.4                  # parametri PHP dei siti: attuale e predefinito
sudo bash sys-admin.sh php-params-set 8.4 memory_limit=512M upload_max_filesize=100M post_max_size=120M
sudo bash sys-admin.sh php-params-reset 8.4            # torna ai valori predefiniti
sudo bash sys-admin.sh panel-update                    # rilancia install-panel.sh dalla cartella di origine
sudo bash sys-admin.sh upload-check /root/source.zip   # controlla uno zip di aggiornamento (area di prova)
sudo bash sys-admin.sh upload-summary                  # versione, file cambiati, script proposti
sudo bash sys-admin.sh source-apply 03                 # applica: copia, rilancia 03-mail-server.sh, aggiorna il pannello
```

**Aggiornamento da file zip** (Sistema → «Aggiornamento da file zip»): comprimi la cartella `source` (o il suo
contenuto) e caricala, al massimo 64 MB. Lo zip viene controllato (niente percorsi assoluti o con `..`, niente
collegamenti simbolici, deve contenere `panel/install-panel.sh` e `lib/common.sh`) e scompattato in un'area di prova
(`/var/lib/server-setup-update`). Il pannello mostra la versione, i file nuovi o cambiati e gli script di installazione
da rilanciare: sono proposti quelli cambiati dei componenti installati (02-06; lo script 01 di SSH e firewall non viene
mai rilanciato da qui). Con «Applica aggiornamento»: copia di sicurezza della cartella di origine in
`/var/backups/server-setup` (ultime 10), copia dei nuovi file (i file non presenti nello zip restano;
`config/server.conf` non viene mai toccato), rilancio degli script scelti e aggiornamento del pannello.

Il riepilogo confronta la versione dello zip con quella installata (dalla 0.18.0). Uno zip senza numero di versione
(`panel/VERSION`) non è accettato.

| Zip caricato | Che cosa propone il pannello |
|--------------|------------------------------|
| Più recente | «Applica aggiornamento» |
| Stessa versione, file identici | scartare lo zip; «Reinstalla comunque» serve a riparare il pannello o a rilanciare uno script |
| Stessa versione, file diversi | avviso con il numero di file diversi e «Applica comunque» |
| Più vecchia | avviso e «Torna alla versione ...»: le funzioni aggiunte dopo non sono più disponibili |
| Precedente alla 0.12.0, con utenti limitati | nulla: è bloccato (vedi «Utenti con diritti limitati») |

`install-panel.sh` ricorda la cartella da cui è stato lanciato (`/etc/server-setup/panel-source`). Per aggiornare
il pannello dal pannello stesso basta copiare i nuovi file in quella cartella e premere «Aggiorna pannello» in
Sistema. Per sicurezza la cartella e i suoi file devono appartenere a root e non essere modificabili da altri utenti
(altrimenti chiunque potesse scriverci farebbe eseguire comandi come root): se li copi con un altro utente, esegui
`chown -R root:root <cartella> && chmod -R go-w <cartella>`. Aggiornamento e installazione dei pacchetti girano in
un servizio a parte (`server-panel-job`), quindi continuano anche se il pannello si riavvia; il registro è in
`/var/log/server-panel/job.log`.

Rilanciando `add-site.sh` su un sito esistente, le opzioni non indicate restano quelle salvate
(versione PHP, alias); `--no-alias` toglie gli alias aggiuntivi.
I dati di ogni sito sono in `/etc/server-setup/sites/<host.dominio>.conf`, letti anche dal pannello.

| Opzione       | Effetto |
|---------------|---------|
| `--php X.Y`   | versione PHP del sito (default `PHP_DEFAULT_VERSION`) |
| `--no-php`    | sito statico |
| `--alias NOME`| ServerAlias aggiuntivo (ripetibile); con host `www` il dominio nudo è aggiunto in automatico |
| `--no-alias`  | rimuove gli alias aggiuntivi salvati |
| `--ssl`       | certificato Let's Encrypt (serve `LE_EMAIL`) e redirect HTTP → HTTPS |
| `--ssl-self`  | certificato autofirmato creato dallo script e redirect HTTP → HTTPS (siti interni o di prova) |
| `--renew-cert`| ricrea il certificato autofirmato |
| `--no-ssl`    | torna al solo HTTP |
| `--db`        | database e utente MariaDB dedicati, credenziali in `db-credentials.txt` |
| `--proxy PORTA` | inoltra il sito a un servizio su `127.0.0.1:PORTA` (es. un'app Docker), senza PHP; con `--ssl` diventa HTTPS |
| `--no-proxy`  | toglie l'inoltro e torna a un sito web |
| `--port PORTA` | porta del sito al posto di 80 e 443, tra quelle ammesse: vedi «Porte dei siti». `--port 0` torna alle porte normali |
| `--kind TIPO` | `web`, `port`, `reverse`, `balancer` o `failover`: vedi «Tipi di sito e proxy» |
| `--docroot PERCORSO` | radice del sito in una sottocartella di httpdocs (es. `public`), creata se manca; deve restare dentro httpdocs. `--docroot /` torna a httpdocs |

Ogni sito ha:

```
/home/web/<dominio>/<host>/
├── httpdocs/            file del sito e radice di default (proprietario w_<dominio>, gruppo www-data)
├── logs/                access.log, error.log, php_error.log (rotazione settimanale)
├── tmp/                 upload e sessioni PHP
└── db-credentials.txt   se creato con --db (solo root)
```

PHP gira con un pool FPM dedicato per sito, con l'utente `w_<dominio>` e `open_basedir` limitato alle sue cartelle.
Con `--docroot` Apache serve solo la sottocartella indicata, mentre PHP può comunque leggere tutto httpdocs
(utile per framework con cartella `public`). La radice scelta resta salvata quando si rilancia lo script.
Per `--ssl` il DNS del sito deve già puntare al server e la porta 80 deve essere raggiungibile.
Certbot viene installato alla prima richiesta e rinnova i certificati in automatico.

**Certificato autofirmato** (`--ssl-self`): utile per siti interni, di prova o non ancora raggiungibili da Internet,
dove Let's Encrypt non può verificare il dominio. Il certificato (chiave EC P-256) contiene il nome del sito e
tutti gli alias, e sta in `/etc/ssl/server-setup/<host.dominio>/`. Dura `SELF_SIGNED_DAYS` giorni (default 825,
il massimo accettato dai dispositivi Apple). Viene ricreato da solo quando cambiano gli alias o quando
mancano meno di 30 giorni alla scadenza e si rilancia `add-site.sh`. I browser mostrano un avviso finché il
certificato non viene accettato; per questo non viene inviato l'header HSTS.
Con `--ssl` si passa a Let's Encrypt: se la richiesta non riesce, il sito resta con il certificato autofirmato.

### Tipi di sito e proxy

| Tipo | `--kind` | A cosa serve |
|------|----------|--------------|
| Sito WEB | `web` | un normale sito, con file e PHP su questo server |
| Inoltro Porta | `port` | un'app di questo server in ascolto su `127.0.0.1` (come `--proxy PORTA`) |
| Proxy: reverse | `reverse` | inoltra a un server interno, anche con un percorso (`http://192.168.1.20:8080/app`) |
| Proxy: Balancer | `balancer` | divide il traffico tra più server, ognuno con il suo peso |
| Proxy: FailOver | `failover` | usa il primo server raggiungibile, nell'ordine indicato; quando il principale torna, torna in uso da solo |

```bash
sudo bash add-site.sh esempio.it app --kind reverse  --server http://192.168.1.20:8080
sudo bash add-site.sh esempio.it app --kind balancer --server http://192.168.1.20:8080=2 --server http://192.168.1.21:8080
sudo bash add-site.sh esempio.it app --kind failover --server http://192.168.1.20 --server http://192.168.1.21 --check /salute
sudo bash site-ctl.sh esempio.it app servers --test    # stato dei server e prova di collegamento
```

| Opzione | Effetto |
|---------|---------|
| `--server URL[=PESO]` | server collegato, `http://` o `https://` (ripetibile: l'elenco indicato sostituisce quello salvato) |
| `--check PERCORSO`, `--check-every SECONDI` | pagina di controllo e intervallo (10). Senza pagina, balancer e failover controllano solo il collegamento |
| `--sticky` / `--no-sticky` | balancer: ogni visitatore resta sullo stesso server, con il cookie `srvroute` (attivo se non si indica) |
| `--rule AZIONE DA A` | regola: `rewrite` cambia il percorso inviato al server, `301` e `302` reindirizzano il visitatore. `*` in fondo è il resto del percorso. `--no-rules` le toglie |
| `--send-host site\|server` | nome inviato al server: quello del sito o il suo |
| `--tls verify\|pin` | server `https://`: certificato di un'autorità riconosciuta, oppure autofirmato con impronta da confermare; poi vale solo quello |
| `--allow-public` / `--private-only` | ammette o rifiuta server con indirizzo pubblico (rifiutati se non si indica) |

- Sono sempre rifiutati questo stesso server, gli indirizzi riservati (`127.0.0.1`, `169.254.x.x`...) e le porte 80 e 443 locali.
  Per un'app di questo server si usa «Inoltro Porta».
- Il server riceve `X-Forwarded-For`, `X-Forwarded-Proto`, `X-Forwarded-Host` e `X-Real-IP` scritti da Apache: quelli inviati dal visitatore
  vengono scartati. I WebSocket funzionano.
- Se un server si spegne, le richieste in corso su quel server vanno perse (errore 502); le successive passano agli altri.
- Se una modifica rende Apache non valido o gli impedisce di ripartire, viene rimessa la configurazione di prima.
- La configurazione dei proxy è in `/etc/server-setup/sites/<host.dominio>.proxy`.

### Porte dei siti

Un sito può usare una porta propria al posto di 80 e 443, ma solo tra quelle ammesse. L'elenco si gestisce dal pannello, in
*Sistema → Apache → Porte dei siti*, o da riga di comando:

```bash
sudo bash sys-admin.sh port-add 8443 https         # ammette la porta 8443, in HTTPS
sudo bash sys-admin.sh port-list                   # porte ammesse, aperte o chiuse, e siti che le usano
sudo bash add-site.sh esempio.it app --port 8443 --ssl-self
sudo bash add-site.sh esempio.it app --port 0      # torna a 80 e 443
sudo bash sys-admin.sh port-del 8443               # solo se nessun sito la usa
```

- Ogni porta è HTTP oppure HTTPS per tutti i siti. Quella HTTPS richiede un certificato, quella HTTP non lo ammette.
- La porta si apre, in Apache e nel firewall, solo finché un sito attivo la usa. Se il server è dietro un router, va inoltrata anche lì.
- La porta 80 del sito resta per la verifica Let's Encrypt e per rimandare i visitatori alla porta scelta.
- Un nome sconosciuto su una di queste porte riceve «accesso negato»: né gli altri siti né phpMyAdmin.
- Non sono ammesse le porte già usate, quelle dei servizi del server (SSH, pannello, Webmin, MariaDB, FTP passivo), quelle delle app Docker,
  quelle dei collegamenti in uscita (32768-60999) e quelle che i browser non aprono (es. 6000).
- Le app Docker non possono pubblicare le porte di questo elenco.

### Database

`db-admin.sh` gestisce database e utenti MariaDB, anche non legati a un sito
(gestionali, report, applicazioni esterne):

```bash
sudo bash db-admin.sh db-add gestionale                # crea il database (utf8mb4)
sudo bash db-admin.sh db-add shop --site www.esempio.it # database del sito: www_esempio_it_shop
sudo bash db-admin.sh user-add gest_app gestionale     # utente con tutti i permessi sul database
sudo bash db-admin.sh grant gest_app report            # accesso anche a un altro database
sudo bash db-admin.sh revoke gest_app report
sudo bash db-admin.sh user-passwd gest_app
sudo bash db-admin.sh db-list                          # dimensione, tabelle e sito collegato
sudo bash db-admin.sh user-list
sudo bash db-admin.sh grants-fix                       # ripara gli accessi dalla rete creati con le versioni 0.11.2-0.14.0
sudo bash db-admin.sh help
```

- Un sito può avere più database: oltre a quello creato con `add-site.sh --db` (chiamato come il sito,
  es. `www_esempio_it`) se ne aggiungono altri con `db-add <nome> --site <sito>`, che si chiamano
  `<prefisso del sito>_<nome>`. `site-ctl.sh delete --drop-db` li elimina tutti, insieme agli utenti con lo
  stesso nome.
- La password viene chiesta (vuota = generata); minimo 10 caratteri, senza apici né barre rovesciate.
- Gli utenti si collegano da questo server (`localhost`). Per renderli raggiungibili dall'esterno vedi sotto.
- Nomi: lettere minuscole, numeri e `_` (database fino a 64 caratteri, utenti fino a 32).
- I database di sistema, della posta, dell'FTP e del DNS e i loro utenti (`root`, `dbadmin`, `mailuser`,
  `ftpuser`, `pdns`) sono protetti. Eliminando il database di un sito, il sito resta ma perde il collegamento al database.

#### Database raggiungibili dall'esterno

Con `DB_REMOTE="yes"` in `server.conf` e `sudo bash db-admin.sh remote-setup` (lo fa anche `02-web-stack.sh`):

- MariaDB ascolta in rete (`DB_REMOTE_BIND`, default tutti gli indirizzi) sulla porta 3306, con un certificato
  TLS in `/etc/mysql/ssl` (autofirmato, nome `DB_REMOTE_HOSTNAME`). Con `DB_REMOTE_REQUIRE_TLS="yes"` (default)
  le connessioni remote senza cifratura vengono rifiutate.
- Nessun utente è raggiungibile finché non gli si assegna una rete: ogni utente può avere più IP o reti IPv4
  (`/8`-`/32`) o IP IPv6 singoli. Stessa password e stessi database dell'accesso locale.
- Il firewall (ufw) apre la 3306 solo alle reti assegnate e si aggiorna a ogni modifica.
- Gli utenti protetti (`root`, `dbadmin`, posta, FTP, DNS) non possono essere resi raggiungibili.

```bash
sudo bash db-admin.sh host-add shopuser 203.0.113.10      # un IP
sudo bash db-admin.sh host-add shopuser 192.168.10.0/24   # una rete
sudo bash db-admin.sh host-del shopuser 192.168.10.0/24
```

Nel client: host del server, porta 3306, TLS attivo. Il certificato è autofirmato: copia
`/etc/mysql/ssl/server-cert.pem` sul client e usalo come CA (es. `mariadb --ssl-ca=server-cert.pem`), oppure
disattiva la verifica del certificato. Per tornare indietro: `DB_REMOTE="no"` e di nuovo `remote-setup`.

## Script 3: posta

- Postfix con domini, caselle e alias letti da MariaDB (database `mailserver`, utente in sola lettura `mailuser`).
- Dovecot per IMAP (143/993) e POP3 (110/995, spegnibile per tutti con `MAIL_ENABLE_POP3="no"`), consegna via LMTP
  e autenticazione SMTP.
  Debian 13 usa Dovecot 2.4 (sintassi nuova), Debian 12 la 2.3: lo script scrive la configurazione giusta.
- Invio dai client sulle porte 587 (STARTTLS) e 465 (SSL), solo autenticati e solo con il proprio indirizzo o un suo alias.
- **Quote per casella** (`quota_mb` nel database, 0 = illimitata), applicate da Dovecot con il driver `count`.
  Postfix chiede a Dovecot (servizio `quota-status`) se la casella è piena e in quel caso rifiuta il messaggio
  già in SMTP con `552 5.2.2 Mailbox is full`, così il mittente riceve subito l'avviso. È concesso un margine del 10%
  per l'ultimo messaggio. I client IMAP vedono quota e spazio usato.
- Caselle in `/var/vmail/<dominio>/<utente>/Maildir`, cartelle Drafts, Sent, Junk, Trash e Archive create in automatico.
- Firma DKIM con OpenDKIM: ogni dominio ha la sua chiave (selettore `DKIM_SELECTOR`, default `mail`),
  creata in automatico da `mail-admin.sh domain-add`. OpenDKIM verifica anche le firme della posta in arrivo.
- Certificato Let's Encrypt per `MAIL_HOSTNAME` (con `MAIL_SSL="yes"`); se non è ottenibile usa quello autofirmato e si può rilanciare.
- **Protocolli per dominio e per casella**: ogni dominio ha i suoi protocolli attivi (`imap`, `pop3`, `smtp` = invio
  con utente e password) e ogni casella può escluderne alcuni. Il controllo è fatto al login da Dovecot, quindi vale
  per i client di posta e per l'invio. La ricezione è sempre attiva (per non ricevere si disattiva la casella).
- **Risponditore automatico** con Sieve (`dovecot-sieve`): per ogni casella uno o più periodi con data e ora di inizio
  e fine (non sovrapposti), in cui rispondere solo alla prima email di ogni mittente o a tutte. Per ogni periodo una o
  più risposte in base al mittente: indirizzo esatto (`io@miaposta.it`), dominio con i sottodomini (`@miaposta.it`),
  dominio di primo livello (`*.it`) o tutti (`*`); vale la regola più precisa. Il risponditore si accende e si spegne
  da solo agli orari indicati e a ogni nuovo periodo l'elenco dei mittenti a cui ha già risposto riparte da zero.
  Non risponde a mailing list, messaggi automatici e avvisi di mancata consegna. Lo script Sieve della casella
  (`/var/vmail/<dominio>/<utente>/sieve/autoreply.sieve`) è scritto da `mail-admin.sh`: non va modificato a mano.
- **Avvisi di spazio**: ogni 10 minuti (timer `mail-quota-notify`) le caselle con una quota vengono controllate e,
  quando superano la soglia di casella quasi piena o di casella piena, ricevono un messaggio di avviso da
  `postmaster@<dominio>`. Le soglie sono per dominio, in % della quota (predefinite 80 e 95, 0 = nessun avviso).
  Ogni avviso parte una volta sola e riparte se lo spazio torna sotto la soglia e poi la supera di nuovo; l'avviso
  di casella piena viene consegnato anche se la casella ha già superato la quota.
- Per aggiornare un server già installato rilancia `03-mail-server.sh`: aggiunge le nuove colonne e tabelle del
  database, installa `dovecot-pop3d` e `dovecot-sieve` e riscrive la configurazione di Dovecot.

### Gestire la posta

```bash
sudo bash mail-admin.sh domain-add esempio.it
sudo bash mail-admin.sh user-add info@esempio.it          # chiede la password (vuota = generata)
sudo bash mail-admin.sh user-passwd info@esempio.it
sudo bash mail-admin.sh alias-add vendite@esempio.it info@esempio.it
sudo bash mail-admin.sh alias-add @esempio.it info@esempio.it   # catch-all
sudo bash mail-admin.sh domain-protocols esempio.it imap,smtp   # niente POP3 per il dominio
sudo bash mail-admin.sh user-protocols info@esempio.it smtp     # la casella non può inviare
sudo bash mail-admin.sh autoreply-list info@esempio.it          # periodi del risponditore
sudo bash mail-admin.sh user-list esempio.it
sudo bash mail-admin.sh user-quota info@esempio.it 2048      # quota 2 GB (0 = illimitata)
sudo bash mail-admin.sh quota esempio.it                     # spazio usato e quota
sudo bash mail-admin.sh domain-quota-alerts esempio.it 85 95 # soglie degli avvisi di spazio
sudo bash mail-admin.sh quota-notify --dry-run               # caselle che riceverebbero un avviso
sudo bash mail-admin.sh dns esempio.it                     # record DNS da creare
sudo bash mail-admin.sh dkim-check esempio.it              # verifica il DKIM pubblicato
sudo bash mail-admin.sh help                               # tutti i comandi
```

Nei client di posta il nome utente è l'indirizzo email completo.

### DNS necessari

`mail-admin.sh domain-add` (e in seguito `mail-admin.sh dns <dominio>`) stampa i record già compilati:

| Record | Nome | Valore |
|--------|------|--------|
| A      | `mail.esempio.it` | IP del server (una volta sola) |
| MX     | `esempio.it` | `10 mail.esempio.it` |
| TXT (SPF)   | `esempio.it` | `v=spf1 mx -all` |
| TXT (DKIM)  | `mail._domainkey.esempio.it` | `v=DKIM1; h=sha256; k=rsa; s=email; p=MIIB...` (stampato dallo script) |
| TXT (DMARC) | `_dmarc.esempio.it` | `v=DMARC1; p=none; adkim=r; aspf=r` |
| PTR    | IP del server | `mail.esempio.it` (si chiede al provider) |

La chiave DKIM a 2048 bit supera i 255 caratteri: la maggior parte dei pannelli DNS accetta il valore intero,
altri chiedono di dividerlo in più stringhe tra virgolette. Dopo la pubblicazione controlla con `mail-admin.sh dkim-check`.

Per DMARC conviene partire con `DMARC_POLICY="none"` (solo monitoraggio, meglio se con `DMARC_RUA` per ricevere i report)
e passare a `quarantine` o `reject` quando i report mostrano SPF e DKIM corretti.
Una prova completa si può fare inviando un messaggio a un servizio come mail-tester.com.

## Script 4: FTPS

- Pure-FTPd con autenticazione su MariaDB (database `ftpserver`, utente in sola lettura `ftpuser`); nessun accesso per gli utenti di sistema.
- Solo **FTP esplicito su TLS** sulla porta 21: con `FTP_TLS_LEVEL="3"` (default) sono cifrati sia il login sia i trasferimenti,
  con `2` solo il login. Le connessioni in chiaro vengono rifiutate.
- Modalità passiva sulle porte `FTP_PASSIVE_PORTS` (default 30000-30100), aperte nel firewall insieme alla 21.
  Se il server è dietro NAT imposta `FTP_PASSIVE_IP` con l'IP pubblico.
- Certificato Let's Encrypt per `FTP_HOSTNAME` (con `FTP_SSL="yes"`), rinnovato in automatico; altrimenti autofirmato.
- fail2ban protegge anche l'FTP.
- Due tipi di account:
  - **legati a un sito** creato con `add-site.sh`: scrivono con l'utente del dominio, quindi i file caricati sono
    subito serviti da Apache e PHP. Accesso a scelta: `full` (tutto il sito), `httpdocs`, `httpdocs-ro`
    (httpdocs in sola lettura), `httpdocs-logs` (httpdocs in lettura e modifica, logs in sola lettura),
    `logs` (solo logs, lettura e modifica), `logs-ro` (solo logs, sola lettura);
  - **liberi**, non legati a un sito: uno o più percorsi, ognuno in **sola lettura** (`--ro`) o in **lettura e
    modifica** (`--rw`). I percorsi devono stare dentro `FTP_FREE_ROOTS` (default `/srv/ftp` e `/home/web`);
    con `--create` le cartelle mancanti vengono create, ma solo dentro `FTP_DATA_ROOT` (`/srv/ftp`).
- Ogni account vede solo la sua cartella `FTP_ACCOUNTS_ROOT/<utente>` (default `/srv/ftp-accounts`), dove i
  percorsi permessi sono montati con `mount --bind` (in sola lettura quando richiesto, quindi la sola lettura vale
  anche per l'utente proprietario dei file). Il servizio `ftp-mounts` li ricrea a ogni avvio.
  Per gli account liberi i permessi sui file sono dati con le ACL (`setfacl`), tolte quando si toglie il percorso.
- I permessi si cambiano in qualsiasi momento (`user-access` per gli account di sito, `path-add`, `path-mode` e
  `path-del` per quelli liberi); le sessioni aperte vengono aggiornate o chiuse.
- **Scadenza** (data e ora, facoltativa): alla scadenza l'account non entra più e viene disattivato dal timer
  `ftp-expire` (ogni minuto), che chiude anche le sessioni aperte. `--delete-after` indica quando eliminarlo:
  `-1` mai (default), `0` subito, un numero = minuti dopo la scadenza. Con `user-expire` si cambia la scadenza o
  si riattiva un account scaduto. Eliminando un account i file restano sempre.
- **Disattivazione manuale** (`user-disable`, o il tasto Disattiva nel pannello): l'account non entra più, senza
  bisogno di una scadenza. Un account disattivato a mano non scade e non viene mai eliminato in automatico, finché
  non lo si riattiva con `user-enable`.
- Eliminando un sito con `site-ctl.sh delete` si eliminano i suoi account e si tolgono agli account liberi i
  percorsi dentro il sito.
- **SFTP con chiave pubblica** (`FTP_SFTP="yes"`): ogni account può avere una chiave dedicata e collegarsi con
  SFTP sulla porta SSH, chiuso nella stessa cartella e con gli stessi permessi dell'FTPS. Solo SFTP (niente shell,
  tunnel o inoltri), solo con la chiave: la password dell'account vale solo per l'FTPS. La chiave funziona solo
  finché l'account è attivo e non scaduto. Se SSH è limitato da `ADMIN_ALLOWED_IPS`, gli utenti SFTP devono
  collegarsi da quegli indirizzi.

```bash
sudo bash ftp-admin.sh user-add mario www.esempio.it                    # tutto il sito
sudo bash ftp-admin.sh user-add grafico www.esempio.it httpdocs-logs    # httpdocs + logs in lettura
sudo bash ftp-admin.sh user-access grafico httpdocs-ro                  # cambia i permessi
sudo bash ftp-admin.sh free-add ospite --ro /srv/ftp/listini --rw /srv/ftp/ospite --create \
     --expires "2027-01-31 18:00" --delete-after 1440                   # account libero con scadenza
sudo bash ftp-admin.sh temp-list mario                                  # account temporanei creati nel pannello da mario
sudo bash ftp-admin.sh path-mode ospite /srv/ftp/listini rw
sudo bash ftp-admin.sh user-expire ospite "2027-03-31 18:00"            # proroga o riattiva
sudo bash ftp-admin.sh user-key ospite < id_ed25519.pub                 # chiave SFTP
sudo bash ftp-admin.sh user-show ospite
sudo bash ftp-admin.sh user-list
sudo bash ftp-admin.sh help
```

**Aggiornamento da una versione precedente**: rilancia `04-ftp-server.sh`. Gli account esistenti vengono
convertiti (cartella del sito → `full`, solo httpdocs → `httpdocs`). Attenzione: gli account «solo httpdocs» ora
vedono una cartella `httpdocs` invece dei file direttamente nella radice, quindi va aggiornato il percorso remoto
nei client o negli script di pubblicazione.

Nel client (es. FileZilla): server `FTP_HOSTNAME`, porta 21, crittografia «Richiedi FTP esplicito su TLS».
Per SFTP: protocollo SFTP, porta SSH, utente dell'account e la sua chiave privata (`sftp -P 22 ospite@FTP_HOSTNAME`).

## Script 5: Docker

```bash
sudo bash 05-docker.sh
```

- Installa Docker Engine, Compose e Buildx dal repository ufficiale `download.docker.com`
  (rimuove prima, chiedendo conferma, i pacchetti Debian in conflitto come `docker.io`).
- Imposta in `/etc/docker/daemon.json` la rotazione dei log dei container (`DOCKER_LOG_MAX_SIZE`, `DOCKER_LOG_MAX_FILES`);
  le altre impostazioni già presenti nel file restano.
- **Porte solo locali.** Docker scrive regole proprie nel firewall e scavalca ufw: una porta pubblicata
  su tutti gli indirizzi sarebbe raggiungibile da Internet anche con il firewall attivo. Con
  `DOCKER_LOCAL_PORTS_ONLY="yes"` (default) le porte dei container vengono pubblicate solo su `127.0.0.1`
  e si rendono accessibili con un sito che inoltra alla porta (`add-site.sh --proxy`), anche con HTTPS.
  L'impostazione vale per le reti create dopo l'installazione: le app avviate prima vanno ricreate.
- `DOCKER_USERS` aggiunge utenti al gruppo `docker` (equivale a dare loro accesso root).

Ogni app Compose ha una cartella in `/opt/docker-apps/<app>/` con il suo `compose.yaml`;
i percorsi relativi (`./dati`) finiscono in quella cartella.

```bash
sudo bash docker-admin.sh app-add gitea compose.yaml   # crea l'app (controlla il file)
sudo bash docker-admin.sh app-up gitea                 # avvia o applica le modifiche
sudo bash add-site.sh esempio.it git --proxy 3000 --ssl  # pubblica la porta 3000 su https://git.esempio.it
sudo bash docker-admin.sh app-update gitea             # scarica le nuove immagini e ricrea i container
sudo bash docker-admin.sh app-edit gitea nuovo.yaml    # sostituisce il file (copia in compose.yaml.bak)
sudo bash docker-admin.sh app-logs gitea 100
sudo bash docker-admin.sh app-del gitea                # elimina i container; volumi e cartella restano
sudo bash docker-admin.sh app-del gitea --data         # elimina anche volumi e cartella
sudo bash docker-admin.sh ps                           # tutti i container
sudo bash docker-admin.sh stop nome-container
sudo bash docker-admin.sh help
```

**Console.** Nella pagina Docker del pannello (o con `docker-admin.sh cmd ...`) si possono lanciare comandi
docker, senza shell e con un limite di 60 secondi:

- ammessi: `ps`, `images`, `inspect`, `logs` (senza `-f`), `stats` (sempre `--no-stream`), `top`, `port`, `diff`,
  `version`, `info`, `start`, `stop`, `restart`, `pause`, `unpause`, `kill`, `rm`, `rmi`, `rename`, `pull`, `tag`,
  `exec` e i sottocomandi `container`, `image`, `network`, `volume`, `system df`;
- non ammessi, perché darebbero accesso root al server: `run`, `create`, `cp`, `compose`, `build`, `save`/`load`,
  `login` e le opzioni globali (`-H`, `--context`...). Per creare container si usano le app Compose, che sono
  controllate;
- `exec` funziona solo nei container non privilegiati che non montano cartelle del server fuori da
  `DOCKER_APPS_DIR` (es. `exec gitea-server-1 gitea admin user list`);
- ogni comando finisce nel registro operazioni del pannello.

```bash
sudo bash docker-admin.sh cmd ps -a
sudo bash docker-admin.sh cmd exec gitea-server-1 sh -c "ls -la /data"
```

**Template.** Dal pannello, *Docker*, scheda *Template*: file compose già pronti, da scegliere in «Nuova app» per riempire il
campo, che resta modificabile (si può sempre scrivere tutto a mano). Ogni template ha identificativo, versione, descrizione,
categoria e stato «superato». Una nuova versione rende superate le precedenti; eliminandone una, l'ultima rimasta torna in uso.
«Clona» crea un template con un altro identificativo, dalla versione 0. In «Nuova app» si vedono solo le versioni non superate.
I template stanno nel database del pannello, li gestiscono solo gli amministratori e modificarli non cambia le app già create.

Prima di salvare un file compose, `docker-admin.sh` lo controlla e rifiuta ciò che darebbe ai container
accesso al server: `privileged`, `cap_add`, `devices`, `security_opt` con `unconfined`, rete/pid/ipc `host`,
cartelle montate fuori dalla cartella dell'app (compreso `/var/run/docker.sock`), `env_file`/`extends`/`include`
e, con le porte solo locali, porte pubblicate su indirizzi diversi da `127.0.0.1`.
Da terminale `--no-check` salta il controllo; dal pannello il controllo è sempre attivo.

## Script 6: DNS

```bash
sudo bash 06-dns-server.sh
```

- **PowerDNS** autorevole con zone e record in MariaDB (database `powerdns`, utente `pdns`).
  Risponde solo per i domini che gestisce: non fa da DNS ricorsivo (le altre richieste ricevono REFUSED).
- In `DNS_NS` vanno i nameserver dei domini: il primo è questo server. I registrar ne chiedono almeno due,
  su macchine diverse: il secondo può essere un altro server o un servizio di DNS secondario.
  Gli IP dei secondari vanno in `DNS_SECONDARY_IPS`: possono copiare le zone (AXFR) e ricevono una notifica
  a ogni modifica. Per gli altri il trasferimento delle zone è bloccato.
- Apre la porta 53 (UDP e TCP) se ufw è attivo. Se systemd-resolved occupa la porta, ne disattiva solo il listener locale.

```bash
sudo bash dns-admin.sh zone-add esempio.it                    # SOA, NS e record per siti e posta
sudo bash dns-admin.sh zone-add altro.it --ip 203.0.113.5 --empty   # solo SOA e NS
sudo bash dns-admin.sh record-add esempio.it blog A 203.0.113.10
sudo bash dns-admin.sh record-add esempio.it shop CNAME www
sudo bash dns-admin.sh record-add esempio.it @ MX "20 mx2.altro.it"
sudo bash dns-admin.sh record-add esempio.it @ TXT "google-site-verification=..."
sudo bash dns-admin.sh record-list esempio.it                 # con l'id di ogni record
sudo bash dns-admin.sh record-edit esempio.it 42 203.0.113.11
sudo bash dns-admin.sh record-del esempio.it 42
sudo bash dns-admin.sh dnssec-on esempio.it                   # firma la zona e mostra il record DS
sudo bash dns-admin.sh zone-export esempio.it                 # zona in formato BIND
sudo bash dns-admin.sh help
```

- Tipi ammessi: A, AAAA, CNAME, MX, TXT, SRV, CAA e NS (per delegare un sottodominio).
  I nomi senza punti sono relativi alla zona (`www` = `www.esempio.it`); i TXT lunghi vengono divisi in automatico.
- Ogni modifica viene controllata (`pdnsutil check-zone`): se rende la zona non valida, per esempio un CNAME
  su un nome che ha già altri record, viene annullata. Il seriale del SOA aumenta da solo.
- **Record automatici.** Alla creazione della zona, e con `zone-sync`, vengono aggiunti i record mancanti per:
  siti e alias (A), posta (MX, SPF, DMARC, DKIM), `MAIL_HOSTNAME`, `FTP_HOSTNAME`, il nome del server e il
  nameserver dentro la zona (glue). I record già presenti non vengono toccati. Con `DNS_AUTO_RECORDS="yes"`
  lo fanno anche `add-site.sh` e `mail-admin.sh domain-add`, nelle zone già create qui.
  Eliminando un sito o un dominio di posta, i record restano: vanno tolti a mano.
- Presso il registrar imposta come nameserver i nomi di `DNS_NS`. Se sono dentro il dominio stesso
  (ns1.esempio.it per esempio.it), servono anche i record glue con i loro IP. Con DNSSEC attivo,
  inserisci anche il record DS mostrato da `dnssec-on`.

## Pannello web

Installato da `02-web-stack.sh` (con `INSTALL_PANEL="yes"`), oppure da solo con `sudo bash panel/install-panel.sh`.

- Indirizzo: `https://PANEL_IP:PANEL_PORT` (default porta 8085). `PANEL_IP` deve essere già configurato
  su un'interfaccia del server: lo script lo controlla all'inizio e si ferma se non lo trova.
- Accesso consentito solo da `PANEL_ALLOWED_IPS` (se vuoto: `ADMIN_ALLOWED_IPS`, altrimenti solo il server stesso),
  sia in Apache sia nel firewall. Nell'ultimo caso si apre con un tunnel SSH:
  `ssh -L 8085:PANEL_IP:8085 utente@server`, poi `https://localhost:8085`.
- Certificato autofirmato valido 10 anni: al primo accesso il browser chiede di accettarlo.
- Primo utente `PANEL_ADMIN_USER` con password in `/root/.server-setup-secrets`.
  Altri utenti si creano da *Sistema*, scheda *Utenti pannello*, o da riga di comando:
  `sudo -u panel php /opt/server-panel/bin/panel-user.php add|passwd|del|list <utente>`
  (`add <utente> --admin` crea un amministratore, `--group=NOME` lo mette in un gruppo; senza opzioni l'utente non ha diritti;
  con `--must-change`, anche in `passwd`, l'utente dovrà cambiare la password al prossimo accesso).

Funzioni:

| Sezione | Cosa si può fare |
|---------|------------------|
| Stato | sistema operativo, processore, pacchetti da aggiornare (con elenco e quelli di sicurezza in evidenza), data e ora del server; carico, memoria, disco; servizi con stato e pulsanti Avvia, Ferma, Riavvia e Ricarica (web server, SSH e pannello non si possono fermare da qui) |
| Siti web | elenco con filtri (dominio, sito, tipo, PHP, protocollo, stato, dimensione, backup), backup attivi ed esito dell'ultimo, spazio su disco (sito, log, totale) e dimensione dei database del sito (fuori dal totale), nuovo sito (controllo dei campi prima dell'invio, dati conservati in caso di errore, dominio scelto tra quelli già presenti o scritto a mano, radice in una sottocartella di httpdocs, utente FTP con accesso completo, porta tra quelle ammesse, tipo di sito: web, inoltro a una porta locale, reverse, balancer o failover, alias, HTTPS con Let's Encrypt o certificato autofirmato, database), cambio di tipo, versione PHP, radice e alias, server collegati con stato e prova, regole di rewrite, HTTPS (attiva, passa a Let's Encrypt, rinnova l'autofirmato, disattiva, scarica i certificati), credenziali del database principale (mostrate su richiesta), moduli PHP e Apache necessari con verifica dei mancanti, `.htaccess` attivabili per sito, creazione dell'utente FTP se manca, sospendi/riattiva, elimina, log |
| Database | database con filtri, dimensione, sito collegato, backup attivi ed esito dell'ultimo, nuovo database indipendente o del sito (con utente), utenti, accesso a più database, reti da cui collegarsi dall'esterno, password, elimina; link a phpMyAdmin |
| Docker | app Compose con filtri, backup attivi ed esito dell'ultimo (crea, modifica il file, avvia/ferma/riavvia, aggiorna immagini, log, elimina), template da cui partire per una nuova app, container con CPU e memoria, immagini, console per i comandi docker; «pubblica» crea un sito che inoltra alla porta dell'app |
| DNS | zone con record, DNSSEC, seriale, backup attivi ed esito dell'ultimo; nuova zona (anche dai domini di siti e posta che non ne hanno una); record (aggiungi, modifica, elimina), record automatici per siti e posta, controllo zona, DNSSEC con record DS, file di zona |
| FTP | elenco con filtri (utente, tipo, sito, accesso, scadenza, SFTP, stato); account per sito (6 tipi di accesso) e account liberi con più percorsi in sola lettura o lettura e modifica; scadenza con eliminazione automatica, riattivazione, permessi modificabili, chiave SFTP, password, attiva/disattiva anche dall'elenco (la disattivazione manuale non scade e non elimina), elimina; dati di connessione |
| Posta | domini con record DNS (DKIM incluso), protocolli attivi e soglie degli avvisi di casella quasi piena e piena, caselle con filtri (indirizzo, protocolli, occupato, quota, % della quota, stato) (crea, password, quota con spazio usato, attiva/disattiva, elimina), pagina della casella con protocolli esclusi e risponditore automatico (periodi, risposte per mittente), alias e catch-all |
| File | file dei siti (`httpdocs`, e `logs` in sola lettura) e delle app Docker: navigazione, colonne ordinabili, filtri, apertura e modifica dei file di testo, download (più elementi o cartelle in zip), decompressione degli archivi, caricamento anche di più file con estrazione degli zip, spostamento, rinomina, nuova cartella, eliminazione |
| Backups | registro delle esecuzioni con filtri, backup impostati, destinazioni (cartella locale, FTP, FTPS); i backup si creano anche dalla scheda di ogni sito, database, app Docker e zona. Vedi «Backup» |
| Schedulazione | script PHP dei siti e script generali (comandi o indirizzi web) a orari fissi, con filtri, «Esegui ora», interruzione, attiva/disattiva; registro delle esecuzioni con output; gli script di un sito si gestiscono anche dalla sua scheda. Vedi «Schedulazione» |
| Sistema | quattro schede. **Aggiornamenti**: aggiornamento del pannello dalla cartella di origine o da un file zip caricato (con riepilogo, copia di sicurezza e rilancio degli script cambiati) (rilancia `panel/install-panel.sh`, con avanzamento a schermo). **Dashboard**: database di sistema con dimensione e tabelle; moduli PHP/Apache mancanti di tutti i siti, con i siti che li richiedono, attivazione dei moduli presenti e installazione dei pacchetti (`phpX.Y-...`, `libapache2-mod-...`). **Apache**: elenco dei moduli da attivare o disattivare, porte ammesse per i siti, parametri PHP per versione. **Utenti pannello**: utenti, gruppi e autorizzazioni, scheda di ogni utente con app di autenticazione, codici di recupero e IP senza codice, registro delle ultime operazioni |

Come è fatto:

- PHP semplice senza framework; unica libreria esterna CodeMirror 5 (licenza MIT) per l'editor dei file, inclusa nel pannello, in `/opt/server-panel`; utenti e registro in SQLite (`/var/lib/server-panel`).
- Gira con l'utente `panel` in un proprio servizio PHP-FPM (`server-panel`), separato da quello dei siti.
- Non ha privilegi propri: ogni modifica passa da `/usr/local/sbin/server-panel-helper`, l'unico comando che
  l'utente `panel` può eseguire con sudo. L'helper controlla azione e argomenti e chiama gli stessi script
  (`add-site.sh`, `site-ctl.sh`, `db-admin.sh`, `mail-admin.sh`, `ftp-admin.sh`, `docker-admin.sh`, `dns-admin.sh`, `file-admin.sh`, `backup-admin.sh`, `schedule-admin.sh`) dalla copia in `/opt/server-setup`.
  Se modifichi `config/server.conf`, rilancia `panel/install-panel.sh` per aggiornare quella copia.
- La sezione FTP compare solo se `04-ftp-server.sh` è stato eseguito (lo script aggiorna anche il pannello),
  la sezione Posta solo dopo `03-mail-server.sh`, la sezione Docker solo dopo `05-docker.sh`,
  la sezione DNS solo dopo `06-dns-server.sh`.
- I pulsanti dei servizi agiscono solo sui servizi dell'elenco. Prima di riavviare Apache, SSH, Postfix e Dovecot
  la configurazione viene controllata: se contiene errori il servizio non viene toccato. Apache e il pannello
  vengono riavviati due secondi dopo la risposta, così la pagina non si interrompe.
- Login con blocco dopo 5 tentativi falliti in 15 minuti, sessione che scade dopo 30 minuti di inattività,
  protezione CSRF su tutti i moduli.

### File manager

La voce *File* (o il collegamento «File» nella scheda di un sito, di un'app o di un account FTP; nella scheda dell'app
anche «Apri nel file manager» accanto al percorso della cartella) mostra solo la cartella dell'elemento scelto:

| Elemento | Cartella | Operazioni |
|----------|----------|------------|
| sito | `httpdocs` | tutte |
| log del sito | `logs` | consultazione e download |
| app Docker | `/opt/docker-apps/<app>` | tutte, tranne che su `compose.yaml`, che si modifica dalla pagina dell'app |
| percorso FTP | cartella assegnata a uno o più account FTP liberi | tutte |

I percorsi FTP compaiono una sola volta anche se usati da più account, con l'elenco degli account. Quando il percorso è la
cartella di un sito, dei suoi log o di un'app, si apre quell'elemento con le sue regole. Non si aprono i percorsi che
contengono siti interi, app o parti riservate (es. `/home/web`): lì dentro ci sono anche le credenziali dei database. Gli
account FTP legati a un sito usano le cartelle del sito, già in elenco.

- **Isolamento.** Ogni operazione gira con `bubblewrap` in un ambiente in cui, oltre ai programmi di sistema in sola
  lettura, esiste solo quella cartella. Un collegamento simbolico verso il resto del server non porta da nessuna parte.
  Nei siti si lavora come utente del sito, nei log in sola lettura.
- **Download.** Con «Scarica», dopo aver selezionato gli elementi. Un file singolo arriva così com'è; più elementi o una cartella in uno zip creato al momento.
- **Caricamento.** A blocchi da 16 MB, con avanzamento. Se un file esiste già si sceglie tra saltarlo e sovrascriverlo.
  Con «Estrai gli zip» il contenuto finisce nella cartella aperta. Sono rifiutati gli zip con percorsi che escono dalla
  cartella, collegamenti, password o dimensioni oltre i limiti; se lo zip è danneggiato non viene estratto nulla.
- **Permessi.** File nuovi nei siti: 640 (cartelle 2750), gruppo `www-data`. Nelle app: 644 (cartelle 755) con il
  proprietario della cartella che li contiene. Nei percorsi FTP: 640 (cartelle 750), come i file caricati via FTP; gli
  account mantengono l'accesso che hanno sul percorso. Un file sovrascritto mantiene i permessi che aveva.
- **Decompressione.** Con un archivio selezionato, «Decomprimi» lo estrae nella directory corrente o in una sua sottodirectory,
  creata se non esiste. Tipi gestiti: zip, tar, tar.gz/tgz, tar.bz2/tbz2, tar.xz/txz, tar.zst/tzst e i singoli file gz, bz2, xz, zst.
  Valgono i controlli e i limiti degli zip caricati; l'archivio resta dov'è.
- **File di testo.** Un clic sul nome, o «Apri» con il file selezionato, lo mostra in un riquadro della pagina, con la sintassi colorata in base al nome (PHP,
  HTML, CSS, JavaScript, JSON, YAML, SQL, shell, Python, Apache, Nginx, ini e altri). «Salva» salva e chiude, Ctrl+S salva
  senza chiudere, «Disancora» sposta il riquadro in una nuova scheda del browser con le modifiche non ancora salvate. Restano
  uguali permessi, proprietario, codifica (UTF-8 o ISO-8859-1) e fine riga. Se nel frattempo il file è cambiato sul server,
  il pannello chiede prima di sovrascriverlo. Log e `compose.yaml` si aprono in sola lettura; i file binari non si aprono, ma il messaggio
  contiene il collegamento per scaricarli.
- **Dimensione delle cartelle.** Viene calcolata appena aperta la pagina (somma dei file contenuti), insieme al totale della cartella
  corrente; ordinamento e filtro ne tengono conto. Dopo 15 secondi, per le cartelle non ancora calcolate compare «Calcola», che
  lavora su una sola cartella per 50 secondi al massimo.
- **Eliminazione** definitiva, dopo un riepilogo con numero di file e dimensione: non c'è un cestino.
- Limiti in `config/server.conf` (`FILES_MAX_UPLOAD_MB`, `FILES_MAX_ZIP_MB`, `FILES_MAX_EXTRACT_MB`,
  `FILES_MAX_EXTRACT_FILES`, `FILES_MAX_EDIT_MB`); se mancano valgono 1024, 2048, 2048, 50000 e 2. Dopo una modifica rilancia `panel/install-panel.sh`.
- Download e modifiche finiscono nel registro del pannello. I resti dei caricamenti interrotti vengono eliminati ogni
  giorno (`server-panel-files-cleanup.timer`).
- Di una cartella si mostrano al massimo 5.000 elementi; oltre compare una ricerca per nome su tutta la cartella.

Da terminale: `sudo bash file-admin.sh help`.

### Autenticazione a due fattori

Dopo la password il pannello chiede il codice di 6 cifre di un'app (Google Authenticator, Microsoft Authenticator o
altre app TOTP). È obbligatoria per tutti gli utenti e riguarda solo il pannello, non SSH, Webmin o phpMyAdmin.

- **Primo accesso**: chi non ha un'app associata la associa subito dopo la password, inquadrando un codice QR. Alla fine
  riceve 10 codici di recupero, mostrati una volta sola: ognuno vale un accesso senza telefono.
- **Scheda dell'utente** (*Sistema > Utenti pannello*, clic sul nome): associa o sostituisci l'app, nuovi codici di recupero, azzera
  l'associazione, IP senza codice, password. **Conferma con il proprio codice** (senza password) quando si agisce su un
  amministratore, si nomina o si toglie un amministratore, o si modifica il proprio utente. Un amministratore non deve
  confermare per creare, modificare o eliminare gli altri utenti e i gruppi. Chi non ha ancora un'app conferma con la password.
- **Cambio password al prossimo accesso**: opzione nella creazione e nella scheda dell'utente. Dopo l'accesso si apre solo la pagina
  per scegliere una password diversa; poi l'opzione si toglie da sola. L'elenco utenti mostra data e ora (UTC) dell'ultimo cambio:
  «-» se è precedente alla 0.14.0.
- **IP senza codice**: da quegli indirizzi basta la password. Indica indirizzi fissi e il più possibile singoli. Chi entra
  da lì senza un'app può rimandare l'associazione con «Più tardi». Gli indirizzi del server stesso non valgono mai.
- Dopo 5 codici errati in 15 minuti l'utente resta bloccato fino allo scadere dei 15 minuti.
- Cambio password, azzeramento ed eliminazione chiudono le sessioni aperte di quell'utente.
- L'ora del server deve essere giusta: `install-panel.sh` controlla la sincronizzazione e, se manca, installa
  `systemd-timesyncd`.

Telefono perso: usa un codice di recupero, oppure fai azzerare l'associazione da un amministratore o dalla console:

```bash
sudo bash /opt/server-setup/panel-admin.sh mfa-status                       # stato di tutti gli utenti
sudo bash /opt/server-setup/panel-admin.sh mfa-reset mario                  # toglie app e codici di recupero
sudo bash /opt/server-setup/panel-admin.sh mfa-reset mario --clear-ips      # toglie anche gli IP senza codice
```

In emergenza, `PANEL_MFA="no"` in `config/server.conf` e `sudo bash panel/install-panel.sh` la spengono per tutti.

Le chiavi delle app sono cifrate nel database con `/etc/server-setup/panel-mfa.key`. Se ripristini il database su un altro
server serve anche quel file, altrimenti ogni utente va azzerato e deve riassociare l'app.

### Utenti con diritti limitati

Ogni utente ha i diritti dei gruppi di cui fa parte più quelli assegnati direttamente a lui. I diritti si sommano e
valgono da subito, anche per chi è già collegato. Si gestiscono da *Sistema > Utenti pannello*; il codice serve solo per gli
amministratori.

| Autorizzazione | Che cosa permette |
|----------------|-------------------|
| Gestire i servizi | i pulsanti dei servizi nella pagina Stato |
| Creare account FTP temporanei | pagina *FTP temporanei*: account con la sola cartella `/srv/ftp/temporanei/<nome account>` (creata se manca), scadenza obbligatoria entro 7 giorni (`FTP_TEMP_MAX_DAYS` in `config/server.conf`), prorogabile di altri 7 una volta sola e solo da 2 giorni prima a 3 giorni dopo la scadenza (più tardi lo riattiva solo un amministratore, con una nuova scadenza), eliminazione 5 giorni dopo la scadenza; i file restano. Ognuno vede solo gli account creati da lui: può prorogarli, cambiarne la password ed eliminarli |
| Gestire i risponditori | pagina *Risponditori*: periodi e testi delle risposte automatiche di tutte le caselle |
| Vedere tutte le pagine | sola lettura di tutte le sezioni, tranne *Utenti pannello*. Non mostra credenziali dei database, certificati, file compose, contenuto dei file, comandi pianificati e il loro output |

- Il gruppo **Amministratori** può fare tutto: non si modifica né si elimina, e deve restare almeno un amministratore.
  Con l'aggiornamento alla 0.12.0 gli utenti esistenti ne fanno parte. Il gruppo **Sola lettura** è già pronto.
- Ogni utente ha il proprio **profilo** (il nome in alto a destra): password, app di autenticazione, codici di recupero e diritti.
  Gli IP senza codice li imposta un amministratore.
- *FTP temporanei* e *Risponditori* compaiono solo a chi non ha già la sezione completa: gli amministratori usano *FTP* e *Posta*;
  chi vede tutte le pagine trova il risponditore nella pagina della casella.
- La cartella di un account temporaneo eliminato resta: un nuovo account con lo stesso nome ne vede i file.
- Nella sezione *FTP* gli amministratori vedono chi ha creato ogni account (dalla 0.14.0, anche come filtro) e possono cambiarne la password. Nella scheda di un account temporaneo vedono anche se la scadenza è già stata prorogata (dalla 0.15.1).
- Le pagine non permesse non compaiono nel menu; se richieste a mano mostrano «Non hai l'autorizzazione» e finiscono nel registro.
- I diritti valgono solo nel pannello: non dare agli utenti limitati le credenziali di SSH, Webmin o phpMyAdmin.
- Se nessun amministratore riesce più a entrare: `sudo bash panel-admin.sh make-admin <utente>`. `panel-admin.sh users` elenca i diritti.
- **Non tornare a una versione precedente alla 0.12.0 con utenti limitati**: quelle versioni non conoscono i diritti e li
  tratterebbero da amministratori. L'aggiornamento dal pannello lo impedisce; `install-panel.sh` lanciato a mano da una
  vecchia cartella no: elimina prima quegli utenti.

### Versione

La versione del pannello è nel file `panel/VERSION` ed è mostrata nella barra del menu accanto al nome.
Convenzione: ogni modifica aumenta la versione di 0.1 (0.4.0 → 0.5.0 → 0.6.0...), salvo indicazioni diverse.

### Aggiungere una funzione

Ogni sezione è una cartella in `panel/modules/` con un file `module.php` che restituisce un array:

```php
return [
    'id' => 'backup', 'title' => 'Backup', 'path' => '/backup', 'order' => 40,
    'enabled' => fn() => true,                 // facoltativo: nasconde il modulo se false
    'access' => ['GET /backup' => 'backup.view', 'POST /backup/run' => 'backup.manage'],
    'routes' => [
        'GET /backup'      => function () { page('Backup', '<p>...</p>'); },
        'POST /backup/run' => function () { run_action('Backup', ['backup-run']); redirect('/backup'); },
    ],
];
```

`access` dice quale autorizzazione serve per ogni pagina e azione: ciò che manca è riservato agli amministratori. I nomi che
finiscono con `.view` sono compresi in «Vedere tutte le pagine». Per poter assegnare un'altra autorizzazione (es. `backup.manage`)
aggiungi una riga a `PERMS` in `panel/app/perms.php`: la casella compare da sola in gruppi e utenti. I pulsanti di `button_form()`
si nascondono da soli a chi non può usarli; un modulo scritto a mano va racchiuso in `only('/backup/run', '<form ...')`.

Il menu si aggiorna da solo. Se il modulo deve eseguire comandi come root, aggiungi la nuova azione
in `panel/server-panel-helper`, controllandone gli argomenti, e rilancia `panel/install-panel.sh`.

## Backup

Dal pannello, nella scheda di un sito, database, app Docker o zona DNS (riquadro «Backup»), oppure dalla pagina *Backups*.
Ogni elemento può avere più backup, ognuno con orario, destinazione e formato propri. Solo gli amministratori li gestiscono.

| Elemento | Cosa si copia |
|----------|---------------|
| Sito | la cartella `httpdocs` e le impostazioni del sito (cartella `configurazione`); a scelta i log. Il database del sito ha un backup a parte |
| Database | tabelle, viste, procedure, trigger ed eventi, senza fermare nulla. Utenti e password MariaDB non sono compresi |
| App Docker | la cartella dell'app e i volumi con nome; l'app viene fermata durante la copia e riparte prima dell'invio. Entrambe le cose si possono togliere |
| Zona DNS | il file della zona in formato BIND; a scelta le chiavi DNSSEC |

Non sono compresi posta, certificati e configurazione del server.

- **Periodicità**: manuale, ogni X ore (da 1 a 168) o ogni giorno a un'ora, secondo l'ora del server. I backup si eseguono uno alla volta.
  Se il server era spento all'orario previsto, il backup parte una volta sola alla riaccensione.
- **Formato**: archivio `.tar.gz` (`.sql.gz` per i database) con data e ora nel nome, oppure file singoli in una sottocartella con data e ora.
  Via FTP i file singoli perdono proprietario e permessi, non comprendono i collegamenti simbolici e sono lenti se numerosi: meglio l'archivio.
- **Copie da conservare**: 7 se non cambi il valore, 0 = tutte. Le più vecchie si eliminano solo dopo un backup riuscito, e solo tra quelle
  del registro: altri file nella stessa cartella non vengono toccati.
- **Destinazioni locali**: `/var/backups/pannello` e le cartelle elencate in `BACKUP_LOCAL_ROOTS` (`config/server.conf`), per esempio un secondo
  disco. Se quel disco non è montato il backup fallisce invece di riempire il disco principale. Dopo aver cambiato `server.conf` aggiorna il pannello.
- **Destinazioni FTPS**: un certificato autofirmato va accettato una volta, confrontando l'impronta SHA-1; se poi cambia i backup si fermano.
  Con «FTP senza cifratura» password e dati viaggiano in chiaro.
- Per l'invio via FTP la copia si prepara prima in `/var/lib/server-backup`: serve lo spazio libero per una copia.
- `BACKUP_MIN_FREE_MB` (1024) è lo spazio da lasciare sempre libero, `BACKUP_MAX_HOURS` (6) la durata massima di un backup.
- Una copia sullo stesso disco non protegge dal guasto del disco: per i dati importanti usa anche una destinazione esterna.
- Se un backup attivo non riesce, l'avviso compare in *Stato* e in *Backups*. Non vengono inviate email.
- Durante un backup non si può aggiornare il pannello, e durante un aggiornamento i backup aspettano.

Impostazioni e registro sono in `/var/lib/server-backup` (solo root), comprese le password delle destinazioni, che servono in chiaro per
collegarsi. Il servizio è `server-backup`, avviato ogni minuto dal suo timer. Da riga di comando: `sudo /opt/server-setup/backup-admin.sh`.

### Ripristinare una copia

Il ripristino si fa a mano, come root. Il percorso della copia è in *Backups* → «Dettagli»; se è su un server FTP scaricala prima sul server.
Prova su un elemento nuovo, o tieni da parte i dati attuali, prima di sostituirli.

**Sito** (la cartella è in *Siti web* → scheda del sito, riga «Cartella»):

```bash
cd /home/web/esempio.it/www
mv httpdocs httpdocs.vecchia
tar -xzpf /percorso/sito_www.esempio.it_DATA.tar.gz httpdocs
```

Il sito deve già esistere sul server; se lo hai ricreato, o se la copia è in file singoli arrivati via FTP, sistema il proprietario con l'utente
indicato nella scheda: `chown -R UTENTE:UTENTE httpdocs`. Controlla poi il sito ed elimina `httpdocs.vecchia`.

**Database** (sostituisce le tabelle con lo stesso nome; per provarla usa un database nuovo creato dal pannello):

```bash
zcat /percorso/database_nome_DATA.sql.gz | mariadb nome
```

**App Docker**: l'archivio contiene la cartella dell'app e `volumes/<volume>` per ogni volume con nome.

```bash
mkdir /root/ripristino && cd /root/ripristino
tar -xzpf /percorso/docker_app_DATA.tar.gz --numeric-owner
bash /opt/server-setup/docker-admin.sh app-stop app        # solo se l'app esiste ancora
mkdir -p /opt/docker-apps/app && cp -a app/. /opt/docker-apps/app/
# per ogni volume (se non esiste più, prima crealo con le etichette di Compose):
docker volume create app_dati --label com.docker.compose.project=app --label com.docker.compose.volume=dati
V=$(docker volume inspect -f '{{.Mountpoint}}' app_dati)
find "$V" -mindepth 1 -delete && cp -a volumes/app_dati/. "$V"/
bash /opt/server-setup/docker-admin.sh app-up app
```

**Zona DNS** (la zona non deve esistere: se c'è, eliminala dal pannello):

```bash
tar -xzf /percorso/dns_esempio.it_DATA.tar.gz
pdnsutil load-zone esempio.it esempio.it.zone
```

Con le chiavi DNSSEC nella copia, esegui anche i comandi scritti in `chiavi-dnssec/LEGGIMI.txt`, dalla cartella `chiavi-dnssec`: il record DS
resta quello di prima. Senza chiavi, riattiva DNSSEC dal pannello e comunica il nuovo record DS al registrar.

## Schedulazione

Esegue script a orari fissi, dalla pagina *Schedulazione* o, per un sito, dalla sua scheda (riquadro «Script pianificati»).
Solo gli amministratori creano, modificano ed eseguono; chi ha la sola lettura vede elenco e registro, senza comandi né output.

| | Script di un sito | Script generale |
|---|---|---|
| Che cosa | un file PHP dentro `httpdocs`, con eventuali argomenti | comandi bash, anche su più righe (quindi qualsiasi file già sul server), oppure un indirizzo web da chiamare |
| Utente | quello del sito (`w_<dominio>`), lo stesso del PHP del sito | `server-tasks`, senza privilegi; `root` solo se scelto |
| Cartella di lavoro | quella del file | `/var/lib/server-tasks` (`/root` per root) |

- **Quando**: ogni X minuti (divisori di 60), ogni X ore, ogni giorno, in alcuni giorni della settimana, un giorno del mese (nei mesi più
  corti l'ultimo), oppure solo a mano con «Esegui ora». Vale l'ora del server. Se era spento, lo script parte una volta sola alla riaccensione.
- **Script dei siti**: versione, estensioni e parametri di PHP sono quelli del sito, compresi i limiti alle cartelle (`open_basedir`) e le
  funzioni disattivate (`exec`, `proc_open`...). Cambiando la versione PHP del sito cambia anche quella degli script. I programmi che ne lanciano
  altri, come `artisan schedule:run` di Laravel con comandi in processi separati, possono quindi non funzionare.
- Un file in `httpdocs` si può aprire anche dal browser. Se non deve succedere, comincialo con `if (PHP_SAPI !== 'cli') exit;`.
- **Durata massima**: 60 minuti se non la cambi, fino a 1440. Alla scadenza lo script viene fermato con tutti i processi che ha avviato.
  Anche quelli lasciati in background si chiudono alla fine dello script.
- Script diversi possono girare insieme; lo stesso script no: finché è in corso i suoi orari vengono saltati, e il registro dice quanti.
- **Esito**: riuscito se lo script termina con codice 0; un indirizzo web se risponde senza errori HTTP. Il registro conserva l'output (i
  primi e gli ultimi 32 KB), per le ultime 200 esecuzioni di ogni pianificazione e per 90 giorni. Se l'ultima esecuzione di una
  pianificazione attiva non è riuscita, l'avviso compare in *Stato*. Non vengono inviate email.
- Gli script di un sito sospeso non partono. Eliminando il sito si eliminano anche le sue pianificazioni.
- Uno script eseguito come `root` ha il controllo del server: se richiama un file, solo root deve poterlo modificare.

Impostazioni e registro sono in `/var/lib/server-schedule` (solo root). Il servizio è `server-schedule`, avviato ogni minuto dal suo timer; ogni
esecuzione ha un servizio proprio, `server-sched-<id>`. Da riga di comando: `sudo /opt/server-setup/schedule-admin.sh`.

## Non ancora incluso

- Ripristino dei backup dal pannello, backup di posta, certificati e configurazione del server

- Antispam / antivirus (es. Rspamd, ClamAV)
- Webmail (es. Roundcube)
