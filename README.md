# VaultCage

[Русский](README.ru.md) · [简体中文](README.zh-CN.md) · [Security limits](SECURITY.md) · [Changelog](CHANGELOG.md) · [Why I built it](docs/article.md)

**An encrypted vault for your projects, and a cage that keeps Claude Code inside it. For macOS, from the menu bar.**

<img src="docs/cage-en.png" alt="The window that starts Claude in the cage" width="300">

A coding agent runs with your permissions. It can read your SSH keys, browser data and every other project on the Mac. Its chat history and login stay on the disk as ordinary files. VaultCage puts the project, the history and the login into one encrypted disk image and lets Claude see nothing else.

- **Vault.** An AES-256 disk image that opens as a folder. When it is locked, nobody can read it without the password. It locks by timer, on screen lock, on sleep and when you close the lid.
- **Cage.** Claude sees only the open vault. macOS denies access to the rest of your home folder, the keychain, other apps and other local services.
- **Internet switch.** With a local proxy, only that proxy is reachable by default. The switch opens other websites.
- **Only your servers.** Enter them in “Servers…”, and Claude on this Mac has no other way out. The direct route to Claude and its usage statistics is closed for every program: Claude Code, the Claude app, browsers and editors reach it only through your servers. For `claude` in Terminal (zsh) or from VaultCage, macOS closes every other connection too, including those of the programs it runs. The first server is the main one, the others are the reserve. If none answers or VaultCage is closed, there is no network instead of a direct connection. Login is by SSH key; macOS asks for the administrator password once.
- **No account, telemetry or third-party packages.** Go standard library, Swift and tools built into macOS. No virtual machine to download.

> Early preview. Apple Silicon, macOS 14 or newer. The interface is in English, Russian and Chinese and follows the language of your Mac.

## Install

1. Install [Claude Code](https://code.claude.com/docs).
2. Download the ZIP from Releases, unpack it and move `VaultCage.app` to Applications.
3. The build is not notarized by Apple. If macOS blocks it, build it yourself: `sh build.sh`.

## Use

1. Click the lock in the menu bar and choose **Create New…**. Write the password down: it cannot be recovered.
2. Choose **Run Claude in the Cage**.
3. Log in to Claude once: open the link in a browser and paste the code into Terminal. The login stays in the vault.
4. Choose **Lock** when you finish.

Closing the lid disconnects the vault by force, even if it is in use, so unsaved work may be lost. The timer and screen lock leave a vault in use open and try again.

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
- Claude Code and Codex can also start without the cage. The menu says so.

Read [SECURITY.md](SECURITY.md) before you rely on it.

## Build

```sh
sh build.sh
```

Needs Go 1.24+ and the Xcode command line tools. The result is in `dist/`. All interface texts are in [strings.json](strings.json): corrections and new languages are welcome.

## Similar projects

- [sandbox-runtime](https://github.com/anthropics/sandbox-runtime), [agent-safehouse](https://github.com/eugene1g/agent-safehouse) and [sandvault](https://github.com/webcoyote/sandvault) isolate agents from the command line.
- [Claude-Cage](https://github.com/Lee-xeo/Claude-Cage) runs Claude in a Linux virtual machine on macOS, Windows and Linux. A virtual machine is a stronger boundary, but its documentation says that it does not encrypt project files or the whole virtual disk.

VaultCage is a small native app that adds an encrypted vault and automatic locking.

## License

[Apache-2.0](LICENSE). Not affiliated with Anthropic.
