**English** | [简体中文](README.zh-CN.md)

## Download macos-x

Open ** → About This Mac**. Find your macOS version, then choose the DMG under your chip or processor.

| macOS | Apple silicon · M series (`arm64`) | Intel processor (`x86_64`) |
| --- | --- | --- |
| 14 or later | [Stable DMG · Apple](https://github.com/anjing-le/macos-x/releases/download/v0.0.175/macos-x-0.0.175-arm64.dmg) | [Stable DMG · Intel](https://github.com/anjing-le/macos-x/releases/download/v0.0.175/macos-x-0.0.175-x86_64.dmg) |
| 11–13 | [Compatibility preview · Apple DMG](https://github.com/anjing-le/macos-x/releases/download/v0.0.175-compat.2/macos-x-0.0.175-compat-arm64.dmg) | [Compatibility preview · Intel DMG](https://github.com/anjing-le/macos-x/releases/download/v0.0.175-compat.2/macos-x-0.0.175-compat-x86_64.dmg) |
| **10.15.x Catalina** | N/A | [**Catalina download · Intel DMG**](https://github.com/anjing-le/macos-x/releases/download/v0.0.175-compat.2/macos-x-0.0.175-compat-x86_64.dmg) |
| 10.14 or earlier | N/A | Unsupported |

**Install**　Open the DMG, drag macos-x into Applications, then open it there. Stable builds support in-app updates.

**Compatibility preview**　Update manually. Screen recording requires macOS 13 or later. These builds have not been tested on legacy Macs or notarized by Apple.

<details>
<summary>Choosing a download with an agent</summary>

On the target Mac, run `sw_vers -productVersion` and compare version components numerically. Run `sysctl -n hw.optional.arm64`. Choose Apple silicon for `1` and Intel for `0`. If the query fails, ask the user to check About This Mac. Under Rosetta, `uname -m` alone can be misleading. Return the matching DMG link from the table. Skip OTA ZIPs and source archives.

</details>

<p align="center">
  <a href="https://github.com/anjing-le/macos-x/releases/latest" title="Download by macOS version and chip">
    <img src="assets/readme/01-cover.en.png" alt="macos-x downloads. macOS 14+ stable, macOS 11–13 compatibility preview, Intel Catalina 10.15 preview. Choose your chip on the release page." width="100%" />
  </a>
</p>

<p align="center">
  <a href="assets/readme/02-features.en.png">
    <img src="assets/readme/02-features.en.png" alt="Eight built-in tools, each with its own switch. Capture and Record with F1 for screenshots, ⌘T for text extraction, F3 to pin, ⇧F3 to show or hide pins, F4 for the shelf and ⌃⇧T to select a recording area or stop. Switch windows with ⌘Tab. Double-tap Right Option to search prompts and press Return to copy. Drag windows to an edge or press ⌥⌘ and an arrow to tile. Computer Status shows CPU, memory, network, disk space and available temperatures. ⌘-drag menu icons left of the app’s apple to hide or right to keep visible. Hover to reveal. For Nearby Transfer, click the app’s apple and choose a Mac on the same network. After approval, drop a file or press ⌘V. For File Actions, select one supported file in Finder and double-tap Left Command to convert or compress a copy in the same folder." width="100%" />
  </a>
</p>

<p align="center"><a href="assets/star-growth.json"><img src="assets/star-growth.png" width="100%" alt="Growing Together: actual GitHub star dates and counts (UTC). Current stargazers only; removed stars excluded. Click for source data." /></a></p>
