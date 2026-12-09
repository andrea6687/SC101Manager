# SC101 Manager

> ⚠️ **Versione alpha.** Software sperimentale, in fase iniziale di sviluppo: può contenere errori e causare perdita di dati. Lo usi a tuo rischio: fai sempre un backup prima. È fornito «così com'è», senza garanzie di alcun tipo (vedi [LICENSE](LICENSE)).

🇬🇧 [English version](README.md)

**Usa il tuo vecchio Netgear SC101 su un Mac moderno, come un normale disco nel Finder.**

![Finestra di SC101 Manager con il dispositivo SC101, lo spazio su disco e un volume montato](assets/hero.png)

Il Netgear SC101 (Zetera Z-SAN) è un disco di rete il cui software ufficiale ha smesso di funzionare anni fa. SC101 Manager gli parla direttamente sulla rete locale e monta i suoi volumi nel Finder sulle versioni attuali di macOS, **senza estensioni del kernel** e senza permessi da amministratore.

- Trova l'SC101 sulla rete e mostra spazio su disco e volumi.
- **Monta** un volume: compare nel Finder come un disco esterno, in lettura e scrittura.
- **Crea**, **inizializza** (formatta come Mac OS esteso) ed **elimina** volumi.
- **Icona nella barra dei menu** per montare, aprire ed espellere senza aprire la finestra.
- **Monta all'apertura**: i volumi scelti vengono montati appena si apre l'app.
- **Rinomina** il disco come appare nel Finder e il volume sull'SC101.
- **Password** come nello Storage Central Manager di Netgear: password di lettura e di scrittura per volume, password amministratore, volumi protetti montati senza riscriverle.
- **Impostazioni disco**: nome del disco, standby, password amministratore. Opzione **Condiviso** per volume.
- **Aggiungi capacità** a un volume dallo spazio libero, e **mirroring** (vedi l'avviso sotto).
- Strumento a riga di comando `sc101` per le stesse operazioni, più test di lettura e velocità.

> [!WARNING]
> **Non tutto è stato provato.** Il **mirroring** non è mai stato provato su un SC101 con due dischi: solo con un disco, dove non protegge da nulla. **Aggiungi capacità…** e **Mirroring…** sono stati provati da riga di comando su un volume di prova; i loro pulsanti nell'app non sono ancora stati provati. Fai un backup del volume prima di usarli.

## Schermate

| Finestra principale | Rinomina |
|---|---|
| ![Finestra principale: dispositivo con Impostazioni disco, un volume montato e un volume in 2 parti con mirror e il menu …](assets/main-window.png) | ![Riquadro Rinomina con il nuovo nome del disco](assets/rename-sheet.png) |

## Requisiti

- Un Mac con **macOS 14** o successivo (provato su macOS 26, Apple Silicon).
- **Xcode** o i Command Line Tools (Swift 6), per compilarla.
- L'SC101 sulla stessa rete locale del Mac.

## Installazione

```bash
git clone https://github.com/andrea6687/SC101Manager.git
cd SC101Manager
./install.sh          # con --cli copia anche lo strumento sc101 in ~/.local/bin
```

Lo script compila l'app e la installa come `~/Applications/SC101 Manager.app` (firmata in locale, non autenticata da Apple). Se l'app è aperta si ferma e non cambia nulla: chiudila prima, perché chiudendola i dischi vengono espulsi.

**Primo avvio:** macOS chiede di consentire l'accesso ai dispositivi sulla **rete locale**. Consentilo, altrimenti l'SC101 non viene trovato (Impostazioni di Sistema → Privacy e sicurezza → Rete locale).

## Come si usa

1. Apri l'app: cerca l'SC101 e mostra i suoi volumi.
2. Premi **Monta** su un volume. Un volume vuoto mostra **Inizializza…**, che **lo cancella** e crea un disco Mac OS esteso.
3. Usa il disco nel Finder. Premi **Espelli** quando hai finito.

- Chiudendo la finestra l'app resta nella barra dei menu e i dischi restano montati. **Esci** (Cmd-Q) espelle tutti i dischi e chiude.
- **Monta all'apertura** (casella sotto ogni volume): quel volume viene montato ogni volta che si apre l'app.
- **Rinomina…** cambia il nome che vedi nel Finder. **Proprietà…** (su un volume espulso) cambia il nome del volume sull'SC101, le password di lettura e scrittura e l'opzione **Condiviso**.
- **Impostazioni disco…** cambia nome del disco, standby (mai, oppure da 10 a 480 minuti) e password amministratore. Quella di fabbrica è `password`; tenendo premuto il pulsante di reset dell'SC101 per più di 8 secondi torna quella. Se la password amministratore è stata cambiata altrove, l'app mostra **Accedi…**.
- I volumi protetti da password hanno un lucchetto. L'app legge le loro password dall'SC101 con la password amministratore, quindi si montano come gli altri.
- **Elimina…** (solo sui volumi non montati) cancella il volume e i suoi dati, dopo una conferma.
- Il menu **…** di un volume espulso ha **Aggiungi capacità…** e **Mirroring…**, come nel software Netgear:
  - **Aggiungi capacità…** aggiunge un pezzo di spazio libero in fondo al volume. Poi l'app lo monta e ingrandisce il disco Mac che contiene; i dati restano. Provato su un volume di prova.
  - **Mirroring…** crea una seconda copia del volume, ci copia i dati e da quel momento tiene uguali le due copie; se una copia non risponde, legge dall'altra. Protegge davvero solo su un SC101 con **due dischi**: con un disco solo la copia sta sullo stesso disco. Provato solo su un SC101 con un disco (dopo le scritture le due copie erano identiche); **non provato su un SC101 con due dischi**.

## Come funziona

L'app usa il protocollo Z-SAN (UDP, porta 20001) per trovare l'SC101, leggere l'elenco dei volumi e leggere e scrivere i settori. Per dare al Finder un disco vero senza codice nel kernel, avvia un piccolo server NFS su `127.0.0.1` che espone il volume come un unico file immagine, lo monta con il client NFS già presente in macOS e collega l'immagine con `hdiutil`. Dettagli e misure: [MOUNTING.md](MOUNTING.md).

La velocità dipende dall'SC101: circa 4 MB/s in lettura e 3 MB/s in scrittura via Wi-Fi.

## Riga di comando

Vedi la [sezione nel README inglese](README.md#command-line). L'interfaccia di rete viene trovata da sola; per sceglierla passa ad esempio `en0`.

## Limiti e sicurezza

- **Tieni aperta l'app** finché un disco è montato, ed espellilo sempre prima di spegnere l'SC101 o il Mac.
- **Non montare mai lo stesso volume da due computer insieme**: Mac OS esteso non è un file system condiviso e i dati si danneggerebbero.
- **Inizializza…** ed **Elimina…** distruggono i dati del volume. Fai prima un backup.
- I volumi creati dal vecchio software Windows in NTFS o FAT si montano solo se macOS legge quel formato; NTFS su macOS è in sola lettura.
- Non fatto: aggiornamento firmware (la 4.23.0 è l'ultima versione e un aggiornamento fallito può rendere inutilizzabile il dispositivo). Il **mirroring** non è stato provato su un SC101 con due dischi, e i pulsanti **Aggiungi capacità…** e **Mirroring…** dell'app non sono ancora stati provati (le stesse operazioni sono state provate da riga di comando).
- Provato su un SC101 con firmware 4.23.0. Altri dispositivi Z-SAN (es. SC101T) potrebbero funzionare ma non sono stati provati.
- L'app è firmata in locale, non autenticata da Apple: funziona sul Mac che l'ha compilata.

## Privacy

SC101 Manager non raccoglie nulla e non invia nulla su internet. Parla solo con l'SC101 sulla rete locale e con il proprio server NFS su `127.0.0.1`. Vedi [PRIVACY.md](PRIVACY.md).

## Note

Strumento non ufficiale, non affiliato né approvato da Netgear o Zetera. Netgear e SC101 sono marchi dei rispettivi proprietari. Il protocollo è stato reimplementato in modo indipendente osservando il traffico di rete e analizzando gli strumenti originali Zetera a fini di interoperabilità; nessun codice è stato copiato da quegli strumenti né da altri progetti. Usalo a tuo rischio e tieni dei backup: l'SC101 è un hardware vecchio.

## Licenza

[MIT](LICENSE) © Andrea Sportello

---

Se ti ha fatto tornare in vita l'SC101, una ⭐ al repository aiuta altre persone a trovarlo. Problemi e idee sono benvenuti nelle [issue](https://github.com/andrea6687/SC101Manager/issues).
