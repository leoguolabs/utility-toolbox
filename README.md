# Utility Toolbox

English | [简体中文](README.zh-CN.md)

A collection of independent utilities. Each tool has its own directory, source code, build scripts, and instructions.

| Tool | Purpose | Platform |
| --- | --- | --- |
| [Feilian Reconnect](tools/feilian-reconnect/) | Detect a disconnected Feilian VPN and reconnect through its normal interface | macOS 13+ / Apple Silicon |
| [WPS Read Aloud](tools/wps-read-aloud/) | Read selected text in WPS Writer using FrontierTechSN's OpenAI speech setup | macOS / WPS Writer |
| [VS Code Read Aloud](tools/vscode-read-aloud/) | Read selections or entire Markdown and other text documents using your own OpenAI API key | macOS / VS Code |
| [Obsidian Read Aloud](tools/obsidian-read-aloud/) | Read Markdown notes, selections, and sections using OpenAI | macOS / Obsidian |
| [Agent Marks](tools/obsidian-agent-marks/) | Collect comments across Obsidian notes and copy them for an AI agent | Obsidian desktop |

Agent Marks is a [separate repository](https://github.com/leoguolabs/obsidian-agent-marks) tracked as a submodule. After cloning, run `git submodule update --init --recursive` to fetch its pinned version.

## Repository layout

Place new tools in `tools/<tool-name>/`. Each directory should contain a README, source code, and any required build scripts. Generated applications, installation packages, logs, and local configuration are not committed to Git.
