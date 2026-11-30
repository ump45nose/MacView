# MacView

[English](README.md)

MacView 是一款受 [NeeView](https://github.com/neelabo/NeeView) 启发的 macOS 原生图片浏览器，基于 Swift 6 与 AppKit 开发。它面向看漫画、整理大尺寸图库，以及浏览本机或 NAS 上图视频混合文件夹的日常使用。

## 亮点

### 打开快，超大图也能顺畅看

打开高分辨率照片和上万张图片的目录不需要干等，浏览过的目录再次打开几乎立刻出图。遇到超大尺寸图片时，画面会随着缩放和拖动按区域加载，不必一次把整张原图塞进内存。

在 Apple M1 Pro 上使用测试样本实测：未缓存的 3600×5400 JPEG 首图显示 **P95 为 88 ms**；已缓存的 1 万项目录重新打开时，首屏 60 张缩略图 **P95 为 26 ms**；**20000 × 20000 像素**超大图的首个图块在 **454 ms 以内**即可显示，峰值内存仅 **88–89 MB**。

### 网络卷断线不卡死

直接浏览系统挂载的 SMB 和 NFS 共享，体验和本地文件夹一致。即使 NAS 响应变慢或突然断网，界面依然保持响应，也不会拖到只能强制退出。在 NFS 故障测试中，断线或卡死后**约 10 秒**就会提示异常，网络恢复后 **1.1 秒内**自动恢复；即便读取正卡住，退出程序也只需 **6 ms**。

阅读记录和页码记忆绑定在网络共享本身，不会因为挂载路径变化而丢失；跨盘移动文件时会先校验拷贝结果再删除源文件，避免半途断线丢图。

### 压缩包直接看，不用先解压

直接打开未加密的 ZIP/CBZ、TAR、TAR.GZ 和 GZIP 压缩包——包括压缩包里面再套压缩包——不用在硬盘上解出一堆临时文件夹。压缩包内的文件保持只读，不会误改原始漫画包或图集。

### 漫画、图集、视频，按你的方式看

可在单页、双页（支持漫画右开、首页单页、宽页处理）、纵向连续（条漫）、横向连续（全景）和瀑布流总览之间随时切换。动图与常见视频可直接在查看器里播放；在画廊中把鼠标移到视频缩略图上，就能左右扫过预览画面，点开即可从当前预览位置开始播放。

### 界面和操作都能按习惯定制

面板可以自由停靠在窗口左、右、底部，支持标签页与上下分割，也可以拖出来独立浮动；不同场景（比如整理图库和专注阅读）可以存成多套布局一键切换。快捷键（含多键序列）、鼠标手势、点击区域、滚轮与触控板、菜单、工具栏、字体、主题，以及按文件夹生效的显示与调色配置都能自定义；换新 Mac 时，所有个人数据可以打包成一个文件导出和导入。

### 用脚本和插件按需扩展

支持用 JavaScript 脚本和外部程序或 Shell 命令自动化处理日常操作，也可以通过插件接入新的图源（如 WebDAV 或在线图库）、自定义 HTML/JavaScript 面板，以及外部图像滤镜。所有扩展都在「设置 → 扩展」里统一管理；仓库内置了示例插件 [Examples/Plugins](Examples/Plugins/) 和 Python 辅助模块 [PluginSupport/python](PluginSupport/python/)。

## 完整功能清单

图片解码使用 ImageIO，视频播放使用 AVFoundation（MP4/MOV/M4V）。压缩包内的文件只读；暂不支持 RAR、7z 及加密压缩包。评分与标签仅支持写入 JPEG、TIFF 和 HEIC 文件。

<details>
<summary>展开全部功能</summary>

- **文件夹与压缩包**：浏览本地文件夹、系统挂载的 SMB/NFS 网络卷，以及未加密的 ZIP/CBZ、TAR、TAR.GZ 和 GZIP 压缩包（支持嵌套压缩包与可选递归展开子目录）。
- **阅读与缩放**：单页、双页、纵向连续、横向连续与瀑布流五种模式；自然排序、中文拼音、日期、大小、类型与随机排序；适合窗口/宽/高、填满、设备像素 1:1、以光标为中心缩放、放大镜以及翻页保持缩放位置。
- **动图、视频与调色**：GIF/APNG/WebP 动图播放，AVFoundation 视频播放及画廊、进度条悬停帧预览；可保存复用的显示配置，支持实时基础调色（亮度、对比度、饱和度、伽马、色温、色调）与自定义背景。
- **面板与多窗口**：多窗口与 macOS 原生标签页，重启后自动恢复窗口和阅读位置；可停靠或浮动的多种面板（书架、页面列表、历史、书签、播放列表、分类、信息、效果及插件面板），支持列表、详情表格、网格和瀑布流四种视图。
- **整理与文件操作**：多级文件夹书签、浏览历史、可当作虚拟书浏览的跨书播放列表、目录索引搜索、评分与标签、数字键快速归类的分类面板，以及复制、移动（跨卷校验与中断续传）、重命名和删除（本机进废纸篓，网络卷移入卷内回收目录）。
- **个性化与数据迁移**：按单本书、路径规则、全局三层生效的设置；自定义快捷键、鼠标手势、触控板手势、点击区域、滚轮、菜单、工具栏、字体、浅色/深色主题、标题栏样式、窗口透明与置顶、命名布局方案，以及一键导出/导入全部用户数据。
- **扩展能力**：支持事件触发的 JavaScript 脚本、外部应用或 Shell 命令，以及命令、图源、HTML/JavaScript 面板和外部进程滤镜插件。

</details>

## 系统要求

- macOS 27 或更高版本，仅支持 Apple 芯片的 Mac（公开包只有 arm64）。
- 如需从源码构建：安装包含 macOS 27 SDK 的 Xcode，并通过 [Homebrew](https://brew.sh/) 安装 XcodeGen。

## 下载安装

1. 从 [GitHub Releases](https://github.com/ump45nose/MacView/releases) 下载 ad-hoc 签名的 ZIP 包及配套的 SHA-256 校验文件。如需验证下载完整性，在下载目录下执行 `shasum -a 256 -c` 加校验文件名即可。
2. 解压后将 `MacView.app` 拖入 `/Applications`。
3. 公开发布包使用 ad-hoc 签名，未经公证。如果首次打开被 macOS 拦截，可先在 Finder 中右键选择「打开」，或者移除下载隔离属性：

   ```sh
   xattr -dr com.apple.quarantine /Applications/MacView.app
   ```

   之后即可正常打开 MacView。

## 从源码构建

克隆仓库并构建 App：

```sh
git clone https://github.com/ump45nose/MacView.git
cd MacView
brew install xcodegen
make build
```

Debug 版 App 会生成在 `build/DerivedData/Build/Products/Debug/MacView.app`，运行 `make run` 即可启动。

运行测试：

```sh
make test
```

### 本机签名与安装

开发构建和 Debug 自检默认使用 ad-hoc 签名，每次重新构建后，系统可能会再次询问网络卷访问权限。

若希望在本机长期保留稳定的签名身份，可先创建一次本机自签证书，再构建并安装本机版：

```sh
scripts/setup-signing.sh
scripts/install.sh local --build
```

第一条命令可能需要钥匙串授权。本机安装渠道会跨构建复用同一个 `MacView Local Development` 签名身份，用来保留网络卷访问权限，与 ad-hoc 公开分发渠道互不影响。也可以用 `scripts/package.sh --local` 单独打包本机版，公开包则使用 `scripts/package.sh --adhoc`。

### 参与开发

请勿将个人路径、网络地址或凭据提交到仓库。可选的本机网络测试配置见 [Fixtures/environment.example.json](Fixtures/environment.example.json)。

提交改动前运行通用隐私检查：

```sh
scripts/privacy-check --staged --generic-only
```

CI 会检查通用隐私规则。新增或改动截图的文字识别只在本机推送前钩子里运行，因为 GitHub 的 macOS runner 上无法使用 Vision 文字识别。如果你在 `~/.config/macview/privacy-patterns.txt` 维护了非空的私有精确词表，可以安装仓库的推送前钩子：

```sh
scripts/install-hooks.sh
```

钩子会检查历史来源及待推送提交，并要求存在私有词表。没有词表的贡献者可显式使用 `--generic-only` 进行本地检查。

## 许可证

MacView 使用 [MIT 许可证](LICENSE)。随 App 分发的第三方软件许可见 [THIRD_PARTY_NOTICES](THIRD_PARTY_NOTICES)。
