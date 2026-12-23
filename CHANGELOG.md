# Changelog

## 0.3.0

- Only your servers: with a list in “Servers…”, Claude on this Mac has no other way out. The direct route to Claude is closed for every program (firewall, names and system proxy), and `claude` in Terminal or from VaultCage has no other connections at all, together with the programs it runs. The next server takes over when one is gone. If none answers or VaultCage is closed, there is no network and no direct route.
- VaultCage starts at login after its first launch from Applications. Turn this off in System Settings → General → Login Items.
- Fixed: closing the lid for a few seconds, before the Mac slept, could leave the vault open.
- Fixed: a program that keeps the vault busy only through a socket is now found and named.

## 0.2.0

- Interface, README and security notes in English, Russian and Chinese. The language follows the Mac.
- Run Claude in the Cage is now the first agent item in the menu. Items that start an agent without the cage say so.
- Fixed: a vault reopened too quickly could stay blocked by an empty macOS marker file.
- Fixed: the menu showed “A check is needed” after a new vault was created but not opened.
- Texts are in one file, `strings.json`. A test checks that every text has all translations.

## 0.1.0

First public preview: encrypted vault, automatic locking, Claude Code in a cage.
