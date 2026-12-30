





# 2026-12-29 Sintesi modifiche in WIP o in definizione

- Pagina "STATO"
	- (valutare) raggruppare i servizi per tipologia; prevedre le seguenti tipologie:
		- Sistema:
			- SSH
			- pannello
			- DKIM
			- Fail2ban
			- Webmin
			- Database
			
		- Web server:
			- Web Server
			- PHP 8.4
		- Posta:
			- Posta (SMTP)
			- Posta (IMAP)
		- altri
			- FTP
			- Docker
			- DNS

- Siti WEB
	- Valutare se serve la Possibilità di mettere l'inoltro automatico da http a https
		
	- Valutare opzione di "clonazione" di un sito
		- con selezione degli elementi da copiare
			- dati: copia i file dalla cartella di origine a quella di destinazione
			- database: copia il database di origine in quello di destinazione
			- ftp: ...
- Docker
	- Pensare alla possibilità di clonare una app
		- deve essere possibile cambiare nome/percorso
		- sono mantenute le altre impostazioni (file composer e impostazioni backup)
		- l'app nata da clonazione non sarà attivata

- Funzionalità Schedulazione
	- Pensare a fattibilità di gestire una pagina "Schedulazione" in cui permettere di schedulare l'esecuzione di script
		- Ogni task può essere schedulato con le medesime regole previste dallo cron;
		- Valutare se lasciare completamente libero il percorso dello script o se limitarlo solo ad alcune cartelle;
		- valutare la tipologia di script lanciabili;
		- valutare l'utente con vengono lanciati (uno uguale per tutti, root, o specificato per ogni task);
		- Interfaccia
			- Elenco dei task impostati con le relative informazioni
				- utente creazione
				- percorso
				- nome script
				- pianificazione
				- Status
			- possibilità di filtrare i dati
			- Tasti "Nuovo Task", "Modifica", "Elimina", "Esegui Adesso", "Attiva/Disattiva"




# [FATTO] Appunti 29/12/2026
- Versione di riferimento: 0.15.7

- [FATTO] Passare a versione 0.18.0

- [FATTO] Siti WEB
	- [FATTO] possibilità di implementare "Reverse proxy"
		- possibilità di Bilanciamento del traffico
		- possibilità di Failover del traffico
		- possibilità di rewrite
		- Aggiungere classificazione al sito web da mostrare nell'elenco dei siti filtrabile.
			- tipo 1: "sito WEB" -> un normale sito web (tipologia già in uso)
			- tipo 2: "Inoltro Porta" -> un sito che inoltra la porta (tipologia già in uso)
			- tipo 3: "Proxy: reverse" -> inoltra il traffico ad un server interno. Può eseguire regole di rewrite
			- tipo 4: "Proxy: Balancer" -> Bilancia il traffico verso uno o più server collegati
			- tipo 5: "Proxy: FailOver" -> Gestisce più server alternativi a cui inoltrare la richiesta se il principale non è raggiungibile

			- valutare se il "tipo 2" è una tipologia a parte o se può essere paragonato ad un caso specifico del "tipo 3"

	- [FATTO] Valutare per i siti web la possibilità di specificare una porta diversa da quella di default
		- la porta deve essere una di quelle nell'elenco delle porte permesse
		- deve essere possibile impostare l'elenco delle porte permesse ad apache

# [FATTO] Appunti 29/12/2026
- Versione di riferimento: 0.15.6

- [FATTO] Passare a versione 0.15.7

- [FATTO] Pagina "Stato"
	- [FATTO] Inserire le seguenti informazioni come primo elemento della pagina  (tra "stato del server" e indicatori di stato)
		- Sistema Operativo
		- Processore
		- Presenza di pacchetti da aggiornare
		- Data e ora di sistema

- [FATTO] Pagina "File"
	- [FATTO] Possibile mettere indicazione sulla dimensione di una directory?
		- Se si, aggiungerla

- [FATTO] Pagina "siti web"
	- [FATTO] Nella lista dei siti inserire colonna "Backups"
		- Indicare nella colonna la presenza di backup impostati ( ex. "Si (2)" per indicare che sono attivi 2 backup)
		- Indicare nella colonna data ed l'esito dell'ultimo
	- [FATTO] Aggiungere presenza backup ed ultimo esito nei filtri

- [FATTO] Pagina "Database"
	- [FATTO] Nella lista dei database inserire colonna "Backups"
		- Indicare nella colonna la presenza di backup impostati ( ex. "Si (2)" per indicare che sono attivi 2 backup)
		- Indicare nella colonna data ed l'esito dell'ultimo
	- [FATTO] Aggiungere presenza backup ed ultimo esito nei filtri

- [FATTO] Pagina "Docker"
	- [FATTO] sezione "Nuova app"
		- Di default non spuntare l'opzione "Avvia subito"
	- [FATTO] Nella lista delle app inserire colonna "Backups"
		- Indicare nella colonna la presenza di backup impostati ( ex. "Si (2)" per indicare che sono attivi 2 backup)
		- Indicare nella colonna data ed l'esito dell'ultimo
	- [FATTO] Aggiungere presenza backup ed ultimo esito nei filtri

- [FATTO] Pagina "DNS"
	- [FATTO] Nella lista delle zone inserire colonna "Backups"
		- Indicare nella colonna la presenza di backup impostati ( ex. "Si (2)" per indicare che sono attivi 2 backup)
		- Indicare nella colonna data ed l'esito dell'ultimo



# [FATTO] Appunti 26/12/2026
- Versione di riferimento: 0.15.5
- Passare a versione 0.15.6

- [FATTO] Sistema di gestione di backup per i seguenti elementi:
	- Siti web
		- backup della cartella del sito
	- Database
		- backup del database
	- Docker
		- backup della cartella dei dati
	- DNS
		- backup dei dati della zona

- [FATTO] Per ogni singolo elemento prevedere una opzione per attivarne il backup
	- per ogni elemento possono essere schedulati più backup
		- per ogni backup prevedere le seguenti parametri
			- Periodicità (manuale, ogni X ore, ogni giorno alle X)
			- percorso di esecuzione del backup (cartella locale, percorso FTP con credenziali, percorso FTPS con credenziali)
			- Se creare un achivio compresso o copiare i dati singolarmente
				- se zippato: data e ora nel nome dell'archivio
				- se copiati i fle: dentro una sottocartella con data-ora nella destinazione indicata
			- Ogni backup deve essere salvato in un registro; il registro deve contenere:
				- entità backup
				- data/ora esecuzione
				- dimensione backup
				- esito
			- Questo registro backup deve essere visualizzato nella pagina "Backups"

# [FATTO] Appunti 26/12/2026
- Versione di riferimento: 0.15.4

- [FATTO] Passare a versione 0.15.5

- [FATTO] Docker
	- [FATTO] Nella pagina aggiungere schede
		- nella prima con etichetta "Docker":
			- l'attuale contenuto della pagina docker
		- nella seconda con etichetta "template":
			- l'attuale contenuto della pagina "docker/templates"
		
	- [FATTO] Nuova app
		- Quando si seleziona "nessuno: scrivo il file a mano", ripristinare ai valori di defualt il campo "file compose"
- [FATTO] File
	- [FATTO] Modificare il comportamento del click sul file in elenco
		- Eseguire "Apri" al posto di "scarica";


# [FATTO] Appunti 26/12/2026
- Versione di riferimento: 0.15.3 

- [FATTO] Passare a versione 0.15.4
- [FATTO] Generale
	- Spostare il menu "Utenti pannello" come scheda della pagina "Sistema"
- [FATTO] File
	- [FATTO] Mettere opzione per decomprimere un file compresso selezionato
		- definire le estenzioni a cui abilitare l'opzione
		- L'opzione apre una maschera in cui viene chiesto dove sompattare l'archivio:
			- "nella directory corrente": che scompatta l'archiovio nella cartella corrente;
			- "nella direcroty indicata":
				- Permette di specificare il nome di una directory in cui scompattare l'archivio (deve essere una sottodirecrorty)
				- se la directory non esiste, viene creata
				- scompatta l'archivio nella directory creata
	- [FATTO] Permettere la possibilità di aprire i file selezionati
		- Tipologia di file da gestire: testuali
		- Aprire in una finestra incorporata nela pagina disancorabile in cui viene mostrato il contenuto del file
			- se la finestra viene disancorata si apre in una nuova tab del browser
		- Valutare la possibilità di utilizzare una soluzione che, in base al file, possa colorare la sintassi
		- Possibilità di modifica e salvataggio del file
		- tasto salva: Salva il contenuto del file e chiude la finestra

- [FATTO] Voci Menu
	- [FATTO] Aggiungere al menu la voce "Backups"
		- Al momento nella pagina mettere la scritta "Funzionalità non ancora implementata"
		- Funzionalità futura che sarà implementata successivamente
	- [FATTO] Aggiungere la voce "Schedulazione" nel menu
		- Al momento nella pagina mettere la scritta "Funzionalità non ancora implementata"
		- Funzionalità futura che sarà implementata successivamente

- [FATTO] Docker
	- [FATTO] Valutare come poter implementare dei template di APP
		- [FATTO] In fase di aggiunta di una nuova APP deve essere possibile selezionare uno di questo template che precarica il campo "file composer".
			- La creazione totalmente manuale attuale deve rimanere
		- [FATTO] Deve essere possibile gestire questi template
			- Schermata di elenco dei template esistenti, con possibilità di filtro e modifica
				- Tasti funzione:
					- Nuovo
					- Modifica (elemento selezionato)
					- Eliminta (elemento selezionato)
					- Nuova Versione (elemento selezionato)
					- Clona (elemento selezionato)
						- Crea un nuovo template che parte da versione zero
			- Per ogni template devono essere gestiti i seguenti dati:
				- identificativo template
				- versione
				- descrizione 
				- "file composer"
				- categoria
				- superato (s/n)
			- Ogni template ha un codice univoco ("identificatico template") che può avere più versioni
				- Alla creazione di una nuova versione la precedente viene posta "superata"
				- alla cancellazione di una versione la versione l'ultima versione rimasta viene tolta da "superata"
			- il campo Categoria è un elenco libero in fase di input dati (deve suggerire i valori già presenti)
			- Su filtri: deve mostrare l'elenco dei valori presenti

				



# [FATTO] Appunti 24/12/2026
- Passare a versione 0.15.3 
- [FATTO] Sito web
	- [FATTO] Scheda Sito web
		- [FATTO] Aggiungere possibilità di creare un utente ftp per il risto, se non già esistente
		- [FATTO] Permettere di abilitare la gestione dei file '.htaccess'
		- [FATTO] Aggiungere elenco dei moculi apache necessari, con verifica dei mancanti
		- [FATTO] BUG: Verificare perchè rileva "php-mysql" come mancante anche se risulta installato sul sistema

	- [FATTO] Creazione nuovo sito web
		- [FATTO] preimpostare il nome dell'utente ftp uguale al nome del sito (host + dominio)


- [FATTO] Pagina "SISTEMA"
	- [FATTO] Aggiungere suddivisione pagina in schede
		- [FATTO] scheda "dashboard"
			- con le sezioni attuali:	
				- "Database di sistema"
				- "Siti web: moduli mancanti"
		- [FATTO] scheda "Apache" 
			- con le sezioni:
				- Moduli  (NEW)
					- Mostrare elenco dei moduli , evidenziando per ognuno lo stato (attivo/disattivo), permettendo di attivarli/disattivarli con tasto
				- Parametri PHP (NEW)
		- [FATTO] "Aggiornamenti"
			- con le sezioni:
				- "Aggiornamento del pannello";
				- "Aggiornamento da file zip";
				- "Ultima operazione"



# [FATTO] Appunti 23/12/2026
- Versione di riferimento: 0.15.0

- [FATTO] Passare a versione 0.15.1
- [FATTO] Scheda Utente
	- cambiare etichetta al campo "il tuo codice" in "il tuo codice MFA per autorizzazione modifica"

- [FATTO] ftp
	- [FATTO] per gli utenti con accesso limitato
		 - Permettere prolungamento scadenza solo se mancano meno di 2 giorni alla scadenza
	- [FATTO] per gli utenti amministratori
		- nella scheda dell'utente ftp mostrare l'informazione che la scadenza è stata prorogata o meno

# [FATTO] Appunti 23/12/2026
- Versione di riferimento: 0.13.0

- [FATTO] Account utente
	- Implementare opzione "Cambio password al prossimo accesso";
	- salvare la data/ora di cambio password (mostrarla come colonna nell'elenco utenti)

- [FATTO] Utenti Pannello
	- [FATTO] Chiedere solo il codice per le variazioni (non più la password)
	- [FATTO] Non richiedere nemmeno il codice per le seguenti operazioni eseguite da utenti amministratori:
		- Per la creazione, modifica o cancellazione di un utente non amministratore
		- Per la modifica (cambio gruppi, autorizzazioni, ip senza codice, associazione/disassociazione app), creazione o eliminazione di gruppi

	- [FATTO] Implementare possibilità di cambiare la password di un utente su scheda utente
	- [FATTO] Implementare opzione "Cambio password al prossimo accesso" su scheda utente
	
	- [FATTO] La richiesta del codice resta necessaria per:
		- la promozione ad amministratore di un utente
		- la rimozione dei diritti di amministratore ad un utente
		- le modifiche apportate ad un account amministrativo
	
- [FATTO] ftp
	- [FATTO] per un utente con autorizzazione "Creare account FTP temporanei", permettere:
		- scadenza di default la massima prevista;
		- Permettere l'estenzione della scadenza per ultetiori 7 giorni una sola volta;
		- Permettere la poasisbilità di reimpostare la password dell'account
		- utilizzare l'equivalente di 5 giorni come valore parametro "eliminazione dopo la scadenza, in minuti" 
		- dare possibilità di eliminare l'account
		
		- utilizzare "/temporanei/nomeutente" come valore del parametro "cartella dentro" non modificabile
		
	- [FATTO] per utenti amministratori
		- vedere quale utente ha creato l'account
		- possibilità di modificare la password utente
		
	
	
- [FATTO] login
	- [FATTO] Implementare il cambio password utente al login se l'opzione "Cambio password al prossimo accesso" è attiva sull'utente
		- dopo il cambio della pasword l'opzione va sull'account va rimosso
		- Salvare data/ora di modifica della password
	


	


# 1. [FATTO] Implementazione dei Servizi

## 1.1 [FATTO] SITI WEB

- [FATTO] Prevedere possibilità di utilizzare SSL con certificati autofirmati
- [FATTO]  Prevedere possibilità di impostare la root del sito differente dalla cartella di default (deve essere comunque una sua sottodirectory)
- [FATTO] Prevedere un campo in cui inserire l'elenco dei pacchetti necessari per il funzionamento del sito.
	- Implementare controllo che siano installati, elencando quelli mancanti
- [FATTO]  Creazione nuovo sito
	- Mettere opzione per creare utente FTP
			
			
## 1.2 [FATTO] FTP
- [FATTO] Prevedere la creazione di account non legati ad un sito web.
	- Questo tipo di account possono avere accesso a più percorsi;
	- Per ogni percorso deve essere possibile specificare il tipo di accesso permesso: "Sola lettura" o "lettura e modifica"
	- Questi tipi di account possono avere una data/ora di scadenza, una volta raggiunta l'account viene disabilitato
	- Prevedre un ulteriore parametro che determina il tempo dopo cui eliminare in automatico l'account dopo l'effettiva scadenza (0: lo elimina direttamente; -1 non lo elimina mai; valori >0 indicano i minuti dalla scadenza dopo cui eliminare l'account)
	- Permettere la riattivazione o modifica della scadenza dell'account

- [FATTO] Per gli account legati ad un sito web prevedere le seguenti opzioni di accesso aggiuntive:
	- [FATTO] Accesso in sola lettura a "httpdpcs"
	- [FATTO] Accesso in scrittura a "httpdocs" e in sola lettura a "logs"
	- [FATTO] Accesso in sola lettura a "logs"
	- [FATTO] Accesso in lettura e scrittura a "logs"
- [FATTO] Permettere modifica permessi di accesso su un account esistente (sia esso legato a sito web che no)
- [FATTO] Valutare fattibilità per permettre il login utente con chiave pubblica dedicata	

## 1.3 [FATTO] DATABASE
- [FATTO] Permettere la creazione di più database per sito
- [FATTO] Implementare opzione per permettere l'accesso al singolo database anche dall'esterno (prevedere campo per limitare le network o gli ip da cui permettere l'accesso)

## 1.4 [FATTO] POSTA ELETTRONICA
- [FATTO]Prevedere anche l'attivazione e gestione del protocollo POP3
- [FATTO]Possibilità di specificare, per singolo dominio, quali protocolli siano attivi;
- [FATTO]Possibilità di specificare a livello di casella di posta quali protocolli tra quelli disponibili per il domonio siano attivi
- [FATTO]implementare meccanismo di autorisponditore
	- Periodo di inizio/Fine
	- Messaggio di risposta
	- Opzione per rispondere solo 1 volta per mittente o sempre
	- Attivo/Disattivato
	- Permettere personalizzazione tutti questi in base al mittente (sia esso a livello di domonio (@xxx) o di specifico indifizzo (io@me.local)
	

## 1.6 Nuove Funzionalità

### [FATTO] 1.6.1 DNS Server
	- [FATTO] Aggiungere script di installazione e configurazione server DNS
	- [FATTO] Prevedere su pannello web una sezione dedicata da cui sia possibile:
		- Creare nuova zona
		- Modificare zona esistente
	


		
		
	
# 2. [FATTO] Implementazioni nel Pannello di amministrazione

## 2.0 [FATTO] Modifiche di base
	- [FATTO] Modificare interfaccia in modo che la barra del menu rimanga sempre visibile in alto anche quando si scorre in basso la pagina
	- 


## 2.1 [FATTO] STATO
	- [FATTO] Implementare opzioni per stoppare, avviare o riavviare i vari servizi;

## 2.1 [FATTO] SITI WEB
- [FATTO]  Aggiungere spazio occupato dai vari siti web con dettaglio: spazio totale, spazio sito, spazio logs
- [FATTO]  Modifiche ad interfaccia per modifiche a "root" e "pacchetti necessari"
	
## 2.2 [FATTO] FTP
- [FATTO] Aggiornamento interfaccia per implementazione fatte ai servizi

- [FATTO] Gestione account "Usa e getta" (
	- Possibilità di creazione (da parte di account utente con diritti limitati) di account con scadenza e spazio prefissati;
	
## 2.3 [FATTO] DATABASE
- [FATTO] Aggiornamento interfaccia per implementazione fatte ai servizi

## 2.4 [FATTO] POSTA ELETTRONICA
- [FATTO] Aggiornamento interfaccia per implementazione fatte ai servizi

## [FATTO] 2.5 DOCKER
- [FATTO] Implementare sezione per inviare comandi docker da interfaccia
		




## 2.6 Nuove implementazioni
### 2.6.1  [FATTO] Nuove voci di menu
- Aggiungere una nuova voce al menu "SISTEMA" in cui mostrare
	- [FATTO] sezione "comandi di sistema"
		- Mettere tasto per lanciare aggiornamento del pannello (lancia script "install-panel.sh")
		
	- [FATTO] Sezione "Database di sistema"
		- elenco dei database di sistema con riportato dimensione e numero tabelle
	- [FATTO] Sezione "Sito Web"
		- elencare la lista di eventuali moduli php/apache mancanti necessari per i siti
			- elencarli tabellati, riportando anche i siti che lo richiedano
			- prevedere campo in cui poter lanciare il comando per l'installazione di uno o più dei pacchetti
	
	- Altre sezioni saranno definite ed aggiunte successivamente



### 2.7 Valutazione Nuove funzionalità		

### 2.7.1 [FATTO] Utenti con accessi limitati
	- [FATTO] Valutazione gestione utenti con diritti limitati ad una "lista di domini" o "funzionalità"
		- Permettere la creazione di utenti che possano agire solo sugli elementi a lui legati



			
# 3. [FATTO] BUG FIX

	- DOCKER
		- [FATTO] Modifica di funcionamento
			- Creazione APP
				- Se la creazione va in errore il testo inserito per il file composer viene perso.
					- Fare in modo di riportare nella maschera il valore inserito in questo caso in maniera da poter eventualmente correggere l'errore. Riportare anche il nome dell'app che era stato specificato.
		- [FATTO] Nuova implementazione
			Prevedere nella sezione "nuova app" un tasto "svuota valori" che svuota i due campi
			

	
	
	
