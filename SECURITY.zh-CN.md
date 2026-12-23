# 安全边界

[English](SECURITY.md) · [Русский](SECURITY.ru.md)

笼子可以减轻智能体出错或过度好奇造成的损失。它不是针对蓄意攻击者的安全边界，也不能代替虚拟机来运行不受信任的代码。

- Apple 已将 `sandbox-exec` 标记为弃用。更新 macOS 后，请运行 `bash mac/test-cage.sh /Applications/VaultCage.app`。
- 智能体可以读取保险库中的所有内容，包括它自己的 Claude 登录信息，也可以修改除下述受保护路径以外的所有内容。
- **最主要的逃逸途径，是之后会在笼子外运行的文件。** Git 会执行仓库设置中的命令。在保险库根目录中，VaultCage 会保护 git 设置、`.claude`、`.codex`、`.mcp.json`、`.envrc`、`CLAUDE.md`、`CLAUDE.local.md` 和 `AGENTS.md`。嵌套的项目不受保护：在笼子外对它们运行 git 之前，请先检查其中的 `.git/config` 和 `.git/hooks`。其他需要保护的路径可以逐行写入 `~/Library/Application Support/VaultCage/cage-readonly`。
- 仅凭对 Anthropic 的访问，智能体就能把读到的内容发送出去。通过本地代理服务器可以访问哪些网站，由该代理决定。
- 自己的服务器：此限制适用于从 VaultCage 启动的 Claude 及其启动的程序，无论是否在笼中。在普通终端窗口中输入的 `claude` 以及 Codex 不受限制。不在笼中时，代理仍可让其他应用（例如浏览器或 launchd）代为联网；笼子会关闭这条路径。网站看到的是您服务器的地址。开启互联网后，代理还能访问对该服务器开放的服务，因此请在服务器上使用单独的账户。
- 智能体可以读取系统程序、Homebrew 和 `/Library` 的部分内容。
- 对同一用户的其他程序来说，打开的保险库就是一个普通文件夹。
- 删除保险库中的文件不会清除映像中的旧数据块。要清除数据，请删除整个映像及其所有副本。系统日志、浏览器历史记录和终端窗口中仍可能留有会话痕迹，Anthropic 也会按其自身政策保存请求。

请通过 GitHub 的私密漏洞报告功能报告漏洞，不要使用公开的 issue。
