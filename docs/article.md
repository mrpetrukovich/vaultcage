# A vault and a cage for Claude Code: an encrypted disk that hides the rest of your Mac from the agent

[Русский](article.ru.md) · [简体中文](article.zh-CN.md) · [About the app](../README.md)

This is an encrypted folder on a Mac that you can put an AI agent into. While it is locked, nobody can read it without the password. While it is open, the agent works inside and the rest of the Mac is closed to it.

You do not have to lock it by hand. Close the lid and the folder locks. Walk away and it locks itself after 5, 15, 30 or 60 minutes. The same happens on screen lock and on sleep. You turn automatic locking on at the first start, and it works while the app is running.

## Why I wanted this

An agent runs with my permissions. It can read my keys, documents and every other project. Its chat history and login stay on the disk as ordinary files. The cage solves the first problem and encryption solves the second.

## The vault

The project, the history and the Claude login live in an encrypted disk image. FileVault encrypts the disk too, but it is open once you log in. The vault locks separately.

If the agent is still working, the timer does not interrupt it: the folder locks when it is free. Closing the lid locks it by force, and unsaved work may be lost. In return, a closed laptop is never left with an open vault.

## The cage

It is built on `sandbox-exec` from macOS, and everything that is not allowed is denied. Claude sees the vault, system programs and the route to the model. With a local proxy, the rest of the internet is a separate switch. Without one, all websites are open, and the app warns you about it.

## Why both

A cage without a vault leaves the history readable on the disk. A vault without a cage shows the agent the whole Mac. Together they make one place where the agent works and which locks as a whole.

## How I tested it

Most forbidden actions first run outside the cage and must succeed. Then the same action must fail inside.

After that another model reviewed the code and found three holes: running a command through git settings, reading a neighbouring Terminal window, and reaching the local network. They are closed, and each has a test. In nested projects you still have to check git settings yourself.

## What it does not do

- It does not stop a determined attacker. Use a virtual machine for malicious code.
- The agent can read and change almost everything inside the vault.
- It is not a "no traces" mode: the system log still mentions the session, and Anthropic stores requests under its own policy.

It needs Apple Silicon and macOS 14 or newer. The app and the code: [VaultCage](../README.md). If you find a way out of the cage, [report it privately](../SECURITY.md).
