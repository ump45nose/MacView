<p align="center">
  <img src="App/Resources/Assets.xcassets/AppIcon.appiconset/AppIcon-128x128@2x.png" width="96" alt="MacView">
</p>

<h1 align="center">MacView</h1>

<p align="center">
  <b>快、好看、随你改。</b><br>
  Mac 上的原生看图与漫画阅读器，基于 Swift 6 与 AppKit 开发。
</p>

<p align="center">
  <a href="https://github.com/ump45nose/MacView/releases/tag/v0.1.0">下载 v0.1.0</a> ·
  <a href="docs/promo/macview-promo.mp4">观看 55 秒宣传片</a> ·
  <a href="README.md">English</a> ·
  macOS 27+ · Apple 芯片 · MIT
</p>

[![MacView 宣传预览](docs/promo/macview-demo.gif)](docs/promo/macview-promo.mp4)

## 再大的图，也不用等

高分辨率照片和上万张图片的文件夹打开即出，不卡界面。超大尺寸原图按缩放与拖动区域分块加载，不必把整幅画一次塞进内存。

Apple M1 Pro（测试样本）实测：未缓存的 3600×5400 JPEG 首图 **P95 88 ms**；已缓存 1 万项目录重开首屏 60 张缩略图 **P95 26 ms**；**20000 × 20000 像素**超大图首个图块 **454 ms 内**显示，峰值内存仅 **88–89 MB**。

![超大图原速缩放与性能表现](docs/promo/section-fast.gif)

## 漫画、图集、条漫，都好看

原生 AppKit 打造，滚动、缩放和窗口质感贴合 macOS。内置**五种阅读模式**随时切换：单页、双页（漫画右开、首页单页、宽页处理）、纵向连续（条漫）、横向连续（全景）和瀑布流总览。

浅色/深色主题、自动隐藏或无边框标题栏、窗口透明度，加上实时调色与自定义背景，收起面板就能把整块屏幕留给画面。

![五种阅读模式与浅深色主题](docs/promo/section-beautiful.gif)

## 每一处，都按你的习惯来

面板可自由停靠在左、右或底部，支持标签页、上下分割或拖出独立浮动；不同场景存成「整理」「阅读」等命名布局，一键切换。

快捷键（含多键序列）、鼠标手势、点击区域、触控板、滚轮、菜单、工具栏与字体全部可改；配置支持按单本书、路径规则、全局三层生效；换新 Mac 时全部个人数据一键打包导出导入。

![面板停靠浮动、布局切换与深度设置](docs/promo/section-yours.gif)

## 还有这些

| 能力 | 一句话 |
| --- | --- |
| **压缩包直接看** | 未加密的 ZIP/CBZ、TAR、TAR.GZ、GZIP 及嵌套压缩包只读直开，不解压临时目录（暂不支持 RAR、7z 及加密包） |
| **NAS 断线不卡死** | 浏览系统挂载的 SMB/NFS 共享，网络读取与界面隔离；M1 Pro NFS 故障测试中约 **10 秒**提示异常、**1.1 秒内**恢复、卡住时 **6 ms** 退出 |
| **动图与视频** | 直接播放 GIF/APNG/WebP 动图与 MP4/MOV/M4V 视频，画廊与进度条悬停即可左右扫帧预览 |
| **实时调色与背景** | 亮度、对比度、饱和度、伽马、色温、色调实时调整，可保存为复用的显示配置 |
| **图库整理与文件操作** | 多级书签、历史、跨书播放列表（虚拟书）、索引搜索、数字键快速归类、跨盘校验移动，以及 JPEG/TIFF/HEIC 评分标签 |
| **脚本与插件扩展** | 支持事件触发的 JavaScript 脚本、外部命令，以及图源（如 WebDAV）、HTML/JS 面板与外部滤镜插件（见 [Examples/Plugins](Examples/Plugins/)、[PluginSupport/python](PluginSupport/python/)） |
| **整库一键迁移** | 设置、资料库、布局方案、脚本与插件打包成单个文件导出与导入 |

## 安装

<details>
<summary>从 GitHub Releases 下载安装（v0.1.0 · Apple 芯片）</summary>

需要 **macOS 27+** 及 Apple 芯片 Mac（arm64）。

1. 从 [v0.1.0 Releases](https://github.com/ump45nose/MacView/releases/tag/v0.1.0) 下载 ad-hoc 签名的 ZIP 包及 `.sha256` 校验文件，在下载目录执行 `shasum -a 256 -c <校验文件名>` 校验完整性。
2. 解压后将 `MacView.app` 移入 `/Applications`。
3. 公开包使用 ad-hoc 签名、未经公证。若首次打开被拦截，可在 Finder 中右键点击 `MacView.app` 选择「打开」，或移除下载隔离属性：

```sh
xattr -dr com.apple.quarantine /Applications/MacView.app
```

</details>

<details>
<summary>从源码构建与参与开发</summary>

需要包含 macOS 27 SDK 的 Xcode 与 [Homebrew](https://brew.sh/)（用于 XcodeGen）。

```sh
git clone https://github.com/ump45nose/MacView.git
cd MacView
brew install xcodegen
make build
make run
```

运行测试请执行 `make test`。关于本机固定开发签名（`scripts/setup-signing.sh`、`scripts/install.sh local --build`）、打包命令、隐私检查（`scripts/privacy-check --staged --generic-only`）及推送前钩子，请参阅 [docs/development.md](docs/development.md)。

</details>

## 许可证与致谢

受 [NeeView](https://github.com/neelabo/NeeView) 启发。MacView 采用 [MIT 许可证](LICENSE)，随 App 分发的第三方软件许可见 [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES)，宣传影像与音频署名见 [docs/promo/credits.md](docs/promo/credits.md)。
