# OpenAI Read Aloud

在 macOS 版 Obsidian 1.13.0 或更新版本中，用自己的 OpenAI API Key 朗读 Markdown。插件沿用 VS Code 版的 OpenAI Realtime 合成引擎和 Mac 播放器。

## 使用

- 点笔记右上角的扬声器。有选区时读选区，没有选区时读全文。命令面板也可以单独启动「朗读选区」或「朗读全文」。
- 在源码模式或实时预览中，右键菜单会提供「朗读选区」或「朗读全文」。在阅读视图里，选中文字后右键点「阅读」。
- 在阅读视图中，将鼠标移到一级、二级或三级标题上，再点「朗读本节」。也可用 Tab 聚焦按钮，再按 Enter。朗读包括当前标题和子标题，在下一个同级或更高层级的标题前结束。
- 底部状态栏显示播放与缓冲进度，并提供暂停、继续和停止按钮。合成时也可暂停。选择新内容开始朗读，会结束上一次朗读。
- 在社区插件设置或命令面板打开「朗读设置」。默认音色是 Cedar。音色和合成语速从下次朗读开始生效，播放速度立即生效。

插件优先使用通过「设置 OpenAI API Key」保存到 Obsidian 本机密钥存储的密钥，其次使用 Obsidian 进程的 `OPENAI_API_KEY`，最后尝试现有 WPS 朗读使用的 macOS 钥匙串条目。首次找不到密钥时会弹出密码输入框。

每次最多朗读 20,000 个字符。点击朗读会把本次文字发送至 OpenAI Realtime，使用个人 API 额度。长文按段预取，音频在内存中缓冲，通过 Mac 当前的音频输出播放。笔记全文会略过 YAML 属性和常见 Obsidian 注释，并朗读内部链接的别名或标题。

## 安装

解压与 Mac 架构对应的 ZIP，把整个 `leo-read-aloud` 文件夹放到目标库的 `.obsidian/plugins/` 下。在 Obsidian 的「第三方插件」中刷新列表，启用 **OpenAI Read Aloud**。播放器需要 `/usr/bin/python3`（3.9+），可通过 Xcode Command Line Tools 安装。

## 构建与端到端测试

需要 Node.js 22+、pnpm 11、Swift 编译器和 FrontierTechSN 的 Cedar 配置及 Realtime 适配器。安装依赖后，从本目录执行以下命令。

```sh
pnpm install --frozen-lockfile
pnpm run build /你的工作区/FrontierTechSN
pnpm run test:e2e
```

省略构建路径时，脚本会在与本仓库同级的工作区目录中查找 `IslaProject/FrontierTechSN`。ZIP 和可直接安装的插件文件夹都在 `dist/`。

端到端测试会解压 ZIP，启动独立的 Obsidian 实例和临时库，只向 OpenAI 发送测试笔记里的示例文字。运行前请确保现有 macOS 钥匙串条目或环境变量含有可用的 Realtime 密钥。测试会实际合成并使用 Mac 音频输出播放。默认使用 `/Applications/Obsidian.app`，可用 `OBSIDIAN_APP` 指定其他安装位置，或用 `OBSIDIAN_UPDATE_ASAR` 指定本机已下载的 Obsidian 更新包。
