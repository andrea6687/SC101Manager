# Contributing

🇮🇹 Italiano più sotto.

Thanks for helping! Reports from other SC101 owners are the most useful contribution: every device, firmware and network is a little different.

## Reporting a bug

Open an [issue](https://github.com/andrea6687/SC101Manager/issues/new/choose) with the bug template and include:

- your macOS version and Mac (Apple Silicon or Intel);
- the SC101 model and firmware (`sc101 info` shows it);
- Wi-Fi or Ethernet;
- what you did and the full output of `sc101 info` or the app's status line.

Remove anything private before posting.

## Suggesting an idea

Open an issue with the feature template and explain the problem you want to solve, not only the solution.

## Sending code

1. Open an issue first for anything bigger than a small fix, so we can agree on the approach.
2. **Protect user data.** Never write to a volume the user didn't choose. Anything that erases or deletes must ask first. New commands found by reverse engineering must be tested on a throwaway volume, and the pull request must say how.
3. Run `swift build` and `swift test`. If you have a device, also `SC101_LIVE=1 swift test` with a 1 GiB volume labelled `test` (the live tests write only there).
4. The app's interface is in Italian; keep new text consistent with it.
5. Update both READMEs if the behavior changes.

## Scope

In scope: using SC101 / Z-SAN storage on macOS. Out of scope: anything that bypasses another person's device or data.

---

## Italiano

Grazie per l'aiuto! Le segnalazioni di altri proprietari di SC101 sono il contributo più utile.

- **Problema:** apri una [issue](https://github.com/andrea6687/SC101Manager/issues/new/choose) con il modello "bug" indicando versione di macOS, modello e firmware dell'SC101 (`sc101 info`), Wi-Fi o Ethernet, cosa hai fatto e l'output completo (togli eventuali dati privati).
- **Idea:** apri una issue con il modello "feature" e spiega il problema da risolvere.
- **Codice:** per modifiche non piccole apri prima una issue. Non scrivere mai su un volume che l'utente non ha scelto, chiedi sempre conferma prima di cancellare, prova i comandi nuovi su un volume di prova. Esegui `swift build` e `swift test` e aggiorna entrambi i README se cambia il comportamento.
