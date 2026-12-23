# VaultCage

[English](README.md) · [Русский](README.ru.md) · [安全边界](SECURITY.zh-CN.md) · [更新日志](CHANGELOG.md) · [文章](docs/article.zh-CN.md)

**一个存放项目的加密保险库，加上一个把 Claude Code 关在里面的笼子。适用于 macOS，从菜单栏使用。**

<img src="docs/cage-zh.png" alt="在笼子中运行 Claude 的窗口" width="300">

编程智能体以您的权限运行。它可以读取您的 SSH 密钥、浏览器数据以及 Mac 上的所有其他项目，而它的对话记录和登录信息以普通文件的形式留在磁盘上。VaultCage 把项目、对话记录和登录信息放进同一个加密磁盘映像，并让 Claude 看不到其他任何内容。

- **保险库。** 采用 AES-256 加密的磁盘映像，打开后就是一个文件夹。锁定后，没有密码就无法读取。可按定时器、锁屏、睡眠或合上盖子自动锁定。
- **笼子。** Claude 只能看到已打开的保险库。macOS 会阻止它访问个人文件夹的其余部分、钥匙串、其他应用和其他本地服务。
- **联网开关。** 如果配置了本地代理服务器，默认只能访问该代理。打开开关后才能访问其他网站。
- **只走您的服务器。** 在“服务器…”中填写后，这台 Mac 上的 Claude 就没有其他出口。到 Claude 及其使用统计的直连对所有程序关闭：Claude Code、Claude 应用、浏览器和编辑器只能通过您的服务器访问。对于在终端（zsh）中或从 VaultCage 启动的 `claude`，macOS 还会关闭所有其他连接，包括它运行的程序的连接。第一个是主服务器，其余为备用。如果都没有响应或 VaultCage 已退出，则没有网络，而不会直连。使用 SSH 密钥登录；macOS 只询问一次管理员密码。
- **无需账户，没有遥测，不使用第三方库。** 只用 Go 标准库、Swift 和 macOS 自带工具，无需下载虚拟机。

> 早期预览版。需要 Apple 芯片的 Mac 和 macOS 14 或更高版本。界面支持中文、英文和俄文，跟随 Mac 的语言设置。

## 安装

1. 安装 [Claude Code](https://code.claude.com/docs)。
2. 从 Releases 下载 ZIP，解压后将 `VaultCage.app` 移到“应用程序”。
3. 该版本未经 Apple 公证。如果 macOS 阻止运行，请自行构建：`sh build.sh`。

## 使用

1. 点按菜单栏中的锁形图标，选择“新建…”。请记下密码：密码无法找回。
2. 选择“在笼子中运行 Claude”。
3. 登录一次 Claude：在浏览器中打开链接，再把代码粘贴到终端。登录信息会留在保险库内。
4. 工作结束后选择“锁定”。

合上盖子时，即使保险库正在使用也会被强制断开，未保存的内容可能丢失。定时器和锁屏不会强制断开正在使用的保险库，而是稍后重试。

## 笼子的权限

| 允许 | 禁止 |
|---|---|
| 读写保险库中的文件 | 个人文件夹的其余部分 |
| git、Python、Node、Homebrew 工具 | 钥匙串、SSH 密钥、其他磁盘 |
| Claude 通过您的代理服务器或直接联网 | 其他应用、AppleScript、launchd、其他终端窗口 |
| 开启联网后访问网站 | 本机的其他服务、传入连接 |

笼子使用默认拒绝的 `sandbox-exec` 配置：[mac/cage.sb](mac/cage.sb)。文件很短，信任它之前请先读一遍。`build.sh` 会在一次性保险库上运行[逃逸测试](mac/test-cage.sh)。大多数被禁止的操作会先在笼子外成功执行一次，以免把测试故障误认为拦截成功。

## 注意事项

- 没有本地代理服务器时，Claude 需要直接联网，因此 80 和 443 端口会对所有网站开放。终端会先提示并请您确认。
- 您平常的 Claude 设置、hooks、MCP 服务器和记忆不会进入笼子。
- 智能体几乎可以读取和修改保险库中的所有内容。请不要在里面存放无关的机密。
- 智能体读取的内容仍会发送给模型。Anthropic 按其自身政策保存请求。
- Claude Code 和 Codex 也可以不使用笼子启动，菜单中会明确标出。

正式使用前请阅读 [SECURITY.zh-CN.md](SECURITY.zh-CN.md)。

## 构建

需要 Go 1.24+ 和 Xcode 命令行工具。运行 `sh build.sh`，结果位于 `dist/`。所有界面文字都在 [strings.json](strings.json) 中，欢迎修正翻译或添加新语言。

## 类似项目

- [sandbox-runtime](https://github.com/anthropics/sandbox-runtime)、[agent-safehouse](https://github.com/eugene1g/agent-safehouse) 和 [sandvault](https://github.com/webcoyote/sandvault) 通过命令行隔离智能体。
- [Claude-Cage](https://github.com/Lee-xeo/Claude-Cage) 在 macOS、Windows 和 Linux 上的 Linux 虚拟机中运行 Claude。虚拟机的隔离更强，但其文档说明它不会加密项目文件或整个虚拟磁盘。

VaultCage 是一个小巧的原生应用，提供加密保险库和自动锁定。

## 许可证

[Apache-2.0](LICENSE)。本项目与 Anthropic 无关。
