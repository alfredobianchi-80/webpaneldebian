
# Appunti 23/12/2026
- Versione di riferimento: 0.15.2

- Aggiungere la voce "BACKUPs" nel menu
	- Al comento nella pagina mettere la scritta "Funzionalità non ancora implementata"
	- 

- Aggiungere la voce "Schedulazione" nel menu
	- Al comento nella pagina mettere la scritta "Funzionalità non ancora implementata"


- Docker
	- Pensare a come poter creare e memorizzare dei template
		- In fase di creazione di una nuova APP deve essere possiibile selezionare uno di questi templati che precaricano il campo "file composer"
		- deve essere possibile aggiungere, modificare, clonare ed eliminate i template
		- deve essere possibile esportare ed importare un template
		- campi da gestire
			- identificativo template
			- versione
			- descrizione 
			- file composer
			- categoria
			- superato (s/n)
	- Pensare ad una opzione a livello app che permetta di eseguire un backup della cartella dati dell'app
		- deve essere possibile impostare più backup per singola app
		- per ogni backup deve essere specificabile
			- Il periodo di esecuzione (ogni X ore, all'ora X, ecc)
			- il percorso in cui eseguire la copia
				- Può essere un percorso locale / un percorso FTP / un percorso FTPS
			- Se creare un achivio zippato o copiare i file
				- se zippato: data e ora nel nome dello zip
				- se copiati i fle: dentro una cartella con data-ora nella destinazione indicata
			- Quante copie di backup mantenere
			- Lista dei backup eseguiti con data/ora, dimensione ed esito
		- Questi backup dovranno essere visualizzati all'interno della pagina "BACKUPs" una volta implementata
			- devono essere filtrati
			- devono poter essere attivati o disattivati
			- si può richiamare la scheda per modificare le impostazioni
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
	
- Pagina Backup
	- appunti preliminari
		- Interfaccia
			- Elenco dei backup impostati, con i relativi dati:
				- Tipo Elemento (es. "app docker", "cartella ftp", ecc..) 
				- Utente creazione
				- Pianificazione
				- Data ed esito ultimo backup
				- status
				- destinazione
				- file backup (zip, copia file, ecc..)
				- dimensione backup
			- Filtri vari
			- Comandi vari


# Appunti 23/12/2026
- Versione di riferimento: 0.15.0

- [FATTO] Passare a versione 0.15.1
- [FATTO] Scheda Utente
	- cambiare etichetta al campo "il tuo codice" in "il tuo codice MFA per autorizzazione modifica"

- [FATTO] ftp
	- [FATTO] per gli utenti con accesso limitato
		 - Permettere prolungamento scadenza solo se mancano meno di 2 giorni alla scadenza
	- [FATTO] per gli utenti amministratori
		- nella scheda dell'utente ftp mostrare l'informazione che la scadenza è stata prorogata o meno

# Appunti 23/12/2026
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
	


	


# 1. Implementazione dei Servizi

## 1.0 Pagina STATO
	- Aggiungere le informazioni sull'host
		- Nome Host
		- Sistema Operativo
		- Kernel and CPU
		- Processor information
		- Sintesi Docker: n° app totali, n° attive
		- Sintesi DNS: n° zone
	- Modifica i seguenti:
		- Memoria: indicare q.tà libera e totale
		- Siti: n° totali, n° "di inoltro"
	- Riorganizza gli elementi per non occupare troppo spazio
		



## 1.1 SITI WEB
	- Valutare opzione di "clonazione" di un sito
		- con selezione degli elementi da copiare
			- dati: copia i file dalla cartella di origine a quella di destinazione
			- database: copia il database di origine in quello di destinazione
			- ftp: ...
	- [FATTO] Prevedere possibilità di utilizzare SSL con certificati autofirmati
	- [FATTO]  Prevedere possibilità di impostare la root del sito differente dalla cartella di default (deve essere comunque una sua sottodirectory)
	- [FATTO] Prevedere un campo in cui inserire l'elenco dei pacchetti necessari per il funzionamento del sito.
		- Implementare controllo che siano installati, elencando quelli mancanti
			
	- Servizio Proxy sito web
		- inoltro a sito su indirizzo esterno al server
		
	- [FATTO]  Creazione nuovo sito
		- Mettere opzione per creare utente FTP
			
			
## 1.2 FTP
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

## 1.3 DATABASE
	- [FATTO] Permettere la creazione di più database per sito
	- [FATTO] Implementare opzione per permettere l'accesso al singolo database anche dall'esterno (prevedere campo per limitare le network o gli ip da cui permettere l'accesso)

## 1.4 POSTA ELETTRONICA
	- [FATTO]Prevedere anche l'attivazione e gestione del protocollo POP3
	- [FATTO]Possibilità di specificare, per singolo dominio, quali protocolli siano attivi;
	- [FATTO]Possibilità di specificare a livello di casella di posta quali protocolli tra quelli disponibili per il domonio siano attivi
	- [FATTO]implementare meccanismo di autorisponditore
		- Periodo di inizio/Fine
		- Messaggio di risposta
		- Opzione per rispondere solo 1 volta per mittente o sempre
		- Attivo/Disattivato
		- Permettere personalizzazione tutti questi in base al mittente (sia esso a livello di domonio (@xxx) o di specifico indifizzo (io@me.local)
		
## 1.5 DOCKER
	 
	 > TBD

## 1.6 Nuove Funzionalità

### [FATTO] 1.6.1 DNS Server
	- [FATTO] Aggiungere script di installazione e configurazione server DNS
	- [FATTO] Prevedere su pannello web una sezione dedicata da cui sia possibile:
		- Creare nuova zona
		- Modificare zona esistente
	


### 1.6.x BACKUP
	- Punto da definire e approfondire; per il momento considerare mera nota
	- Implementazione di un sistema di backup che permetta a cadenza impostata di eseguire un salvataggio delle informazioni
	- Per ogni task di backup deve essere possibile:
		- Definire cosa vi è incluso
		- dove il backup deve essere fatto (percorso interno, esterno FTP/FTPS, esterno ssh, ecc)
		- La cadenza di esecuzione
		- Il tempo di conservazione delle copie
		(- Poter specificare un percorso esterno in cui archiviare i backup)
	
	
	- Ogni sito, database, cartella di posta deve avere le proprie impostazioni di bakup
	- Deve essere possibile anche il backuo 
	
	- Il sistema deve essere personalizzabile per singolo elemento i quali possono avere tempistiche e conservazioni differenti
		
		
	
# 2. Implementazioni nel Pannello di amministrazione

## 2.0 Modifiche di base
	- [FATTO] Modificare interfaccia in modo che la barra del menu rimanga sempre visibile in alto anche quando si scorre in basso la pagina
	- 


## 2.1 STATO 13
	- [FATTO] Implementare opzioni per stoppare, avviare o riavviare i vari servizi;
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

## 2.1 SITI WEB

	- [FATTO]  Aggiungere spazio occupato dai vari siti web con dettaglio: spazio totale, spazio sito, spazio logs
	- [FATTO]  Modifiche ad interfaccia per modifiche a "root" e "pacchetti necessari"
	

## 2.2 FTP
	- [FATTO] Aggiornamento interfaccia per implementazione fatte ai servizi
	
	- [WIP] Gestione account "Usa e getta" (
		- Possibilità di creazione (da parte di account utente con diritti limitati) di account con scadenza e spazio prefissati;
	
## 2.3 DATABASE
	- [FATTO] Aggiornamento interfaccia per implementazione fatte ai servizi

## 2.4 POSTA ELETTRONICA
	- [FATTO] Aggiornamento interfaccia per implementazione fatte ai servizi
## 2.5 DOCKER
	- Aggiungere tasto "backup" su elenco App
	- Prevedere opzione per impostare un backup automatico dell'App
		- percorso di destinazione del backup
		- quando eseguirlo
		- numero backup da conservare
	- Nella scheda dell'App, Mostrare elenco ultimi backup con relativo status
	- [FATTO] Implementare sezione per inviare comandi docker da interfaccia
		




## 2.6 Nuove implementazioni
### 2.6.1  Nuove voci di menu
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

### 2.7.1 Utenti con accessi limitati
	- Valutazione gestione utenti con diritti limitati ad una "lista di domini" o "funzionalità"
		- Permettere la creazione di utenti che possano agire solo sugli elementi a lui legati



			
# 3. BUG FIX

	- DOCKER
		- [FATTO] Modifica di funcionamento
			- Creazione APP
				- Se la creazione va in errore il testo inserito per il file composer viene perso.
					- Fare in modo di riportare nella maschera il valore inserito in questo caso in maniera da poter eventualmente correggere l'errore. Riportare anche il nome dell'app che era stato specificato.
		- [FATTO] Nuova implementazione
			Prevedere nella sezione "nuova app" un tasto "svuota valori" che svuota i due campi
			

	
	
	
