# Security Policy

🇮🇹 Italiano più sotto.

## Reporting a vulnerability

Please **don't open a public issue** for security problems.

Use GitHub's private reporting instead: go to the [Security tab](https://github.com/andrea6687/SC101Manager/security) and choose **Report a vulnerability**. You'll get an answer as soon as possible, usually within a week.

Examples of what to report:

- a way for the app or the CLI to write to, erase or delete a volume other than the one the user chose;
- a way for another computer to reach the local NFS server (it must listen on 127.0.0.1 only);
- a way to run unexpected code through volume names, labels or replies from the network.

## Supported versions

Only the latest version on the `main` branch is supported.

## Known limits of the device

The SC101 protocol has no encryption and no real authentication: anyone on the same local network can talk to the device. This is how the hardware works and can't be fixed by this app. Keep the SC101 on a network you trust.

## Running it safely

`install.sh` only builds the code in this folder and copies the app to `~/Applications`. Read it before running it if you prefer. It needs no administrator rights and sends nothing anywhere.

---

## Italiano

Per i problemi di sicurezza **non aprire una issue pubblica**: usa la [scheda Security](https://github.com/andrea6687/SC101Manager/security) → **Report a vulnerability**, che è privata.

È supportata solo l'ultima versione su `main`. Il protocollo dell'SC101 non è cifrato e non ha una vera autenticazione: chiunque sia sulla stessa rete locale può parlare con il dispositivo, quindi tienilo su una rete di cui ti fidi. `install.sh` compila solo il codice di questa cartella e copia l'app in `~/Applications`, senza permessi da amministratore e senza inviare dati.
