# WPS 选区朗读

在 WPS 文字里选中一段内容，右键点 **朗读选区**，也可以从顶部的 **朗读 → 朗读选区** 开始。音频会从 Mac 当前的音频输出播放。

点 **朗读 → 停止** 可以中断播放。选中另一段再点朗读会切换到新选区。

需要查看进度时，点 **朗读 → 朗读进度**，在右侧面板查看播放百分比、缓存进度和当前段数。

从 **朗读 → 朗读设置** 切换语音平台、音色和语速，点 **保存设置** 后下次打开 WPS 也会沿用。每个平台会记住各自的音色和生成设置。每次朗读使用当时保存的平台和音色。

- **OpenAI** 默认用 Cedar，也可选择 Marin、Alloy 等音色。生成语速为 0.25× 至 1.50×。
- **火山引擎** 使用豆包语音合成 2.0，可选解说小明、流畅女声、Tim 或 Dacey。生成语速为 0.50× 至 2.00×。
- **微软 Azure Speech** 默认用 FrontierTechSN 的 Yunqi Dragon HD Omni，也可选 Xiaoyue 或 Andrew。生成节奏调节云端的 `cfg_scale`，范围为 1.00 至 2.00，默认 1.40。精确倍速由播放器控制。[微软 HD 语音节奏参数](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/high-definition-voices#advanced-parameter-tuning-for-dragon-hd-omni)
- **播放速度** 由 Mac 播放器调整，范围为 0.50× 至 2.00×，保存后立即生效。

首次使用火山引擎时，从 [豆包语音控制台](https://console.volcengine.com/speech/new) 的 **API Key 管理** 获取有语音合成 2.0 权限的 API Key。选中火山引擎后，在面板的 **火山引擎 API Key** 区域粘贴并点 **保存 API Key**。密钥保存在 Mac 钥匙串。

首次使用 Azure 时，从 [Azure 门户](https://portal.azure.com/) 打开支持 Dragon HD Omni 的标准版 S0 Speech 资源，在 **密钥和终结点** 查看资源密钥和区域（如 `southeastasia`）。切换到 **微软 Azure Speech** 后，在 **Azure Speech 资源配置** 保存两项凭据，再点 **保存设置**。WPS 与 FrontierTechSN 共用 Mac 钥匙串条目 `com.leoguolabs.goo.azure-speech`，在任一处配置即可共用。配置完成后，WPS 通过 [Azure Speech REST 接口](https://learn.microsoft.com/en-us/azure/ai-services/speech-service/rest-text-to-speech) 直接合成，无需登录网页。后台进程也可从 `AZURE_SPEECH_KEY` 和 `AZURE_SPEECH_REGION` 环境变量读取凭据。

每次最多朗读 20,000 个字符。较长的选区会优先沿标点或段落切分。播放前并行生成开头两小段，播放时继续在内存里预取后续音频。Mac 播放器用同一条音频流连续接播。网络较慢时，音频就绪后会自动继续。

点击朗读后，所选文字会发送给当前选中的语音平台。音频只在内存中缓冲，随本次朗读结束或停止而释放。

## 安装

需要本机的 macOS 版 WPS 文字、用于编译播放器的 Xcode 或 Command Line Tools，以及已配置 Python 虚拟环境的 FrontierTechSN。使用 OpenAI 时也需要已有的 OpenAI 凭据。安装后，本机播放服务随 macOS 登录启动。

在 Utility Toolbox 仓库根目录运行：

```sh
/usr/bin/python3 -B tools/wps-read-aloud/manage.py install
```

安装脚本默认按本机的工作区目录结构查找 FrontierTechSN。换了位置时，可在命令末尾加 `--frontier /你的路径/FrontierTechSN`。

完全退出并重新打开 WPS，进入文字文档。首次出现信任提示时，核对加载项名称 `utility-wps-read-aloud` 和本机地址 `http://127.0.0.1:13861`，确认后即可使用。

OpenAI 直接调用 FrontierTechSN 的 `personal-film-styles/bytefront-goo/starter/scripts/realtime_speech.py`，沿用 Cedar 配置的模型和钥匙串凭据。火山引擎沿用 FrontierTechSN 的解说小明和 Tim 音色，通过 [豆包语音 HTTP 单向流式接口](https://docs.volcengine.com/docs/doubao-voice/unidirectional-streaming-text-to-speech-http) 读取 PCM 音频。

## 卸载

```sh
/usr/bin/python3 -B tools/wps-read-aloud/manage.py uninstall
```

卸载会移除 WPS 注册项并关闭后台服务。重开 WPS 后，朗读选项卡消失。
