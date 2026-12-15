# Agent Marks

在 Obsidian 桌面版中跨笔记收集问题和修改意见，一次复制给 AI Agent。插件不联网，也不会改写笔记。

1. 在 Markdown 阅读或编辑视图中用鼠标选中文字，点击浮动的「标记」。两种视图都能使用“标记选中文字”命令，编辑模式还可通过右键菜单添加标记。
2. 填写批注。点「保存」继续收集，最后一条点「保存并复制全部」或按 ⌘ Enter（Windows 用 Ctrl Enter）。
3. 在 AI Agent 输入框中粘贴。点击底部「AI 标记」可编辑、移除、清空或再次复制。

## 位置和隐私

路径以当前库为根目录。L5:C5–L5:C10 表示第 5 行第 5 列起，到第 10 列之前为止。列按编辑器的 UTF-16 单元计算。记录保留标记时的原文和行列，后续编辑不会自动移动位置。阅读视图支持跨段、链接、粗体和表格。遇到无法精确匹配的渲染内容，仍可直接标记，插件会保留可见选文并注明所在段落或“按选文定位”。

复制后仍保留标记。原文、路径和批注会写入库的 .obsidian/plugins/agent-marks/data.json。如果库使用 Git 或同步服务，注意排除该文件。分享前请检查标记列表。

## 安装与测试

将 main.js、manifest.json、styles.css 放入库的 .obsidian/plugins/agent-marks/，在第三方插件列表刷新并启用 Agent Marks。运行插件无需安装依赖。

在 macOS 安装 Obsidian 后，执行以下命令测试。默认创建临时库并启动独立的 Obsidian 进程，会覆盖系统剪贴板。

```sh
pnpm install --frozen-lockfile
pnpm test:e2e
```

指定已有库时，先安装相同版本并确保标记列表为空。测试会打开临时笔记，可能更新最近访问记录。可通过 OBSIDIAN_UPDATE_ASAR 指定本机已安装的 Obsidian 更新包。

```sh
OBSIDIAN_TEST_VAULT="/path/to/vault" pnpm test:e2e
```
