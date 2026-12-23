# Security limits

[Русский](SECURITY.ru.md) · [简体中文](SECURITY.zh-CN.md)

The cage reduces the damage from an agent's mistake or curiosity. It is not a boundary against a determined attacker and does not replace a virtual machine for untrusted code.

- Apple marks `sandbox-exec` as deprecated. After a macOS update run `bash mac/test-cage.sh /Applications/VaultCage.app`.
- The agent can read everything in the vault, including its own Claude login, and change everything except the protected paths below.
- **Files that later run outside the cage are the main way out.** Git executes commands from repository settings. In the vault root VaultCage protects git settings, `.claude`, `.codex`, `.mcp.json`, `.envrc`, `CLAUDE.md`, `CLAUDE.local.md` and `AGENTS.md`. Nested projects are not protected: check their `.git/config` and `.git/hooks` before you run git there outside the cage. List more protected paths, one per line, in `~/Library/Application Support/VaultCage/cage-readonly`.
- Access to Anthropic alone lets the agent send out what it has read. A local proxy decides which sites it lets through.
- Only your servers: VaultCage changes `~/.claude/settings.json`, a marked block in `~/.zshrc`, and, with the administrator password, installs `local.vaultcage.block`: firewall rules for Anthropic's address range, a marked block in `/etc/hosts` and a system proxy script. Emptying the list removes all of it; do that before you delete the app. The hosts block is a list of known names, so a new name outside Anthropic's own addresses needs an update of VaultCage. A VPN that sets its own system proxy keeps it, and then apps have no way to Claude. `claude` in Terminal (zsh) and from VaultCage has no other connections at all, local services included, so a sandbox inside it does not start. When Claude is started by an editor or by its full path, its commands cannot reach Claude directly but can open other websites. Without the cage an agent can still ask another app, such as the browser, to open a website for it. An administrator can remove the block. Any program on this Mac can use the local port while VaultCage runs. The agent can also reach services open to your server, so use a separate account there.
- The agent can read system programs, Homebrew and parts of `/Library`.
- An open vault is an ordinary folder for every other program of the same user.
- Deleting a file in the vault does not erase older blocks of the image. To remove the data, delete the whole image and its copies. System logs, browser history and Terminal windows may still mention the session, and Anthropic keeps requests under its own policy.

Report a vulnerability through GitHub private vulnerability reporting, not in a public issue.
