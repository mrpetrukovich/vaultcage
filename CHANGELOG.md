# Changelog

## 0.3.0

- Your own servers: with a list in “Servers…”, Claude and every program it starts reach the network only through your servers over SSH, in the cage and without it. The next server takes over when one is gone. If none answers, there is no network and no direct route.

## 0.2.0

- Interface, README and security notes in English, Russian and Chinese. The language follows the Mac.
- Run Claude in the Cage is now the first agent item in the menu. Items that start an agent without the cage say so.
- Fixed: a vault reopened too quickly could stay blocked by an empty macOS marker file.
- Fixed: the menu showed “A check is needed” after a new vault was created but not opened.
- Texts are in one file, `strings.json`. A test checks that every text has all translations.

## 0.1.0

First public preview: encrypted vault, automatic locking, Claude Code in a cage.
