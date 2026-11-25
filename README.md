# Utility Toolbox · 杂活工具集

独立小工具的集合。每个工具都有自己的目录、源码、构建脚本和使用说明。

| 工具 | 用途 | 平台 |
| --- | --- | --- |
| [飞连自动重连](tools/feilian-reconnect/) | 检测飞连断线，通过正常界面发起重连 | macOS 13+ / Apple Silicon |
| [WPS 选区朗读](tools/wps-read-aloud/) | 一键用 FrontierTechSN 的 OpenAI 语音朗读 WPS 文字选区 | macOS / WPS 文字 |

## 目录约定

新工具放在 `tools/<tool-name>/`。每个目录应包含 README、源代码，以及需要的构建脚本。
生成的程序、安装包、运行日志和本机配置不提交到 Git。
