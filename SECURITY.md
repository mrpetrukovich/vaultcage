# Security limits / Границы защиты

## English

The cage reduces the damage from an agent's mistake or curiosity. It is not a boundary against a determined attacker and does not replace a virtual machine for untrusted code.

- Apple marks `sandbox-exec` as deprecated. After a macOS update run `bash mac/test-cage.sh /Applications/VaultCage.app`.
- The agent can read everything in the vault, including its own Claude login, and change everything except the protected paths below.
- **Files that later run outside the cage are the main way out.** Git executes commands from repository settings. In the vault root VaultCage protects git settings, `.claude`, `.codex`, `.mcp.json`, `.envrc`, `CLAUDE.md`, `CLAUDE.local.md` and `AGENTS.md`. Nested projects are not protected: check their `.git/config` and `.git/hooks` before you run git there outside the cage. List more protected paths, one per line, in `~/Library/Application Support/VaultCage/cage-readonly`.
- Access to Anthropic alone lets the agent send out what it has read. A local proxy decides which sites it lets through.
- The agent can read system programs, Homebrew and parts of `/Library`.
- An open vault is an ordinary folder for every other program of the same user.
- Deleting a file in the vault does not erase older blocks of the image. To remove the data, delete the whole image and its copies. System logs, browser history and Terminal windows may still mention the session, and Anthropic keeps requests under its own policy.

Report a vulnerability through GitHub private vulnerability reporting, not in a public issue.

## Русский

Клетка снижает ущерб от ошибки или любопытства агента. Она не рассчитана на целевой взлом и не заменяет виртуальную машину для недоверенного кода.

- Apple считает `sandbox-exec` устаревшей командой. После обновления macOS запустите `bash mac/test-cage.sh /Applications/VaultCage.app`.
- Агент может прочитать всё в хранилище, включая собственный вход в Claude, и изменить всё, кроме защищённых путей из следующего пункта.
- **Главный путь наружу — файлы, которые потом запустят вне клетки.** Git выполняет команды из настроек репозитория. В корне хранилища защищены настройки git, `.claude`, `.codex`, `.mcp.json`, `.envrc`, `CLAUDE.md`, `CLAUDE.local.md` и `AGENTS.md`. Вложенные проекты не защищены: проверьте в них `.git/config` и `.git/hooks`, прежде чем запускать git вне клетки. Другие пути перечислите построчно в `~/Library/Application Support/VaultCage/cage-readonly`.
- Доступа к Anthropic достаточно, чтобы передать прочитанное. Какие сайты открыты через локальный прокси, решает сам прокси.
- Агенту видны системные программы, Homebrew и часть `/Library`.
- Открытое хранилище — обычная папка для остальных программ того же пользователя.
- Удаление файла не стирает прежние блоки образа. Чтобы убрать данные, удалите весь образ и его копии. Упоминания сеанса могут остаться в системном журнале, истории браузера и окне Terminal, а запросы хранятся у Anthropic по её правилам.

Об уязвимости сообщите через закрытую форму GitHub, а не в открытом обсуждении.
