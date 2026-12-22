# VaultCage

[Русский](README.ru.md) · [Security limits](SECURITY.md) · [Changelog](CHANGELOG.md)

**Run Claude Code in a cage inside an encrypted vault, from the macOS menu bar.**

A coding agent runs with your permissions. It can read your SSH keys, browser data and every other project on the Mac. VaultCage gives it one encrypted folder and closes the rest.

- **Cage.** Claude sees only the vault. macOS denies access to the rest of your home folder, the keychain, other apps and other local services.
- **Vault.** Files, chat history and the Claude login live in an AES-256 disk image. It locks by timer, on screen lock, on sleep and when you close the lid.
- **Internet switch.** With a local proxy, only that proxy is reachable by default. The switch opens other websites.
- **No account, telemetry or third-party packages.** Go standard library, Swift and tools built into macOS.

> Early preview. The interface is in Russian for now. Apple Silicon, macOS 14 or newer.

## Install

1. Install [Claude Code](https://code.claude.com/docs).
2. Download the ZIP from Releases, unpack it and move `VaultCage.app` to Applications.
3. The build is not notarized by Apple. If macOS blocks it, build it yourself: `sh build.sh`.

## Use

1. Click the lock in the menu bar and create a vault (**Создать новое…**). Write the password down: it cannot be recovered.
2. Choose **Запустить Claude в клетке** (Run Claude in the cage).
3. Log in to Claude once: open the link in a browser and paste the code into Terminal. The login stays in the vault.
4. Choose **Заблокировать** (Lock) when you finish.

Closing the lid disconnects the vault by force, even if it is busy, so unsaved work may be lost. The timer and screen lock leave a busy vault open and try again.

## What the cage allows

| Allowed | Denied |
|---|---|
| Read and write files in the vault | The rest of your home folder |
| git, Python, Node, Homebrew tools | Keychain, SSH keys, other disks |
| Claude through your proxy, or directly | Other apps, AppleScript, launchd, other Terminal windows |
| Websites, when internet is on | Other services on this Mac, incoming connections |

The cage uses `sandbox-exec` with a deny-by-default profile: [mac/cage.sb](mac/cage.sb). It is short, so read it before you trust it. `build.sh` runs [escape attempts](mac/test-cage.sh) against a throwaway vault. Most forbidden actions are first shown to work outside the cage, so a broken test cannot pass as a denial.

## Good to know

- Without a local proxy Claude needs direct access, so ports 80 and 443 are open to every site. Terminal warns you and asks first.
- Your usual Claude settings, hooks, MCP servers and memory do not enter the cage.
- The agent can read and change almost everything in the vault. Do not keep unrelated secrets there.
- The model still receives what the agent reads. Anthropic stores requests under its own policy.
- Codex starts from the menu without the cage.

Read [SECURITY.md](SECURITY.md) before you rely on it.

## Build

```sh
sh build.sh
```

Needs Go 1.24+ and the Xcode command line tools. The result is in `dist/`.

## Similar projects

[sandbox-runtime](https://github.com/anthropics/sandbox-runtime), [agent-safehouse](https://github.com/eugene1g/agent-safehouse) and [sandvault](https://github.com/webcoyote/sandvault) isolate agents from the command line. VaultCage adds an encrypted vault, automatic locking and a menu.

## License

[Apache-2.0](LICENSE)
