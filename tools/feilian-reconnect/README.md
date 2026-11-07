# 飞连自动重连

macOS 菜单栏工具。检查飞连概览页的 VPN 开关，在连续两次明确断开后，通过正常界面点击连接。
不会主动断开 VPN，不修改公司会话策略，也不读取密码或绕过认证。四小时到期仍可能短暂断线。

## 环境

- 运行：Apple Silicon Mac，macOS 13 或更新版本。
- 已实测的飞连客户端：3.1.14。
- 构建：Xcode Command Line Tools 或 Xcode，含 Swift 编译器、`pkgbuild`、`codesign`。

## 构建与打包

```sh
./scripts/build.sh
./scripts/package.sh
```

应用生成在 `build.noindex/飞连自动重连.app`，安装包生成在 `dist/飞连自动重连-1.2-AppleSilicon.pkg`。
构建目录使用 `.noindex` 后缀，避免 Spotlight 把编译副本作为另一个应用列出。保留 Applications 中的正式版即可，备份建议使用 ZIP 或 PKG。
安装包仅安装应用到 `/Applications`；辅助功能授权和自动重连开关由使用者设置。
当前为本地构建、临时签名版本，没有 Apple Developer ID 签名和公证。此安装包面向自用；对外分发应使用自己的开发者证书签名并公证。

## 使用

1. 安装后从 Applications 打开“飞连自动重连”。
2. 点击“打开辅助功能设置”，在 macOS 中允许这个程序。
3. 保持飞连已登录，窗口留在 Overview／概览页，可以放在后台。
4. 确认程序显示“VPN 已连接”后，点击“开启自动重连”。该选择会保留到下次启动。
5. 菜单栏提供状态窗口、只读检查、暂停、日志和退出入口。退出不会断开 VPN。

重新编译可能使原辅助功能授权失效。需要时，在系统设置中移除旧条目，再添加 `/Applications/飞连自动重连.app`。

## 登录启动

安装到 `/Applications` 后，为当前 macOS 用户运行：

```sh
./scripts/enable-login-start.sh
```

这是用户登录后的启动项，不是登录前的系统服务。登录时在后台启动，不弹出状态窗口；不会自动登录飞连，也不会阻止电脑睡眠。

关闭登录启动：

```sh
./scripts/disable-login-start.sh
```

删除本工具时，先退出程序并关闭登录启动，再将 Applications 中的程序移到废纸篓。

## 日志与行为

日志：`~/Library/Logs/FeilianReconnect/reconnect.log`，只记录状态与重试结果，最多约 256 KiB。
用户启动项：`~/Library/LaunchAgents/local.guoliang.feilian-reconnect.plist`。

- 每 10 秒检查一次，连续两次确认断开，并在点击前复核。
- 优先解析开关状态值；状态值缺失时解析开关本身的 On/Off 文本。
- 状态值与文字冲突、界面未匹配、开关不可操作时等待。
- 同次断线最多 3 次尝试，每次至少相隔 60 秒；稳定恢复 30 秒后重置。
- 手动断开也会触发重连；希望保持断开时先暂停本工具。
- 权限不足、飞连退出、窗口关闭、身份认证或休眠会影响运行。

## 验证

`build.sh` 会运行不操作 UI 的离线自检，覆盖状态值缺失、文字冲突、禁用开关、冷却和重试上限。
在实际设备日志中已确认一次“断开 → 发起连接 → 恢复连接”成功。打包和安装过程不主动断开 VPN 测试。

## 版本

- 1.2：标准用户日志目录、后台登录启动、可安装 PKG、macOS 13 最低部署目标。
- 1.1：兼容状态值缺失时的 On/Off 文字，增加状态窗口并记住用户模式。
