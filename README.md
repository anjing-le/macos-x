**English** | [简体中文](README.zh-CN.md)

<p align="center">
  <a href="https://github.com/anjing-le/macos-x/releases/latest" title="Download by macOS version and chip">
    <img src="assets/readme/01-cover.en.png" alt="macos-x downloads. macOS 14+ stable, macOS 11–13 compatibility preview, Intel Catalina 10.15 preview. Choose your chip on the release page." width="100%" />
  </a>
</p>

<p align="center">
  <a href="https://github.com/anjing-le/macos-x/releases/download/v0.0.175/macos-x-0.0.175-arm64.dmg"><img src="assets/readme/download-arm64.en.png" width="49%" alt="Apple silicon (arm64) · macOS 14+ · Stable DMG" /></a>
  <a href="https://github.com/anjing-le/macos-x/releases/download/v0.0.175/macos-x-0.0.175-x86_64.dmg"><img src="assets/readme/download-intel.en.png" width="49%" alt="Intel (x86_64) · macOS 14+ · Stable DMG" /></a><br />
  <a href="https://github.com/anjing-le/macos-x/releases/download/v0.0.175-compat.3/macos-x-0.0.175-compat-arm64.dmg"><img src="assets/readme/download-arm64-preview.en.png" width="49%" alt="Apple silicon (arm64) · macOS 11–13 · Compatibility preview DMG" /></a>
  <a href="https://github.com/anjing-le/macos-x/releases/download/v0.0.175-compat.3/macos-x-0.0.175-compat-x86_64.dmg"><img src="assets/readme/download-intel-preview.en.png" width="49%" alt="Intel (x86_64) · macOS 10.15.x Catalina, 11–13 · Compatibility preview DMG" /></a>
</p>

<details>
<summary>Installation & compatibility</summary>

**Install**　Open the DMG, drag macos-x into Applications, then open it there. Stable builds support in-app updates.

**Compatibility preview**　Update manually. Screen recording requires macOS 13 or later. These builds have not been tested on legacy Macs or notarized by Apple. macOS 10.14 and earlier are unsupported.

</details>

<details>
<summary>Choosing a download with an agent</summary>

On the target Mac, run `sw_vers -productVersion` and compare version components numerically. Run `sysctl -n hw.optional.arm64`. Choose Apple silicon for `1` and Intel for `0`. If the query fails, ask the user to check About This Mac. Under Rosetta, `uname -m` alone can be misleading. Return the matching DMG link from the four linked images above. Skip OTA ZIPs and source archives.

</details>

<p align="center">
  <a href="assets/readme/02-features.en.png">
    <img src="assets/readme/02-features.en.png" alt="Eight built-in tools, each with its own switch. Capture and Record with F1 for screenshots, ⌘T for text extraction, F3 to pin, ⇧F3 to show or hide pins, F4 for the shelf and ⌃⇧T to select a recording area or stop. Switch windows with ⌘Tab. Double-tap Right Option to search prompts and press Return to copy. Drag windows to an edge or press ⌥⌘ and an arrow to tile. Computer Status shows CPU, memory, network, disk space and available temperatures. ⌘-drag menu icons left of the app’s apple to hide or right to keep visible. Hover to reveal. For Nearby Transfer, click the app’s apple and choose a Mac on the same network. After approval, drop a file or press ⌘V. For File Actions, select one supported file in Finder and double-tap Left Command to convert or compress a copy in the same folder." width="100%" />
  </a>
</p>

<p align="center">
  <strong>Join our WeChat group</strong><br><br>
  <a href="assets/readme/wechat-group.jpg"><img src="assets/readme/wechat-group.jpg" width="288" alt="Scan with WeChat to join 安静 の 产品交流群 | 001" /></a><br><br>
  <a href="https://github.com/anjing-le/macos-x/issues/new">Report an issue</a> · <a href="https://github.com/anjing-le/macos-x/pulls">Pull requests</a>
</p>

<p align="center"><a href="assets/star-growth.json"><img src="assets/star-growth.png" width="100%" alt="Growing Together: actual GitHub star dates and counts (UTC). Current stargazers only; removed stars excluded. Click for source data." /></a></p>
