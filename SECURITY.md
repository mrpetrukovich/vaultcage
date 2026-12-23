# Security limits

[Русский](SECURITY.ru.md) · [简体中文](SECURITY.zh-CN.md)

The cage reduces the damage from an agent's mistake or curiosity. It is not a boundary against a determined attacker and does not replace a virtual machine for untrusted code.

- Apple marks `sandbox-exec` as deprecated. After a macOS update run `bash mac/test-cage.sh /Applications/VaultCage.app`.
- The agent can read everything in the vault, including its own Claude login, and change everything except the protected paths below.
- **Files that later run outside the cage are the main way out.** Git executes commands from repository settings. In the vault root VaultCage protects git settings, `.claude`, `.codex`, `.mcp.json`, `.envrc`, `CLAUDE.md`, `CLAUDE.local.md` and `AGENTS.md`. Nested projects are not protected: check their `.git/config` and `.git/hooks` before you run git there outside the cage. List more protected paths, one per line, in `~/Library/Application Support/VaultCage/cage-readonly`.
- Access to Anthropic alone lets the agent send out what it has read. A local proxy decides which sites it lets through.
- Only your servers: VaultCage writes a proxy address into `~/.claude/settings.json` and a marked block with a `claude` function into `~/.zshrc`. Emptying the list removes both. In Terminal (zsh) and from VaultCage, macOS denies every other connection to Claude and to the programs it starts, local services included, so a sandbox inside it does not start. Claude started another way, for example by an editor or by its full path, still uses only the proxy, but a command that ignores proxies could connect directly. Codex and the Claude desktop app are not covered. Without the cage an agent can still ask another app, such as the browser or launchd, to connect for it; the cage closes that too. Any program on this Mac can use the local port while VaultCage runs. The agent can also reach services open to your server, so use a separate account there.
- The agent can read system programs, Homebrew and parts of `/Library`.
- An open vault is an ordinary folder for every other program of the same user.
- Deleting a file in the vault does not erase older blocks of the image. To remove the data, delete the whole image and its copies. System logs, browser history and Terminal windows may still mention the session, and Anthropic keeps requests under its own policy.

Report a vulnerability through GitHub private vulnerability reporting, not in a public issue.
