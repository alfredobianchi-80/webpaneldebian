<p align="center">
  <img src="Documentazione/immagini/banner.svg" alt="Server Panel: da una Debian appena installata a un server completo, gestito dal browser" width="100%">
</p>

Script Bash che configurano un server **Debian 12 o 13** e un **pannello web** in italiano per gestirlo: siti, proxy, database,
posta, FTP, Docker, DNS, script pianificati e backup. Si installano solo i servizi che servono. Il pannello usa gli
stessi script disponibili da terminale.

**[Installazione](#installazione)** ·
**[Il pannello](#il-pannello)** ·
**[Schedulazione](#schedulazione)** ·
**[Backup](#backup)** ·
**[Servizi](#servizi)** ·
**[Come funziona](#come-funziona)** ·
**[Sicurezza](#sicurezza)** ·
**[Documentazione](#documentazione)**

![Pagina Stato del pannello: sistema operativo, pacchetti da aggiornare, carico, memoria, disco ed elenco dei servizi con i pulsanti per gestirli](Documentazione/immagini/stato.png)

## Installazione

Serve una Debian 12 o 13 appena installata, con accesso root. Copia il repository in una cartella di root, per esempio
`/root/webpaneldebian`, e avvia l'installazione guidata:

```bash
sudo -i
apt update && apt install -y git
git clone https://github.com/alfredobianchi-80/webpaneldebian.git /root/webpaneldebian
cd /root/webpaneldebian/source
bash install.sh
```

`install.sh` chiede quali servizi installare e le impostazioni necessarie, mostra un riepilogo e parte solo dopo la conferma.

```mermaid
flowchart LR
    A["Scegli<br>i servizi"] --> B["Rispondi<br>alle domande"] --> C["Controlla<br>il riepilogo"] --> D["Installazione<br>script 01-06"] --> E["Apri<br>il pannello"]
```

Al termine il pannello risponde su `https://PANEL_IP:8085`, solo dagli indirizzi ammessi; se non ne hai indicati, si apre con un
[tunnel SSH](source/README.md#pannello-web). La password del primo utente è in
`/root/.server-setup-secrets`.

> [!IMPORTANT]
> Prima di chiudere la sessione SSH, apri un secondo terminale e verifica di riuscire a entrare.

Se uno script si interrompe, o per aggiungere un servizio in seguito, basta rilanciare `install.sh`: ripropone le risposte già date.
Per configurare tutto a mano vedi [Preparazione a mano](source/README.md#preparazione-a-mano).

## Il pannello

| Siti web | Database |
|:---:|:---:|
| [![Elenco dei siti con tipo, destinazione, protocollo, spazio, ultimo backup e stato](Documentazione/immagini/siti.png)](Documentazione/immagini/siti.png) | [![Elenco dei database e modulo per crearne uno](Documentazione/immagini/database.png)](Documentazione/immagini/database.png) |
| Siti PHP, statici, inoltrati a un'app o ad altri server (reverse, balancer, failover), con HTTPS | Database dei siti o indipendenti, con accesso remoto |
| **Posta** | **FTP** |
| [![Caselle di un dominio con quota e spazio usato](Documentazione/immagini/posta.png)](Documentazione/immagini/posta.png) | [![Account FTP con tipo, accesso e scadenza](Documentazione/immagini/ftp.png)](Documentazione/immagini/ftp.png) |
| Caselle, alias, quote e risponditore automatico | Account per sito o liberi, anche con scadenza |
| **Docker** | **DNS** |
| [![App Docker Compose con stato e porte](Documentazione/immagini/docker.png)](Documentazione/immagini/docker.png) | [![Record di una zona DNS](Documentazione/immagini/dns.png)](Documentazione/immagini/dns.png) |
| App Compose, container, log e console | Zone, record e DNSSEC |
| **Template Docker** | **Sistema** |
| [![Elenco dei template con versione, categoria e stato](Documentazione/immagini/docker-template.png)](Documentazione/immagini/docker-template.png) | [![Scheda Apache di Sistema con i moduli da attivare o disattivare](Documentazione/immagini/sistema.png)](Documentazione/immagini/sistema.png) |
| File compose pronti da cui creare un'app, con versioni e categorie | Moduli Apache, parametri PHP, aggiornamenti e utenti del pannello |
| **File** | **Editor** |
| [![File manager aperto sulla cartella di un sito](Documentazione/immagini/file.png)](Documentazione/immagini/file.png) | [![File PHP aperto nell'editor con la sintassi colorata](Documentazione/immagini/editor.png)](Documentazione/immagini/editor.png) |
| File di siti, app Docker e percorsi FTP: carica, scarica, sposta, decomprimi | Modifica dei file di testo dal browser, con sintassi colorata |
| **Proxy** | **Porte dei siti** |
| [![Server collegati a un sito Balancer, con peso, stato e regole di rewrite](Documentazione/immagini/proxy.png)](Documentazione/immagini/proxy.png) | [![Porte ammesse per i siti oltre a 80 e 443, aperte o chiuse](Documentazione/immagini/porte.png)](Documentazione/immagini/porte.png) |
| Server collegati con stato e prova di collegamento, regole di rewrite e reindirizzamento | Porte ammesse oltre a 80 e 443, aperte solo quando un sito le usa |

La scheda di ogni sito riunisce versione PHP, HTTPS, moduli necessari, `.htaccess`, account FTP, database, log, backup e script pianificati.
Gli elenchi di siti, database, app Docker e zone DNS mostrano anche l'esito dell'ultimo backup e si possono filtrare.

La pagina Stato segnala i pacchetti Debian da aggiornare, con quelli di sicurezza in evidenza. Gli utenti del pannello hanno gruppi
e autorizzazioni. Il pannello si aggiorna da un file zip, dopo aver confrontato la versione nuova con quella installata.

*Le schermate mostrano dati di esempio.*

### Tipi di sito

| Tipo | A che cosa serve |
|------|------------------|
| Sito WEB | un normale sito, con file e PHP su questo server |
| Inoltro Porta | un'app di questo server, per esempio Docker |
| Proxy: reverse | inoltra a un server interno |
| Proxy: Balancer | divide il traffico tra più server, ognuno con il suo peso |
| Proxy: FailOver | usa il primo server raggiungibile e torna da solo al principale quando riparte |

Balancer e FailOver controllano periodicamente i server collegati; per tutti i proxy si può indicare una pagina di controllo.
Con le regole si riscrivono i percorsi o si reindirizzano i visitatori. Opzioni ed esempi sono in [Tipi di sito e proxy](source/README.md#tipi-di-sito-e-proxy).

## Schedulazione

Si eseguono script a orari fissi, dalla pagina *Schedulazione* o, per un sito, dalla sua scheda.

![Script pianificati di siti e generali, con orario, ultimo esito e stato](Documentazione/immagini/schedulazione.png)

- **Script di un sito**: un file PHP, eseguito con lo stesso utente, la stessa versione di PHP e gli stessi limiti del sito.
- **Script generali**: comandi bash oppure un indirizzo web da chiamare. I comandi girano con un utente senza privilegi; come `root`
  solo se lo scegli.
- **Quando**: ogni X minuti od ore, ogni giorno, in alcuni giorni della settimana, una volta al mese oppure a mano con «Esegui ora».
- **Esito**: registro con durata e output. Se uno script non riesce, l'avviso compare in cima alla pagina Stato.

Ogni script ha una durata massima, oltre la quale viene fermato. Tutti i dettagli sono in
[Schedulazione](source/README.md#schedulazione).

## Backup

Si fanno copie di siti, database, app Docker (volumi compresi) e zone DNS. Ogni elemento può avere più backup, ognuno con
orario, destinazione e numero di copie da conservare.

![Backup impostati, con pianificazione, ultimo esito e destinazione](Documentazione/immagini/backup.png)

- **Quando**: ogni giorno a un'ora, ogni X ore oppure a mano con «Esegui ora».
- **Dove**: cartella locale, per esempio su un secondo disco, oppure server FTPS o FTP.
- **Come**: archivio compresso o file singoli; le copie più vecchie si eliminano da sole, solo dopo un backup riuscito.
- **Esito**: registro con durata, dimensione e messaggi; se un backup non riesce, l'avviso compare in cima alla pagina Stato.

Posta, certificati e configurazione del server non sono compresi. Il ripristino si fa da terminale, seguendo
[i passi per ogni tipo di elemento](source/README.md#ripristinare-una-copia).

## Servizi

| Script | Che cosa installa | Porte aperte nel firewall |
|--------|-------------------|---------------------------|
| [`01-ssh-webmin.sh`](source/01-ssh-webmin.sh) | SSH, firewall ufw, fail2ban, aggiornamenti automatici, Webmin | 22, 10000 |
| [`02-web-stack.sh`](source/02-web-stack.sh) | Apache, PHP-FPM in più versioni, MariaDB, phpMyAdmin, pannello | 80, 443, 8085 (solo IP ammessi) |
| [`03-mail-server.sh`](source/03-mail-server.sh) | Postfix, Dovecot, firma DKIM, quote, risponditore | 25, 465, 587, 143, 993, 110, 995 |
| [`04-ftp-server.sh`](source/04-ftp-server.sh) | Pure-FTPd solo cifrato (FTPS), SFTP con chiave | 21, 30000-30100 |
| [`05-docker.sh`](source/05-docker.sh) | Docker Engine e Compose | nessuna: le app si pubblicano con un sito |
| [`06-dns-server.sh`](source/06-dns-server.sh) | PowerDNS autorevole | 53 (TCP e UDP) |

Sono le porte predefinite: SSH, Webmin, pannello e porte passive FTP si cambiano nella configurazione. La 3306 di MariaDB resta
chiusa, a meno di attivare l'accesso remoto per singole reti.

Un sito può usare una porta diversa da 80 e 443, per esempio 8443, se è tra quelle ammesse in *Sistema → Apache*. La porta si apre
nel firewall solo finché un sito attivo la usa: vedi [Porte dei siti](source/README.md#porte-dei-siti).

I servizi si gestiscono anche da terminale, come root:

```bash
cd /root/webpaneldebian/source
bash add-site.sh esempio.it www --ssl --db            # sito con HTTPS e database
bash add-site.sh esempio.it app --kind reverse --server http://192.168.1.20:8080   # proxy verso un server interno
bash mail-admin.sh user-add info@esempio.it           # casella di posta
bash docker-admin.sh app-add gitea compose.yaml       # app Docker Compose
bash dns-admin.sh zone-add esempio.it                 # zona DNS con i record di siti e posta
```

## Come funziona

Il pannello non gira come root. Può eseguire un solo comando privilegiato, che controlla azione e argomenti e poi chiama gli
stessi script usati da terminale.

```mermaid
flowchart TB
    B["Browser<br>da un IP ammesso"] -->|"HTTPS, porta 8085"| P["Pannello PHP<br>utente «panel», senza privilegi"]
    P -->|"sudo, un solo comando"| H["server-panel-helper<br>controlla azione e argomenti"]
    T["Terminale<br>amministratore via SSH"] --> S
    H --> S["Script di gestione<br>add-site, mail-admin, schedule-admin..."]
    S --> W["Siti web<br>Apache, PHP-FPM"]
    S --> D["Database<br>MariaDB"]
    S --> M["Posta<br>Postfix, Dovecot"]
    S --> F["FTP<br>Pure-FTPd"]
    S --> K["App<br>Docker Compose"]
    S --> N["DNS<br>PowerDNS"]
    S --> C["Backup<br>cartella locale, FTPS, FTP"]
    S --> O["Schedulazione<br>script dei siti e generali"]
```

```text
webpaneldebian/
├── source/                   script e pannello, da copiare sul server
│   ├── install.sh            installazione guidata
│   ├── 01-…06-*.sh           uno script per servizio
│   ├── *-admin.sh, add-site.sh, site-ctl.sh
│   ├── config/               modello della configurazione
│   ├── lib/                  funzioni comuni
│   └── panel/                pannello web, un modulo per sezione
├── Documentazione/           guide e immagini
├── DECISIONI.MD              scelte di progetto e storia delle versioni
└── LICENSE                   licenza MIT
```

## Sicurezza

- **Accesso al pannello**: solo dagli IP ammessi, con autenticazione a due fattori obbligatoria e blocco dopo 5 tentativi falliti.
- **Diritti**: gli utenti possono avere la sola lettura o singole autorizzazioni; le modifiche finiscono nel registro.
- **Siti**: ognuno ha il proprio pool PHP-FPM, che può accedere solo alle cartelle del sito.
- **Proxy**: i server con indirizzo pubblico vanno ammessi in modo esplicito; un certificato autofirmato vale solo dopo averne
  confermato l'impronta.
- **Script pianificati**: solo gli amministratori li creano e li eseguono; chi ha la sola lettura non ne vede comandi né output.
- **File manager**: ogni operazione gira in un ambiente isolato che contiene solo la cartella aperta.
- **Docker**: le porte dei container restano su `127.0.0.1` e i file compose pericolosi vengono rifiutati.
- **Password**: quelle generate dall'installazione non compaiono a video e sono leggibili solo da root.

> [!WARNING]
> Non inserire mai nel repository `source/config/server.conf`: contiene la configurazione reale del server ed è già escluso
> da `.gitignore`.

## Documentazione

| Documento | Contenuto |
|-----------|-----------|
| [Documentazione tecnica](source/README.md) | tutti gli script, le opzioni e il pannello nel dettaglio |
| [Modello di configurazione](source/config/server.conf.example) | ogni impostazione con la sua spiegazione |
| [Siti e proxy](source/README.md#tipi-di-sito-e-proxy) | tipi di sito, server collegati, regole e porte |
| [Backup e ripristino](source/README.md#backup) | destinazioni, formati, copie da conservare e passi per il ripristino |
| [Schedulazione](source/README.md#schedulazione) | script dei siti e generali, orari, limiti e registro |
| [Presentazione del pannello](Documentazione/Presentazione-pannello-di-controllo.docx) | guida illustrata all'uso, in Word |
| [Gitea su Docker](Documentazione/Guida-Gitea-Docker.docx) · [OpenProject su Docker](Documentazione/Guida-OpenProject-Docker.docx) | due app installate passo per passo, in Word |
| [Decisioni di progetto](DECISIONI.MD) | perché le cose sono fatte così |

Per aggiungere una sezione al pannello vedi [Aggiungere una funzione](source/README.md#aggiungere-una-funzione).

## Stato del progetto

Versione attuale: **0.19.1** ([`source/panel/VERSION`](source/panel/VERSION)). Gli script sono stati provati in container Debian 12 (bookworm) e 13 (trixie) con systemd. Non sono ancora inclusi antispam,
antivirus, webmail e ripristino dei backup dal pannello.

## Licenza

Distribuito con licenza [MIT](LICENSE): puoi usarlo, modificarlo e ridistribuirlo, anche a fini commerciali, mantenendo la nota
di copyright. Il software è fornito senza garanzie.
