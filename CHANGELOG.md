# Changelog

## 0.3.0

- Your own servers: with a list in “Servers…”, every Claude Code on this Mac reaches the network only through your servers over SSH. The next server takes over when one is gone. If none answers or VaultCage is closed, Claude has no network and does not go direct. For Claude started from VaultCage, macOS also denies every other route to the programs it runs.
- Fixed: a program that keeps the vault busy only through a socket is now found and named.

## 0.2.0

- Interface, README and security notes in English, Russian and Chinese. The language follows the Mac.
- Run Claude in the Cage is now the first agent item in the menu. Items that start an agent without the cage say so.
- Fixed: a vault reopened too quickly could stay blocked by an empty macOS marker file.
- Fixed: the menu showed “A check is needed” after a new vault was created but not opened.
- Texts are in one file, `strings.json`. A test checks that every text has all translations.

## 0.1.0

First public preview: encrypted vault, automatic locking, Claude Code in a cage.
