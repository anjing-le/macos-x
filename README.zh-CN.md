[English](README.md) | **简体中文**

<p align="center">
  <a href="https://github.com/anjing-le/macos-x/releases/latest" title="按系统版本和芯片选择下载">
    <img src="assets/readme/01-cover.png" alt="macos-x 让 Mac 上的常用操作，顺手一点。点击选择 macOS 14 及以上正式版、11–13 兼容预览版，或 Intel 10.15 兼容预览版。" width="100%" />
  </a>
</p>

<p align="center">
  <a href="https://github.com/anjing-le/macos-x/releases/download/v0.0.175/macos-x-0.0.175-arm64.dmg"><img src="assets/readme/download-arm64.png" width="49%" alt="Apple silicon (arm64) · macOS 14+ · 正式版 DMG" /></a>
  <a href="https://github.com/anjing-le/macos-x/releases/download/v0.0.175/macos-x-0.0.175-x86_64.dmg"><img src="assets/readme/download-intel.png" width="49%" alt="Intel (x86_64) · macOS 14+ · 正式版 DMG" /></a><br />
  <a href="https://github.com/anjing-le/macos-x/releases/download/v0.0.175-compat.3/macos-x-0.0.175-compat-arm64.dmg"><img src="assets/readme/download-arm64-preview.png" width="49%" alt="Apple silicon (arm64) · macOS 11–13 · 兼容预览版 DMG" /></a>
  <a href="https://github.com/anjing-le/macos-x/releases/download/v0.0.175-compat.3/macos-x-0.0.175-compat-x86_64.dmg"><img src="assets/readme/download-intel-preview.png" width="49%" alt="Intel (x86_64) · macOS 10.15.x Catalina, 11–13 · 兼容预览版 DMG" /></a>
</p>

<details>
<summary>安装与兼容性</summary>

**安装**　双击 DMG，将 macos-x 拖进「应用程序」，再从那里打开。正式版支持应用内更新。

**兼容预览版**　需手动更新，录屏要求 macOS 13 及以上。尚未在旧系统实机验证，安装包未经 Apple 公证。不支持 macOS 10.14 及更早版本。

</details>

<details>
<summary>让 Agent 帮你选包</summary>

在目标 Mac 上运行 `sw_vers -productVersion` 查看系统版本，按版本号分段比较。运行 `sysctl -n hw.optional.arm64`，结果为 `1` 选 Apple 芯片，为 `0` 选 Intel。若查询失败，请用户核对「关于本机」。Rosetta 下不要单凭 `uname -m` 判断。按上方四张下载图的替代文字返回对应的 DMG 直链，跳过 OTA ZIP 和源码包。

</details>

<p align="center">
  <a href="assets/readme/02-features.png">
    <img src="assets/readme/02-features.png" alt="八项内置功能可独立开关。截图录屏默认用 F1 截图、⌘T 提取文字、F3 贴图、⇧F3 显隐、F4 晾衣杆、⌃⇧T 框选录屏或停止。窗口切换按 ⌘Tab，松开 ⌘ 确认。提示词库双击右侧 Option，搜索后回车复制。窗口布局拖到屏幕边缘或按 ⌥⌘ 加方向键。电脑状态展示 CPU、内存、网速、硬盘空间和可读取的温度。菜单栏收纳按住 ⌘ 拖到本应用苹果左侧收纳，右侧常驻，悬停展开。附近互传单击本应用的苹果图标，选择同一网络的 Mac，对方同意后拖入文件或按 ⌘V 发送。文件操作在 Finder 选中一个支持的文件，双击左侧 Command 转换或压缩，在原目录生成副本。" width="100%" />
  </a>
</p>

<p align="center">
  <strong>微信扫码加入产品交流群</strong><br><br>
  <a href="assets/readme/wechat-group.jpg"><img src="assets/readme/wechat-group.jpg" width="288" alt="微信扫码加入安静 の 产品交流群 | 001" /></a><br><br>
  <a href="https://github.com/anjing-le/macos-x/issues/new">反馈问题</a> · <a href="https://github.com/anjing-le/macos-x/pulls">提交 PR</a>
</p>

<p align="center"><a href="assets/star-growth.json"><img src="assets/star-growth.png" width="100%" alt="共同成长：GitHub 真实加星日期与数量（UTC），仅统计当前仍在加星的用户，不含已取消的 Star。点击查看数据。" /></a></p>
