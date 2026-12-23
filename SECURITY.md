# Security limits

[Русский](SECURITY.ru.md) · [简体中文](SECURITY.zh-CN.md)

The cage reduces the damage from an agent's mistake or curiosity. It is not a boundary against a determined attacker and does not replace a virtual machine for untrusted code.

- Apple marks `sandbox-exec` as deprecated. After a macOS update run `bash mac/test-cage.sh /Applications/VaultCage.app`.
- The agent can read everything in the vault, including its own Claude login, and change everything except the protected paths below.
- **Files that later run outside the cage are the main way out.** Git executes commands from repository settings. In the vault root VaultCage protects git settings, `.claude`, `.codex`, `.mcp.json`, `.envrc`, `CLAUDE.md`, `CLAUDE.local.md` and `AGENTS.md`. Nested projects are not protected: check their `.git/config` and `.git/hooks` before you run git there outside the cage. List more protected paths, one per line, in `~/Library/Application Support/VaultCage/cage-readonly`.
- Access to Anthropic alone lets the agent send out what it has read. A local proxy decides which sites it lets through.
- Your own servers: the limit covers Claude started from VaultCage and the programs it starts, with or without the cage. `claude` typed in an ordinary Terminal window and Codex are not limited. Without the cage an agent can still ask another app, such as the browser or launchd, to connect for it; the cage closes that too. Websites see the address of your server. With internet on, the agent can also reach services open to that server, so use a separate account there.
- The agent can read system programs, Homebrew and parts of `/Library`.
- An open vault is an ordinary folder for every other program of the same user.
- Deleting a file in the vault does not erase older blocks of the image. To remove the data, delete the whole image and its copies. System logs, browser history and Terminal windows may still mention the session, and Anthropic keeps requests under its own policy.

Report a vulnerability through GitHub private vulnerability reporting, not in a public issue.
