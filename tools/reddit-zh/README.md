# Reddit 中文阅读

在 Chrome 扩展管理页用「加载已解压的扩展程序」选择本目录。打开扩展设置，填入仅供本人使用的 OpenAI API 密钥，点击「测试并保存」。测试会向 Responses API 发送一条英文问候。安装前已经打开的 Reddit 页面需要刷新一次。

扩展会在 Reddit 网页的标题、正文和评论下方追加简体中文。取消勾选可以暂停并移除译文。出现感叹号时，点开扩展查看错误，解决后刷新页面。

- 使用 GPT-6.1 Terra，按 API 用量计费。只处理前台页面进入视口的内容。浏览私密社区前可暂停翻译。
- 密钥保存在本机 Chrome 扩展的 local 存储，不同步，也没有额外加密。仅后台和扩展设置页可读取。请勿共享浏览器配置文件。移除密钥不会撤销 Platform 上的密钥。
- 后台把文本直接发送到 OpenAI，设置 `store: false`。译文按原文摘要缓存在 chrome.storage.session。关闭浏览器会话后缓存失效。
- 参考 [Flip for X](https://github.com/alchaincyf/flip-for-x/tree/dcc974e) 的视口监听、批处理和缓存思路，独立实现 Reddit 内容识别与显示。无需构建或运行本地服务。
