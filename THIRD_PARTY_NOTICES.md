# Third-Party Notices

Slowlight 本身使用 [MIT License](LICENSE)。第三方依赖和内嵌组件仍分别遵循其自身许可证，项目级 MIT License 不替代这些许可证。

## desktop_multi_window

Slowlight 客户端包含一份本地维护的 `desktop_multi_window`，用于 Windows 多屏休息提醒的多窗口能力。

- License: Apache License 2.0
- License text: [`client/third_party/desktop_multi_window/LICENSE`](client/third_party/desktop_multi_window/LICENSE)

当前内嵌副本没有单独的 `NOTICE` 文件；发行时应继续保留上述 Apache-2.0 许可证文本及上游已有的版权/归属声明。

## Inno Setup Chinese Simplified Translation

Slowlight Windows 安装器构建使用 `kira-96/Inno-Setup-Chinese-Simplified-Translation` 提供的简体中文 Inno Setup 消息翻译。构建脚本固定到上游提交 `1ff90acc4ed4aee82b1cda43253243deee3daed4`，并校验对应 Git Blob `30d997321197c7c96d8e111e9ddd6c0ca8da5f09`。

- Upstream: `https://github.com/kira-96/Inno-Setup-Chinese-Simplified-Translation`
- License: MIT License
- Copyright: Copyright (c) 2019 - 2020 kirakira

Permission is hereby granted, free of charge, to any person obtaining a copy of this software and associated documentation files (the "Software"), to deal in the Software without restriction, including without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.

## GitHub 品牌标记（Simple Icons）

登录按钮使用本地内嵌的 GitHub 品牌标记 `client/assets/github_mark.png`，由
[Simple Icons GitHub SVG](https://github.com/simple-icons/simple-icons/blob/develop/icons/github.svg)
栅格化生成，避免登录页面依赖外网加载图标。

- Simple Icons 项目许可证：[CC0 1.0](https://github.com/simple-icons/simple-icons/blob/develop/LICENSE.md)。
- 品牌图标、商标权利与使用限制仍以 GitHub 品牌政策为准；该标记仅用作 GitHub 登录入口的身份识别，不表示 GitHub 对 Slowlight 的认可。

## Inter / Noto Sans SC

客户端内嵌 Inter 和 Noto Sans SC 的静态字重，由 Google Fonts 固定提交 `4662aa00aa3cbe69de11428b65ead922c2ab9683` 的原始可变字体生成；不在运行时下载。字体仍为 SIL Open Font License 1.1。

- [Inter OFL](client/assets/fonts/Inter-OFL.txt)
- [Noto Sans SC OFL](client/assets/fonts/NotoSansSC-OFL.txt)

两个授权文本随应用资源分发，并注册到 Flutter LicenseRegistry。

## 其它第三方依赖

Flutter / Dart、Go 与其余包管理器依赖仍保留各自上游许可证。发布二进制时如增加需要额外归属、NOTICE 或再分发文本的组件，应同步更新本文件或应用内统一的“开源许可证”页面。
