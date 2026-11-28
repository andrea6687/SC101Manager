# Privacy

🇮🇹 Italiano più sotto.

SC101 Manager does not collect, store or send any personal data. It has no analytics, no crash reporting, no accounts and no update check.

## Network

- It talks only to devices on your **local network**: a broadcast to find the SC101, then UDP port 20001 to the SC101 and its volumes. This is why macOS asks for **Local Network** access.
- It runs an NFS server on **127.0.0.1** (your own Mac only, not reachable from other computers) to mount volumes.
- It never connects to the internet.

## What stays on your Mac

- The list of volumes to mount on launch, as volume IDs, in the app's preferences (`com.andrea.sc101manager`, key `autoMountVolumeIDs`).
- Mount folders under `~/Library/Caches/SC101Manager/` (one per volume, empty once the disk is ejected).
- The SC101 admin password, only after you sign in with it or change it, in your login **Keychain** (service "SC101 Manager"). Volume passwords are not saved: the app reads them from the SC101 with the admin password each time.

Your files are stored on the SC101 as they are: the SC101 protocol has no encryption, so anyone on the same local network could in principle read the traffic. Use it on a network you trust.

## Removing everything

Quit the app (this ejects the disks), then delete `~/Applications/SC101 Manager.app`, `~/Library/Caches/SC101Manager`, the "SC101 Manager" item in Keychain Access and, if you want, the preferences with `defaults delete com.andrea.sc101manager`. Nothing is removed from the SC101.

---

## Italiano

SC101 Manager non raccoglie, non salva e non invia dati personali. Non ha statistiche d'uso, segnalazione dei crash, account o controllo degli aggiornamenti.

- **Rete:** parla solo con i dispositivi della **rete locale** (una ricerca broadcast, poi UDP porta 20001 verso l'SC101 e i suoi volumi): per questo macOS chiede l'accesso alla **Rete locale**. Avvia un server NFS su **127.0.0.1**, raggiungibile solo dal tuo Mac. Non si collega mai a internet.
- **Sul tuo Mac** restano solo l'elenco dei volumi da montare all'apertura (ID dei volumi, nelle preferenze `com.andrea.sc101manager`, chiave `autoMountVolumeIDs`) e le cartelle di montaggio in `~/Library/Caches/SC101Manager/` (una per volume, vuote quando il disco è espulso). La password amministratore dell'SC101 viene salvata nel **Portachiavi** (servizio "SC101 Manager") solo dopo che accedi con essa o la cambi. Le password dei volumi non vengono salvate: l'app le legge ogni volta dall'SC101 con la password amministratore.
- Il protocollo dell'SC101 non è cifrato: chi è sulla stessa rete locale potrebbe in teoria leggere il traffico. Usalo su una rete di cui ti fidi.
- **Per rimuovere tutto:** chiudi l'app (espelle i dischi), poi cancella `~/Applications/SC101 Manager.app`, `~/Library/Caches/SC101Manager`, la voce "SC101 Manager" in Accesso Portachiavi e, se vuoi, le preferenze con `defaults delete com.andrea.sc101manager`. Sull'SC101 non viene cancellato nulla.
