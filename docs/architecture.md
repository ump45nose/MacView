# MacView 架构

状态：2026-10-31 定稿；2026-11-01 并入关口 G0 的决定。2026-11-17 同步 S3-T1 阶段 1 资料库接口；2026-11-19 同步 S3-T3/S3-T4 阶段 1 搜索索引、评分标签与变更链接口；Core 集成验收与 App 阶段分别记录。

相关文档：
- 需求：[requirements.md](plans/requirements.md)
- 阶段与进度：[roadmap.md](plans/roadmap.md)
- 工作约定：[AGENTS.md](../AGENTS.md)

修改公开接口时，同步更新 §4。

## 术语

- 书（Book）：作为一个整体来阅读的文件夹或压缩包；其中的图片和视频是页（Page）。
- 书架（Bookshelf）：一个目录下的全部书，用于书架面板和相邻书导航。
- 页帧（PageFrame）：分页模式下一次显示的内容，可以是一页、两页，或宽页的一半。
- 渲染件（Rendition）：从原文件派生的图像，包括缩略图、浏览图（屏幕尺寸，可持久化）和精确尺寸图。
- 卷（Volume）：一块本地磁盘或一个 NAS 共享的挂载。I/O 调度以卷为单位。
- 会话（ReaderSession）：一个窗口或标签中正在阅读的书及其状态。

## 1. 架构原则

- Core 与 App 分离：
  - Core 是 SwiftPM 包 `Packages/MacViewKit`，不依赖 AppKit，可以用 `swift test` 单独测试。
  - App target 负责界面和图像呈现。
  - 两者以 §4 的契约对接。
- 网络是瓶颈。一次完整读取要同时产出需要的全部渲染件（缩略图、浏览图、元数据），同一个文件不读第二遍。
- 阻塞的文件系统调用不在主线程或 Swift 并发协作线程池上执行，全部交给 I/O 调度器的专用线程。解码只针对内存中的数据，不让 ImageIO 自己读文件。
- 状态可见：卷健康、单项错误、设置文件解析错误都直接显示在界面上，并能重试。
- 性能计时一律用 signpost 记录，由 xctrace 读取；调试接口只读状态，不为计时在正式数据流里加字段或状态机。
- 不为假设的需求预留结构。P1 已确定的扩展点（数据源、命令、面板、效果）只体现在接口形状上，不提前实现。

## 2. 模块

| 模块 | 职责 | 依赖 |
|---|---|---|
| MVFoundation | Location、ContentIdentity、Entry、PixelSize、JSONValue、错误类型、日志与 signpost、名称比较器 | — |
| MVIO | IOScheduler、卷通道与健康状态、FileSystemProvider 读写原语、SourceRegistry、ByteSource、ExtractStore，以及 URL 与 Location 的互转 | MVFoundation |
| MVMetadata | XMP 评分与标签读写（JPEG/TIFF/HEIC）、EXIF/XMP 详情解析、格式可写性判定 | MVFoundation |
| MVFileOps | 文件操作、评分与标签写入、反向操作、跨卷复制校验和传输记录；已接入组合根 | MVFoundation、MVIO、MVMetadata、MVMedia |
| MVArchive | zip/cbz、tar、tar.gz/gz，嵌套，ArchiveProvider（单层外层字节经注入来源解析，共用 MVIO.ExtractStore） | MVIO |
| MVMedia | 探测（含 XMP 评分与标签）、显示尺寸解码与重采样、原图与分块、动图帧、视频封面与元数据、渲染件编码 | MVFoundation、MVMetadata |
| MVCache | 泛型内存缓存 L0/L1、字节磁盘缓存 L2/L3（含改挂）、按容器查询的图像元数据与标签索引、目录缓存与搜索查询（SearchCatalog） | MVFoundation、GRDB.swift |
| MVPipeline | ImagePipeline：串联各缓存层，一次读取产出多种渲染件，渐进交付，按会话管理预取计划，以及插件滤镜派生缓存（`filteredImage`） | MVIO、MVMedia、MVCache |
| MVSettings | 设置模式、效果链（含 `Effect.plugin`）与背景模型、显示配置、分层解析、路径规则、JSON 存储、书记忆 | MVFoundation、GRDB.swift |
| MVScripting | 共享 JS 桥（JSBridge / JSExecutionControl）、脚本库与运行时、日志和隔离存储、外部命令模板与进程运行 | MVFoundation、MVSettings、JavaScriptCore |
| MVPlugins | 插件清单与目录监视、设置与 0600 密码文件、JS 与外部程序 JSON-RPC 运行时、PluginHost、PluginSourceProvider、HTTPByteSource、PluginFilterRunner | MVFoundation、MVIO、MVSettings、MVScripting、MVPipeline |
| MVCommands | 命令登记、按键序列与作用域解析，以及默认命令、绑定与菜单模型（含 `DynamicMenuID.sources`、`pluginPanels`） | MVFoundation |
| MVReading | Book/Page、BookLoader、Bookshelf、PageFrameEngine、ReaderSession | MVIO、MVMedia、MVCache、MVPipeline、MVSettings |
| MVLibraryData | 历史、书签、播放列表存储与变更；可用性检查；虚拟书加载 | MVFoundation、MVIO、MVCache、MVReading、GRDB.swift |
| MVSearch | 目录树递归建立搜索索引与增量元数据探测（FolderIndexer） | MVFoundation、MVIO、MVMedia、MVCache |
| MVServices | 组合根：创建并连接各服务，按位置分派加载器，记录历史与迁移资料库，负责启动、退出和内存压力处理 | 以上全部 |
| MVTestSupport | Mock、内存资料库与夹具清单（`Fixtures/manifest.json`）的读取。App 的 Debug 构建可以用启动参数 `-MVMockServices YES` 切换到 Mock | 契约 |
| mvbench | 基准测试与夹具生成的命令行工具；`library seed-playlist/bench` 准备列表夹具与测列表延迟，`services` 测组合根启动延迟，`display-prefetch` 测预解码 L1 命中延迟，`fileops` 覆盖文件操作网络验收，`search seed/query` 覆盖搜索索引基准 | 现有 Core 模块及 MVFileOps、MVLibraryData、MVReading、MVServices |
| MVLayout | App 侧的纯计算：画布的四种布局与锚点、停靠布局及其变换。App 没有测试目标，放进包里才能用 `make test` 测 | MVFoundation、MVSettings |
| App（`MacView` target） | 窗口与标签页、停靠面板、集合视图、查看器、输入、菜单、设置界面、本地化 | MVServices 等 |

- 任务 ID 中，T 表示 Core 任务，F 表示 App 任务。
- 本地化：界面文案只放在 App 的 `App/Resources/Localizable.xcstrings`（源语言简体中文）。Core 里会显示到界面的文字（清单与脚本错误、压缩包损坏原因、`IOError.underlying` 说明、插件与脚本日志等）写成 `String(localized: "…", bundle: .main)` 或 `String.LocalizationValue` 参数，运行时由 App 的目录翻译；单元测试里取不到目录，仍是中文原文。`make test` 编译时加 `-emit-localized-strings` 写出键，再由 `scripts/check-core-strings.py` 核对每个键都有英文。只进系统日志、调试或界面不显示的原因（如解码失败细节、卷变慢原因）保持原文。
- P1 模块 `MVPlugins` 已在 S5-T2 阶段 1 建立（效果链模型放在 MVSettings，S4-T1 决定）。
- 依赖选型：SQLite 统一用 GRDB.swift（MIT 许可），由第一个用到它的任务引入，MVCache 与 MVSettings 共用。其余依赖由各任务按需选用。
- 已引入的依赖（版本以 `Packages/MacViewKit/Package.resolved` 为准）：

  | 依赖 | 用途 | 许可证 | 引入任务 |
  |---|---|---|---|
  | swift-argument-parser 1.8.2 | mvbench 的子命令与参数解析 | Apache-2.0 | S0-T1 |
  | GRDB.swift 7.11.1 | MVCache 的 `index.sqlite`、MVSettings 的 `state.sqlite` 与 MVLibraryData 的 `library.sqlite`，各自使用 WAL 数据库 | MIT | S1-T4、S1-T7、S3-T1 |

仓库布局：

```
AGENTS.md  project.yml(XcodeGen)  Makefile
App/                      # App target 源码 + Resources（xcstrings、assets）；Info.plist 由 project.yml 生成
Packages/MacViewKit/      # Package.swift，Sources/<模块>，Tests/<模块>Tests
Fixtures/                 # 提交的小夹具；Fixtures/local/ 放生成的大夹具和 NAS 样本副本（不入库）
scripts/                  # 验收、隐私检查、git 钩子、签名、打包与安装脚本
.github/workflows/        # ci.yml（push：隐私检查 + 构建测试）、release.yml（v* 标签：ad-hoc 包 + 草稿 Release）
docs/architecture.md  docs/plans/{requirements,roadmap}.md  docs/plans/tasks/  docs/reports/{<任务>.md,bench/}
```

`MacView.xcodeproj` 由 `make project` 用 XcodeGen 生成，不入库。工程配置只改 `project.yml`，不手工编辑 pbxproj。

发布与隐私（S6）：
- 个人环境不入库：NAS 主机、导出路径、样本目录和可写测试目录放在 `~/.config/macview/environment.json`（字段见 `Fixtures/environment.example.json`，可用同名 `MV_*` 环境变量覆盖）；缺失时验收脚本与 mvbench 报“未配置”并跳过网络项。测试与文档只用 `nas.example` 等占位和合成图集名。
- 隐私检查 `scripts/privacy-check`：仓库内是通用规则（内网地址、`scripts/privacy-allowlist.txt` 以外的 `/Volumes/<名称>`、`smb://`/`nfs://` 非占位主机，及截图文字识别后套同样规则）；精确词表在仓库外 `~/.config/macview/privacy-patterns.txt`，不能被允许清单豁免。输出一律打码。
- 两道检查：本机推送前钩子（`scripts/install-hooks.sh` 设绝对路径的 `core.hooksPath`，对所有 worktree 生效；先查 `macview.historyRoot` 拒绝基于改写前历史的推送，再跑全部规则含文字识别）；CI 的 Linux 作业只跑通用规则。GitHub macOS runner 上 Vision 文字识别不可用，截图只在本机识别。
- 签名：本机安装用登录钥匙串里的自签证书 `MacView Local Development`（`scripts/setup-signing.sh` 首次创建），designated requirement 是证书叶哈希，跨构建不变，网络卷授权不随重装失效；公开包用 ad-hoc。`scripts/package.sh --local|--adhoc` 出 `MacView-<版本>-<模式>-<短提交>.zip` 与 `.sha256`，`scripts/install.sh local|ssh <主机>` 替换 `/Applications/MacView.app`，不碰支持目录。包内 `MVSourceCommit` 记源码提交，工作区不干净时带 `-dirty`。
- Release：推 `v*` 标签由 `release.yml` 出草稿 Release；核对附件的 `MVSourceCommit` 后由人转正。
- 双机自动安装：main 的 push CI 通过后，`ci.yml` 已上传 `Delivery-arm64`（`scripts/delivery.sh stage` 整理的交付目录：ad-hoc 的 App、`install.sh`、`support/sign-app.sh`、`support/app-install.py`、`manifest.json`）。MacPro 上 mac-automation 的 `macauto delivery ci --due`（每 5 分钟）发现最新一次 main push 运行变绿且是新提交，就排一个双机交付：工作日复用这次 CI 的产物，休息日在 MacPro 本地 `scripts/delivery.sh build`。每台 Mac 在图形会话里用本机 `MacView Local Development` 证书重签，只正常退出 `/Applications` 里的那一份（不碰 Debug 构建与自检进程），替换后后台启动做启动检查，失败恢复并重启上一版。失败不自动补装，用 `macauto delivery deploy|retry` 显式重试。
- 仓库在 2026-11-26 改写全部历史后删库同名重建（改写前的完整历史只在仓库外的备份包里）；改写前的提交号已在文档中换成新号。

NeeView 源码位于源码根目录（MacPro 上为 `/Users/yuwk/WorkSpace/Code/Github`）的 `Others/NeeView/`，移植版的文档在其中的 `portable/` 下。下文引用的路径都相对于 `Others/NeeView/`。

## 3. 关键设计

### 3.1 位置与身份

- `Location` 由根（Root）和层（layers）组成：
  - 根有三种：`.local`、`.network(scheme, host, share)`、`.plugin(id)`（P1）。
  - `layers[0]` 是根下的路径；之后每层是上一层末端压缩包内的路径。
  - 例：`Picture/a.zip!/inner/b.zip!/001.jpg` 的根是 `network(smb, nas.example, Picture)`，层是 `[["a.zip"], ["inner","b.zip"], ["001.jpg"]]`。
- 挂载路径归一：
  - SMB/NFS 挂载路径按挂载来源（statfs 的 `f_mntfromname`）归一成 network 根，书记忆和历史因此不依赖 `/Volumes/xxx` 这个挂载名：
    - smbfs 的 `//user@server/share` → `network(smb, server, share)`。
    - nfs 的 `server:/export/path` → `network(nfs, server, export/path)`。
    - 挂载表用 `getfsstat(MNT_NOWAIT)` 读取，不访问卷本身，网络卷卡住时也不阻塞。不用 `volumeURLForRemountingKey`，它要查询卷。
  - 持久化时存结构化 JSON，字符串形式只用于显示。
  - 根没有挂载时返回 `volumeUnavailable`，界面提供“连接”按钮：用 NSWorkspace 打开 `smb://` 或 `nfs://` URL，由系统挂载。
- `ContentIdentity` 由位置、大小、修改时间（纳秒整数）和可选的校验值（如 zip 条目的 CRC32）组成，其稳定哈希就是缓存键。文件一变，缓存自然失效，不需要另做失效逻辑。

### 3.2 I/O 模型

- 访问方式（G0 决定，依据见 [S0-T2 报告](reports/S0-T2.md)）：
  - NAS 走系统挂载，不内置 SMB。推荐 NFS（`nfs://nas.example/export`），小读延迟和冷枚举都优于 SMB。
  - NFS 和 SMB 用同一套代码。协议定下后不要再换：Location 的根随协议而变，换了以后书记忆、历史和缓存键都对不上。
- 通道：
  - 每个卷一条通道，内分两个子通道：元数据（枚举、stat、文件头探测）和大块读取。小请求因此不会排在 20 MB 的读取后面。
  - NAS 的取值：大块读取 4 并发、每次读 4 MB；元数据 4 并发。NFS 保持默认挂载参数，不调大 rsize（吞吐只高 4–14%，64 KB 小读却慢 4 倍）。
- 优先级：visible > near > book > adjacent > background。请求带 `IORequestGroup`，预取计划变更时可以整批取消或重排。
- 取消：排队中的请求直接移除；执行中的读取按 4 MB 分块，在块与块之间检查取消。
- 超时与卷健康：
  - 调用的无进展期限默认 7.5 秒，不短于 5 秒。硬挂载在故障期间一直阻塞、不报错，所以期限是唯一的超时来源。一次用户文件操作（包括评分和标签）从请求开始共用同一请求组及期限，排队也计时；一个卷超时后，该组在该卷后续请求立即返回同一个 `.timeout`。目标是在受控网络故障下，操作开始至 App 收到错误不超过 8.5 秒，给显示留出余量。
  - 分批枚举每收到一批、文件操作中分块读写每完成至少 1 MiB 时刷新操作组的无进展计时；单次调用仍受无进展期限约束。因而健康的大文件连续传输可以超过总期限，故障不再让每个步骤各等一次。
  - 超时后向调用方抛出 `.timeout`。底层被卡住的调用仍占着槽位，计为 stuck。
  - stuck 或超时次数超过阈值时，卷标为 degraded：新请求立即失败，只保留定期的健康探测，探测成功即恢复。
  - 卷状态以流的形式提供给界面显示；具体调度器和注册表另提供当前快照，调试接口据此读取当下的在途计数，不依赖流的发布时机。
  - 网络卷上的读失败时，重新打开文件再试一次：断开较久（实测 60 秒）后恢复时，故障中的那次读会返回错误。
- 枚举优先用 `getattrlistbulk` 分批返回，书和书架因此能渐进显示。网络卷辅助进程使用 16 KiB 缓冲区缩小单批，避免大目录在高并发预读时长期收不到任何进展；本机进程内枚举仍使用 256 KiB。
- 用户启动的目录索引第一阶段以 near 优先级枚举，第二阶段文件头探测保持 background。管线打开预读的图片时继承并可提升原请求组优先级，视频与索引探测打开文件时继承其请求优先级；不得把所有文件属性查询都当成 visible，否则全书预读会让索引枚举长期排队。
- 路径与 URL 的互转不能访问文件系统：用 `URL(filePath:directoryHint:)`，不用不带 `isDirectory` 的 `URL(fileURLWithPath:)`，后者会在调用线程上 stat 该路径，网络卷卡住时调用方跟着卡住（S1-T1 实测）。
- 进程隔离（G0 决定）：
  - 网络卷（statfs 不带 `MNT_LOCAL`）上的阻塞调用都在辅助进程中执行，本机卷仍在进程内，对外接口不变。
  - 原因：SMB 和 NFS 硬挂载上卡住的调用会让进程无法退出，exit(0) 和 SIGKILL 都无效，直到网络恢复。MacView 不能决定用户怎样挂载。
  - 卡住的辅助进程整体弃用，健康探测时换新的；主进程退出时不等它，它在网络恢复后自行消失。
  - 视频也要隔离：用 AVAssetResourceLoader 从辅助进程按范围取数据，不让 AVFoundation 在进程内读网络卷。
  - 辅助进程由 posix_spawn 起宿主自己的可执行文件（环境变量 `MVIO_HELPER=1`），经 socketpair 收发二进制帧，读到 EOF 即退出（S1-T1）。不用 launchd 托管的 XPC 服务：同一 App 域内只有一个实例，卡住的实例活着时无法换新的。
  - 卡住的辅助进程被弃用时发 SIGKILL 并关闭 socket，下一个请求起新的辅助进程。
  - 辅助进程按路径缓存最多 32 个只读描述符，免得网络卷上每读一块都重新打开。读写同一个辅助进程；执行改名（源路径及覆盖目标路径）、删除、移入废纸篓前，先释放该路径及其下所有路径的缓存描述符，操作期间不让并发读取重新缓存。否则 NFS 会把仍打开的文件改名为 `.nfs.*` 保留，目录删不掉（S3 阶段 2b / S3-T3）。
- 文件写入与移动（S3-T2）：创建、写入、完成、改名、建目录、删除和本机废纸篓经调度器及现有期限；网络卷由辅助进程执行。排他改名在 NFS 返回 ENOTSUP/EINVAL 时回退普通改名，存在检查与改名之间的竞态。
- 同一进程中网络删除因超时、卷降级或不可用而重试时，先等该卷超时调用结束及已弃用辅助进程实际退出，再探测卷；等待可取消。每次 `perform` 使用新请求组，探测成功后才执行新一轮。若旧的回收改名超时，服务在内存保留它的目标：重试核对源和该目标，源已消失且目标存在时按已完成登记变更和撤销；源存在且目标不存在时重新删除；其他组合不覆盖数据。该对账状态只在本进程内保存。
- 评分和标签写入的临时文件清理若遇超时等错误，在内存记住临时位置；重试时先等旧调用和弃用的辅助进程结束、探测卷，再清理旧临时文件。操作已超时的卷不为同步清理再发起新调用。
- 跨卷移动先原子写入本机传输记录，记录源、目标、临时位置和冲突策略；临时名为 `.<原名>.<完整传输 ID（32 位十六进制）>.macview-part`，排他创建遇到重名时先删除记录再报错，删除记录失败也报错。复制逐文件读回 SHA-256，排他发布后删除源；复制操作也使用带 ID 的临时名，但不写移动记录。创建后的失败和取消会清理临时项，清理失败时保留移动记录供恢复。
- 组合根启动时恢复中断的移动：临时项存在时删除后重做；没有临时项且目标、源均存在时，逐项比较类型、大小和 SHA-256，匹配才删除源；不匹配或其他读取错误时保留源并按记录中的冲突策略重做，卷不可用、降级、超时和取消则等待。临时项和源均不存在、目标存在时，删除记录并计入 completed；三者均不存在时，删除记录并计入 failed。该功能尚未发布，不保留旧式临时项迁移逻辑。
- 恢复遇到卷不可用、降级、超时或取消时保留记录，逐项报告源、目标、所处阶段和原因；界面列出等待原因。恢复不会因卷重新挂载自动再跑，由下次启动重新触发，与普通文件操作共用串行门。
- 文件操作用不跟随链接的类型查询；未知扩展名的普通文件可操作，链接同卷改名、移动和删除操作链接本身，复制和跨卷移动拒绝链接。校验读回每次重新打开描述符并设置 F_NOCACHE，读完关闭；创建、写入和完成文件时检查 F_NOCACHE 的设置结果，失败则关闭描述符并返回错误。临时文件创建成功后设置失败时，文件操作层尝试删除空文件，删除失败保留移动记录。只保留文件修改时间，不保留目录自身修改时间。
- 传输记录没有发布阶段，完整 ID 撞名视为不会发生。若排他创建报 EEXIST 后、删除记录前崩溃，或删除记录失败，恢复可能把同名项当作临时项删除；第 4 轮设计答复接受这一残余风险。正式目标不判断归属，源仍存在时只在内容一致后删除源。
- 健康探测在挂载点下查找一个随机的、不存在的名字，得到 ENOENT 即恢复。新名字不在缓存里，查找必须问服务器。不用 stat 挂载点或 statfs：服务器不可达时，前者由属性缓存回答，后者约 10 秒后返回缓存的值，都报成功，卷会在 healthy 与 degraded 之间反复切换（S1-T1 实测）。

### 3.3 媒体与渲染件

- 探测：
  - 增量读取文件头：从 64 KB 开始，不够再扩大，上限 1 MB。
  - 用 `CGImageSourceCreateIncremental` 获取尺寸（按 EXIF 方向换算后）、帧数、拍摄时间和色彩信息。
  - 视频用 AVURLAsset 获取时长和尺寸。
  - 动图（GIF、带 acTL 的 APNG、带动画标志的 WebP）要整个文件才能得到帧数和时长，探测返回 `needsMoreData(nil)`；静态图只要文件头。
- 显示尺寸解码（依据见 [S1-T3 报告](reports/S1-T3.md)）：
  - 用 `CGImageSourceCreateThumbnailAtIndex` 降采样解码，参数为 MaxPixelSize、WithTransform 和 `ShouldCacheImmediately=true`。MaxPixelSize 只取原图的 1、1/2、1/4、1/8，JPEG 因此直接在 DCT 域缩小，不经 ImageIO 自己的重采样；级别可以比目标小 10%。
  - 再用 vImage 的 Lanczos 精确缩放到目标尺寸，缩小后可以选择锐化。MPS 用时相同（含上传和读回），但要和渲染争 GPU，所以用 vImage。
  - 输出是已解码的 32 位 BGRA 位图，写在 IOSurface 里，再用直接访问的 CGDataProvider 把同一块内存包成 CGImage，供绘制和编码使用。
  - 前端把 `RenderedImage.surface` 设为 `CALayer.contents`。在窗口里提交一张长边 2560 的图，主线程用时：惰性图像 40 ms（解码并复制），已解码的 CGImage 16 ms（复制给窗口服务器），IOSurface 0.2 ms。
  - IOSurface 用 `kIOSurfaceColorSpace` 标记色彩空间，CA 按标记做色彩匹配；没有标记时按 sRGB 处理。
  - RGB 图保留自己的色彩空间（Display P3 等），灰度、CMYK 转为 sRGB，16 位转为 8 位。
  - 解码在并发上限为性能核心数的专用队列上执行，等待中的按调用方任务的优先级出队。
- 原图与大图：
  - 放大到超过解码上限时，解码原图。
  - 长边超过 `maxDecodeLongSide` 或纹理上限（16384）的图用分块源。每个缩小级别一张不缓存像素的 CGImage，分块时裁出区域绘制，ImageIO 只解码需要的部分，不预先切块落盘。每个级别第一次取块时 ImageIO 要扫描一遍压缩数据，所以首块之后在后台预热原尺寸级别。
- 渲染件：一次完整读取产出以下几种；不透明图用 JPEG（质量 0.8），含透明通道的图用 PNG 保留透明度。JPEG 解码比 HEIC 快 4–6 倍，文件约大一倍。
  - 缩略图：暂定长边 1024 px。
  - 浏览图：等比缩放到能放进最大显示器的像素尺寸，且不超过基础图尺寸，不放大。基础图解码分别满足浏览图目标的 80% 和显示目标的 90%，取较细的级别；没有显示目标时只按浏览图要求。
  - 元数据。
- 动图通过帧源按需逐帧解码，播放节奏由前端的显示链接驱动。
- 视频：
  - 封面用 AVAssetImageGenerator 生成，取 1 秒处和 10% 处中较早的一帧。
  - 悬停预览固定取 20 段中点、长边 640 px；`ImageDecoder.videoFrames` 一次请求全部时间点、零容差，按时间顺序交付已转正的 IOSurface 图，解码和缩放沿用限流器，取消时终止生成器。
  - 本机卷上 AVFoundation 自己读文件；网络卷上经 AVAssetResourceLoader 走 I/O 调度的大块读取通道（§3.2 进程隔离），并发上限和卷健康统计因此保持一致。

### 3.4 缓存与图像管线

| 层 | 介质 | 内容 | 默认预算 |
|---|---|---|---|
| L0 | 内存 | 近期读取的原始文件字节；换尺寸重新解码时不必再读 NAS | 512 MB |
| 解码缓存 | 内存 | `visible` 请求产出或用到的基础图和显示图 | min(1 GB, 5% 内存) |
| 缩略图内存缓存 | 内存 | 任何优先级的缩略图、视频封面和预览帧 | 512 MB |
| 浏览图预载 | 内存 | `near` 请求产出的基础图和显示图 | 512 MB |
| L2 | SSD | 缩略图与视频预览帧拼图 | 10 GB |
| L3 | SSD（可关） | 浏览图 | 50 GB |
| 索引 | SQLite | 元数据（尺寸、帧数、时长、拍摄时间）、目录列表、L2/L3 的位置与访问时间 | — |

- L2/L3：
  - 缩略图和浏览图使用 `|rendition-v2` 版本键，避免旧 JPEG 缓存把透明图片合成白底；旧条目按 LRU 淘汰。
  - 按 LRU 淘汰。
  - 写入时先写临时文件再改名，最后更新索引。
  - 启动时不扫描缓存目录。
- 视频预览先查缩略图内存缓存（每帧键 `<cacheKey>|preview|<index>`），再查 L2 缩略图缓存（键 `<cacheKey>|preview`，20 帧横向拼成一张 JPEG），最后只取缺帧；取帧前按 20 帧、640 px 和三份临时像素的保守估算申请在途额度；取齐后帧集由后台拼图任务接管，写入结束才释放该额度。取消前取到的帧保留在缩略图内存缓存，取齐后取消仍写完 L2；额度释放不代表缓存帧及进程常驻内存立即回落。每次请求独立打开视频桥，未取齐时取消不写 L2，网络卷同时 `invalidate()` 切断读取（只取消生成器时 AVFoundation 仍会继续要数据，S4-T3 前置验证实测）；不加入预取计划，只在悬停时取（NAS 上视频多，预生成太费读取）。从画廊点开的起播时间只在 App 内按「视频身份 + 秒数」传一次，不进 ReaderSession 或书记忆。
- 元数据索引用定长列，按容器查询，不做泛型存储：泛型 Codable 逐条解码 JSON，1 万项约 28 ms，超出 20 ms 的预算。
- 内存预算：`CacheBudgets.rawBytes`、`decodedBytes`、`thumbnailMemoryBytes`、`preloadBytes` 分别控制以上四块内存。`visible` 命中预载时搬到解码缓存；低于 `near` 的基础图和显示图不进缓存。App 的缩略图 `NSCache` 按图像字节计成本，与管线主要共享图像对象；额度在创建时从 `SettingsStore` 读 `thumbnailMemoryBytes` 设上，收到 `.global` 变更时重设（`followThumbnailMemoryBudget`），不另设下限或默认值。`settings.json` 里非正的容量预算在解析时拒绝（`CacheBudgets.init(from:)`），整份文件按配置错误显示并保留上次的值。
- 内存压力：收到系统的内存压力事件时，把四块内存同时收缩到各自预算的 50% 或 25%。
- 基础图从解码前到衍生件写完计入内部 512 MB 在途额度。低于 `near` 的请求等额度，允许最后一张跨过额度；等待可取消，前台加入时立即提升并准入。`visible`、`near` 不等额度，满额时先交付且不排衍生件，后续前台访问或同键预取补写。
- 目录缓存：
  - 先返回上次的结果，同时在后台校验，NAS 目录因此能秒开。
  - 首次枚举时按到达顺序渐进显示，枚举完成后一次性排序，并保持可见锚点不动。
- 取图：
  - `image(for:target:)` 依次交付三个阶段：缩略图放大的占位 → 浏览图 → 精确尺寸。
  - 主区瀑布流按列宽调用它，由管线在缩略图、浏览图和原图之间选择来源；画廊面板用 `thumbnail`。
  - 未命中磁盘缩略图时，前台 `thumbnail` 取得并缩放基础图后返回；衍生件由管线生命周期管理，在后台完成写入。冷缩略图和浏览图预取以当前基础图实际登记的衍生写入任务判断完成，等该任务写完才算预取完成。超额跳过时，以不高于 `book` 的新请求上下文重新等额度；若再次被前台提升而跳过，继续重试，取消或关闭时退出。
- 预取计划以会话为单位整体替换：移除的取消，保留的重排，新增的入队。
- 前台请求加入预取已启动的工作时，整条链路提升到前台优先级：通过续体等待的地方（`SharedWork`、`ContentWork`）由管线调 `escalatePriority(to:)`，只升不降；`Task.value` 和任务组由运行时传递。已入队的任务提升后仍留在原 QoS 的队列里，所以解码、缩放和编码都走 `ImageDecoder` 的限流器：等待项按当前任务优先级出队，提升后立即前移。任务优先级不能统一成一档，否则可见页的解码要排在预取后面。
- 共享作业的成员在登记表锁内同步加入；只有最后一个成员（含已加入但还没开始等待的）因取消离开、且作业还没有结果时，才放弃作业并取消读取。
- 默认预取范围（都可配置；S2-T1 已按此实现，默认值不变）：
  - 查看器：前后各 2 个页帧预解码到 `PageFrameFit` 给出的显示尺寸，长边不超过 `maxDecodeLongSide`；阅读方向上再往前 5 页预读原始字节。
  - 画廊：可见区域再加一屏的余量。
  - 当前书：全部页面的缩略图和元数据。
  - 相邻：书架排序中当前书之后的 `neighborBooks` 本（默认 2）的全部页面（缩略图和元数据），以及当前目录各书的封面。

### 3.5 阅读模型

- BookLoader：
  - 流程：渐进枚举 → 按支持的类型过滤（排除 `._*`、`.DS_Store`、`.url`）→ 排序 → 按阅读顺序探测元数据。
  - 宽高比写入元数据索引，重访时可以立即排版。
- 子文件夹：递归展开可以设深度。只含一个子文件夹且没有媒体的目录，自动进入下一层。
- 排序：
  - 名称排序用一个比较器同时实现自然排序和拼音排序：数字感知，加上 ICU zh 排序规则。
  - 其他排序键：修改时间、创建时间、大小、类型、随机（种子固定，记在书记忆里）。
  - 支持升序和降序，文件夹可以排在前面，也可以混排。
- 不跳动的排版：
  - 瀑布流和连续模式只按顺序排已知宽高比的最长前缀。
  - 打开到第 k 页时，先补齐前 k 页的探测，期间显示进度。
  - 宽高比在页面图像加载之前就已确定，所以图像加载后布局不变。
- Bookshelf：
  - 列出目录下的书，即子文件夹和压缩包；散放的媒体属于所在目录这本书。
  - 提供相邻书导航和单层穿透。`ReaderSession` 切相邻书时跳过没有图片或视频的文件夹（按那本书自己的递归设置判断，看到第一页就停；压缩包不探测，读取失败时照常打开并显示错误），一路都没有时留在原书；竖条末尾的“下一本”用同一个查找。
  - 封面按需解析，并记入目录缓存。
- PageFrameEngine：
  - 纯函数，输入两项：
    - 页面宽高比：未知时为 nil，按非宽页处理。
    - 布局设置：单页/双页、方向、首页单页，以及宽页按原样、单独或拆分处理。
  - 输出按阅读顺序排好的页帧序列。元数据到达后重新计算时，当前页保持不动。
  - 参考 NeeView：`NeeView/PageFrames/PageFrameFactory.cs`、`PageFrameElement.cs`，以及 `PageFramesMath/AspectRatioTools.cs`。
- 连续模式与瀑布流：
  - 连续模式的纵向和横向都按单页排列，横向条的方向由阅读方向决定。
  - 瀑布流是整本书的砌体视图。点击某页用分页临时看这一张：不写书记忆，也不改默认，Esc 回到原来的浏览方式并停在当前页。
- ReaderSession：`@MainActor @Observable`，每个窗口或标签各一个，负责：
  - 导航与切书。
  - 设置变更：写入书层，去抖后持久化。
  - 切换显示模式（浏览方式与单双页、缩放模式与固定比例）经 `switchDisplayMode`：写入书层，同时并入全局默认，没有单独设置的书打开时沿用；路径规则仍优先于默认。其他已打开的书保持现状，只有在设置窗口或配置文件里真正改了默认才立即跟随。显示配置和脚本仍走 `update`，只作用于当前书。
  - 没有打开书的窗口按全局默认显示；这时改过的其他设置带进第一本打开的书，书自己记过的优先。
  - 按浏览模式和位置生成预取计划。
  - 接收前端回报的可见范围（连续和瀑布模式）。
  - 加载轮次：每次 `open` 或 `reloadBook` 开始新一轮加载，`loadID` 递增。前端的页级失败（分页页的元数据探测、连续画布的项、页面列表的行）都属于某一轮加载：新一轮开始时丢掉上一轮的失败并重新请求，上一轮晚到的失败不再记下。这样，任何重开入口（错误页「重试」、书签、来源重试）都不必再点页内「重试」。同一本书「已打开」只在没有 `loadError` 时成立，打开失败的同一位置（带或不带目标页）照常重新加载。

### 3.6 设置与持久化

- `~/Library/Application Support/MacView/`：
  - JSON 文件：
    - `settings.json`：全局设置与默认书设置。
    - `path-rules.json`、`profiles.json`。
    - `keybindings.json`（v2，兼容 v1 读取）：键盘快捷键及非键盘输入绑定（鼠标手势、触控板、点击区域、滚轮）。
    - `menus.json`（v1）：主菜单、查看器右键菜单与工具栏自定义配置。
    - `external-commands.json`（v1）：外部命令列表；缺文件时首次修改才写出。
    - `script-storage.json`（v1）：按调用者隔离的脚本键值；当前实现缺文件时首次修改才写出。
  - `Scripts/`：不递归扫描的 JavaScript 文件，首次创建目录时复制两个示例；现有目录不写入示例。
    - `layout.json`：停靠布局和各面板的视图设置；`layout-schemes.json`（v1）：命名停靠布局方案。
  - SQLite：`state.sqlite` 只存书记忆；`library.sqlite` 统一存历史、书签和播放列表，WAL、`synchronous = FULL`。
- `~/Library/Caches/MacView/`：`thumbnails/`、`browse/`、`extract/`（压缩包临时解出）、`index.sqlite`。
- JSON 文件：
  - 带版本号，原子写入，外部编辑后自动重载。
  - 解析失败时保留上一份可用的配置，并在界面显示错误和“打开文件”入口。
- 分层解析：
  - 顺序：全局 ⊕ 匹配的路径规则（越具体越靠后）⊕ 书记忆，逐字段合并。
  - 各层的字段都是可选的，只有全局层必须完整。
- 书记忆保存：页位置（页身份加序号）、单双页、方向、排序、递归、缩放、浏览方式、效果链与背景。
- `state.sqlite` 打开时，`PRAGMA journal_mode = WAL` 只对 SQLITE_BUSY 显式重试，间隔 20 ms，最长 5 秒。这条切换不走 `busyMode`，退出后立刻重开或两个实例并存时会遇到。

资料库的 `history`、`bookmark`、`playlist`、`playlist_item` 四张表分别存打开时间、树层级与序号、列表摘要、列表顺序及 `Entry` 快照。位置按 `sortedKeys` 编码，并保存带索引的 `prefix_key`。开库沿用 `state.sqlite` 的 SQLITE_BUSY 重试。历史默认保留 1000 本，`historyLimit` 缺失时补默认且不报缺字段，非正值拒绝；缩小立即裁剪。

书记忆与历史独立：清历史不丢页码与阅读设置。文件移动时按前缀迁移资料库及书记忆（含虚拟书的 `lastPage`）；撞到已有目标时保留目标，历史取较晚时间。资料库迁移为单事务，删除文件不删除条目。组合根按“目录缓存 → 冲刷相关会话 → 书记忆与资料库迁移 → 会话 → 广播”处理；迁移成功时，广播接收者已能读到新位置。资料库迁移失败仍广播，见 §4。

虚拟书位置使用 `playlist` 插件根，以列表顺序加载，不受书内排序或递归影响；不切相邻书，不请求书架与相邻书预取。`items(id)` 与 `playlistRemoved(id)` 才重载对应会话，`relocated` 只供面板刷新，快照回写无通知。可用性按容器合并检查，未挂载网络根只读挂载表；不可用项保留序号并交付 1:1.414 占位元数据，其他容器独立完成。

公开类型及完整方法签名见 [LibraryTypes.swift](../Packages/MacViewKit/Sources/MVLibraryData/LibraryTypes.swift)；检查器与加载器接口分别见 [AvailabilityChecker.swift](../Packages/MacViewKit/Sources/MVLibraryData/AvailabilityChecker.swift)、[PlaylistBookLoader.swift](../Packages/MacViewKit/Sources/MVLibraryData/PlaylistBookLoader.swift)。§4 只保留行为契约，避免与源码重复维护声明。

**用户数据导出导入**。默认「文件」菜单在「清空回收目录…」之后提供「导出用户数据…」和「导入用户数据…」。导出前 App 写出会话和布局，Core 等待历史、书记忆和资料库落盘，再将用户数据打成一个 `.macviewdata` 文件。导入先校验并暂存，用户确认后重启，在新进程创建服务前备份并替换本机数据。导入备份可回到替换前的状态。

### 3.7 命令与输入

- 菜单、快捷键、手势、脚本和插件都通过 `CommandRegistry.perform` 执行命令。Core 定义命令清单和默认绑定，App 注册与界面相关的处理器；`frame.left` / `frame.right` 按当前阅读方向（左开/右开）换算为上一帧或下一帧，供手势、点击区域与横扫复用。
- 脚本与外部命令：MVScripting 用独立队列扫描和监听脚本目录，文件头声明名称与事件，JavaScriptCore 检查语法。运行时按脚本、会话、触发种类排队并限制并发，翻页事件合并；脚本线程同步等待异步宿主，主线程不等待脚本。停止会取消宿主调用并终止脚本（不支持强制终止的系统在下次 `mv` 调用时停止）。外部命令支持安全展开文件等占位符，子进程独立进程组并随任务取消退出。启动前经数据源确认每个目标仍可达，不可达（网络卷断开、文件被移走）直接报「<名称> 失败：…」并写日志，不依赖命令自己的退出码。默认菜单含脚本动态节点，应用侧动态登记与「扩展」设置页已随 S5-T1 接线。
- 输入路由：
  - 文本框、弹出层和菜单先在 AppKit 响应链里处理按键。
  - 没被处理的按键由 InputRouter 转成 KeyChord，连同作用域（global/viewer/list/textInput）交给 BindingResolver。这样可以避免移植版那种“在弹出层里按方向键却触发了切书”的问题（`portable/docs/known-issues.md` 的 MAC-INPUT-005）。
  - 默认 →、← 绑 `frame.right`、`frame.left`（按画面方向，竖条里 → 总是往后），空格、⇧空格绑下一帧、上一帧（按阅读顺序）；四者在 viewer 和 list 作用域都有。面板里的列表把这些键交给窗口，从书架点开书后可以直接翻页；网格样式按过 ↑、↓ 后左右键改回移动选中项，书签的左右键仍是收起和展开。
  - 多键序列有超时，等待后续按键时界面显示待定提示。
- 查看器非键盘输入：
  - `ViewerGestureRecognizer` 挂在 `ViewerContainerView`（分页与连续模式共享），动态读取生效的 `InputBindings`：
    - 右键手势与右键菜单共存：`rightMouseDown` 起动 `MouseGestureTracker` 与本地 Esc 监听；拖动超过阈值后在 `GestureTrailView`（`hitTest` 透传）绘制轨迹、方向序列与待执行命令标题，松开执行匹配命令；按 Esc 取消并隐藏浮层且不弹菜单；未拖动即松开时经 `NSMenu.popUpContextMenu` 弹出右键菜单。
    - 点击区域：分页模式无修饰键左键单击（位移 `< 4 pt`）按视图宽度三等分（左/中/右）命中 `ClickZone` 绑定，单页与双页共用；左键拖动平移或拖出文件时跳过。
    - 滚轮与触控板：按 `hasPreciseScrollingDeltas` 区分鼠标与触控板，结合修饰键分派 `WheelAction`（`.standard` / `.zoom` / `.commands` / `.none`）；分页模式未横向溢出且处于 `.standard` 时以 `trackSwipeEvent` 识别双指横扫；`smartMagnify` 与 `rotate` 分别分派双指轻点与旋转（累计阈值 25°）。
- 菜单与右键：
  - `CommandCatalog` 从 `MenuFile`（`menus.json`）构建主菜单、查看器右键菜单与工具栏模型，缺省回退默认结构；`menus.json` 支持热重载，解析失败时保留上一份可用配置并在界面提示。
  - 决定：用户保存的菜单树和工具栏列表整份替换默认值，不做逐项差异合并（“恢复默认”才拿到新增命令）；键盘与非键盘输入绑定同放 `keybindings.json`，冲突检测和导出只看一份文件。改成差异合并要重写菜单模型的合并与编辑器的保存。
  - `MenuBuilder` 将模型渲染成 `NSMenu`（主菜单与查看器右键菜单），支持 `MenuNode.dynamic` 动态子菜单（`openWith`、`moveTo`、`copyTo`、`displayProfiles`、`rating`、`layoutSchemes`），单键绑定同步显示为菜单项快捷键。浏览方式、缩放、排序、停靠区与面板等带状态的命令打勾，状态来自 `ReaderWindowController.menuState(for:)`；带勾的切换项在菜单里用名词标题（`AppDelegate.menuTitle(for:)`）。
  - `ContextMenuProvider` 按命令 ID 或 `DynamicMenuID` 提供查看器右键菜单条目（文件操作、资料库、元数据、显示配置、布局方案注册专门提供者）；未注册专门提供者的命令回退为通用菜单项，执行时经 `CommandRegistry.perform` 并将点中项写入 `CommandContext.selection`。

### 3.8 前端架构

界面的视觉和交互以设计稿为准，见 [docs/design/README.md](design/README.md)。

- 生命周期用 AppKit（AppDelegate）。SwiftUI 只用于设置窗口和小型弹出层。
- 窗口：
  - 每个窗口或标签一个 `ReaderWindowController`，持有自己的 ReaderSession 和停靠布局。
  - `tabbingMode = .preferred`。
  - 恢复：`SessionStore` 写 `session.json`（带版本号，原子写入，去抖 500 ms），按窗口存 frame、选中的标签和各标签的书、停靠布局（各窗口的保存布局，见下文停靠一节，含暂不可用插件面板的位置；共享浮窗只由 `layout.json` 保存）、瀑布流尺寸。页码来自书记忆，关窗和退出前 `flush`。窗口的 `isRestorable` 不用系统恢复。
    - 启动时恢复；同时有要打开的 URL 时，恢复后另开标签。Mock 和其他自检不读不写。
    - 恢复打开由 App 跳过该次历史写入，避免清空或移除的历史在启动后复现；书记忆照常恢复，用户主动打开仍记录历史。Core 的打开回调及资料库接口不变。历史重启自检用 `-MVSessionSelfTest history-write|history-verify` 和同一隔离目录分次启动。
    - 书不在时窗口仍恢复，`session.book` 保留位置，显示错误和重试或连接；书记忆不被覆盖。
    - 文件解析失败时开一个空窗口并显示错误条，不覆盖坏文件，直到用户修好或关掉错误条。
    - 同一本书开在两个标签时，两者共用一份书记忆，恢复到最后保存的页。全屏不进会话，恢复成全屏前的 frame。
- 外观与窗口外观：
  - `AppearanceController`（`App/Shell/AppearanceController.swift`）：唯一将 `GlobalSettings.appearance` 套用到界面的控制器；监听 `SettingsChange.global` 与系统颜色变化，统一把外观模式、强调色模式、三组字体（同步 `Theme.fonts`、递归设置主菜单各级子菜单 `NSMenu.font` 并发出 `Theme.fontsDidChange`）与窗口外观同步到已注册的 `ReaderWindowController` 及浮动面板（`DockCoordinator.setKeepOnTop`），命令与设置页只通过写 `settings.json` 触发更新（外部修改热重载走同一路径）。
  - `Theme` 字体出口（`App/Shell/Theme.swift`）：提供 `Theme.font(_ role: FontRole, size:weight:monospacedDigits:)`、`Theme.defaultSize(_:)`（`panels` 12、`overlays` 12、`menus` 为系统菜单默认字号）、`Theme.fontsDidChange` 与 `Theme.applyMenuFont(to:includeRoot:)`。三组字体分别覆盖面板与列表（`.panels`，表格/列表行高按缩放比调整）、信息叠加层（`.overlays`）及主菜单/右键菜单/下拉按钮（`.menus`）；字号缩放取到 0.5 pt，未安装字体族回退系统字体；各视图收到 `fontsDidChange` 后就地重设字体，不重建面板、不丢滚动位置与选中。
  - `WindowChrome`（`App/Shell/WindowChrome.swift`）：单窗口外观控制器，负责标题栏三态（`shown` / `autoHide` 顶端 6 pt 追踪浮出 / `borderless` 无边框 ⌘ 拖动）、多标签系统标签栏避让、置顶、不透明度、毛玻璃背景下的窗口透明底色，以及全屏前后的状态保存与恢复。
- 状态与错误：
  - `VolumeStatusView` 显示当前书所在卷的 degraded 和 unavailable，状态栏同时显示一行；书整本打不开时由查看器的提示显示，不重复。探测成功后自动重试失败项。
  - 配置错误按文件各一条（`settings.json`、`path-rules.json`、`profiles.json`、`keybindings.json`、`menus.json`、`session.json`、`state.sqlite`），修好后消失。`layout.json` 的错误由停靠框架显示。
- `NSApp.terminate` 不能在主队列的块或主 actor 任务里直接调用：`terminateLater` 的嵌套循环排不空主队列，退出流程的主线程任务永远跑不了。用 `perform(_:with:afterDelay:)`。
- 菜单与快捷键：
  - 主菜单与查看器右键菜单由 `CommandCatalog` 按 `menus.json`（缺省为默认树）生成，经 `MenuBuilder` 与 `ContextMenuProvider` 渲染；`menus.json` 变更后自动热重载。global 作用域的绑定是真正的菜单快捷键，焦点在文本框里或没有窗口时也可用。
  - 其余作用域的绑定只在菜单打开时（`menuWillOpen`）写到菜单项上，关闭后清除，按键一律经 InputRouter 路由。
  - 原因：菜单项一直带着 →、⌘G 这类快捷键时，AppKit 会在按键到达响应链之前匹配它们，菜单项不可用时还会吞掉按键；`menuHasKeyEquivalent` 返回 false 也拦不住（S1-F1 实测）。
- 工具栏：
  - `NSToolbar` 设 `autosavesConfiguration = false`、`allowsUserCustomization = true`，由 `MenuFile.resolvedToolbar` 驱动；窗口启动与 `menus.json` 热重载时同步工具栏项（重建期间抑制写回）。
  - 用户拖放自定义触发 `toolbarWillAddItem` / `toolbarDidRemoveItem` 后，在当前事件循环结束时合并写回 `menus.json`；命令清单中带 `symbol` 的通用命令自动作为可选按钮，可通过 `ReaderWindowController.runToolbarCustomization()` 打开系统自定义面板。
- 停靠框架：
  - NSSplitView 分出左、中、右三栏，底部区在中间栏下方。
  - 每个区放一个面板栈（标签页或上下分割），面板可以拖到别的区。
  - 浮动面板全应用只有一份，是共享的 NSPanel，作用于当前活动窗口。
  - 全屏时停靠区自动隐藏，鼠标靠近边缘时浮出。
  - 全屏只留画面：工具栏、标签栏和菜单栏由系统收起（`willUseFullScreenPresentationOptions`），鼠标碰到屏幕顶部才出现；状态栏收起，只在有消息、进度或输入页码时盖在底部；背景为“自动”、毛玻璃或黑时用纯黑，其他明确选的背景保留；鼠标到底边才浮出 HUD。指针静止 2 秒后连同 HUD 和各个胶囊一起隐藏，移动即恢复。
  - 命名布局方案：`DockCoordinator` 读写 `layout-schemes.json`（v1），对外提供 `saveScheme`、`applyScheme`、`renameScheme(_:to:)`、`deleteScheme(named:)`、`schemesProblem`（解析失败说明，保留上一份有效列表，修好后清零）与 `onSchemesChange` 供设置外观页刷新；`layout.scheme.save` 按名保存当前窗口停靠布局（同名覆盖，缺参数时弹输入框），`layout.scheme.apply` 套用并立即持久化 `layout.json`，`layout.scheme.manage` 打开设置窗口切到外观页并滚动到布局方案节；主菜单“窗口 → 布局方案”经动态子菜单列出已保存方案并在末尾追加“管理布局方案…”。
  - S1-F2 的结论（[报告](reports/S1-F2.md)）：
    - “折叠”就是隐藏：区不占空间，面板与尺寸保留，没有只剩标题条的形态。区头按钮、显示命令、把分隔线拖到边缘，效果相同。
    - 面板浮动后，其他窗口中停靠着的同一面板随之移走。拖回某个窗口后，其他窗口不会自动出现这个面板。
    - 每个窗口的布局只有停靠区是自己的。`layout.json` 只存一份：最近一次改动所在窗口的完整布局，它也是新窗口的默认布局。
    - 保存布局与显示布局（S5-F1、G5）：插件停用或未就绪时，它的面板从显示布局里去掉，但保存布局保留原位与选中项。`session.json`、`layout.json`、`layout-schemes.json` 三个出口一律写保存布局（`DockCoordinator.persistedLayout(of:)`、`savedLayout(of:)`、`current`），显示布局只用于呈现。「暂不可用」不等于用户移除，只有用户关掉面板才从保存布局删除。退出时先停插件再写会话，所以会话不能取 `WindowDock.dockLayout`。
    - 面板在区、窗口、停靠与浮动之间移动时，保留同一实例与视图设置。
    - 只有在 `DockSplitView.mouseDown` 跟踪分隔线期间，尺寸变化才算用户拖动。不能看 `NSApp.currentEvent`：点工具栏后分栏自己调整时，当前事件也是本窗口的鼠标事件，曾把宽度 0 写进布局（S1 手动验收）。读取尺寸时不低于最小值，已保存的 0 能自愈。
    - 浮动面板用 `hidesOnDeactivate`（App 失去焦点时隐藏）和 `fullScreenAuxiliary`（可以浮在全屏窗口之上）。
    - 撤销归属：阅读窗口的文件操作撤销由 `FileOperationController.undoManager` 负责（`groupsByEvent = false`，只接受显式分组）。焦点在文字输入处（`NSText`、`NSTextField`，或 `WKWebView` 及其子视图，见 `ReaderWindow.isEditingText`）时，菜单启用、菜单执行与快捷键都用焦点自己的撤销管理器（网页面板沿响应链取到窗口的 `textUndoManager`），不碰文件操作历史；WebKit 自动登记的编辑撤销若落到文件操作的管理器会抛异常。浮动面板是独立 NSPanel，用系统默认的窗口撤销管理器，不转交阅读主窗的文件撤销。
    - 书架和页面列表是 `CollectionPanel` 的两个子类。面板的样式、尺寸和排序存在 `layout.json` 的面板设置里；区头的 ⋯ 菜单由面板和停靠区共同填充。
- 画布引擎：
  - 基于 NSScrollView，利用它原生的滚动、惯性和捏合缩放。内容是图层池，不为每一项建一个 NSView。
  - LayoutModel 有砌体、网格、纵向条、横向条四种，布局变化时保持可见锚点。
  - 把可见范围和余量回报给预取计划。
  - 同一个引擎服务连续模式、主区瀑布流和画廊面板。
  - S0-F1 的结论（[报告](reports/S0-F1.md)）：
    - 1 万项、120 Hz 下，真实触控板滚动的帧时间 P99 为 8.33 ms。图层数由可见区决定（约 55 个）。
    - 图层内容只用已解码、IOSurface 支撑的图像，避免在提交时复制。
    - 图片突发到达时，每帧设置图层内容的数量有限额。
    - 滚动走 NSScrollView 自己的路径，不在显示链接回调里改滚动位置；卡顿验收用真实的滚动输入。
  - S1-F3 的结论（[报告](reports/S1-F3.md)）：
    - 布局和锚点是纯计算，在 MVLayout。自动场景的 App 侧统计：滚动更新 P99 ≤ 0.33 ms，全量重排 P99 ≤ 0.62 ms。
    - 只排最长前缀的规则适用于砌体和两种条；网格与宽高比无关，所有项都排。
    - 视口尺寸的任何变化都做全量重排，P99 不到 1 ms，不另设只改内容尺寸的路径。
    - 锚点分两种：尺寸、种类、方向变化时取前沿落在视口内的第一项；整体重排时取选中项，没有时取中心项。
    - 缩略图逐项调用 `thumbnail(for:)`，因为项滚出余量时要逐个取消，批量流只能整体取消。请求按项的实际像素尺寸，不封顶 1024。
    - 滚动停止 50 ms 后结算（一个推迟触发时间的计时器），补发请求，并通过闭包 `onVisibleRangeChange` 回报 `visible` 和 `margin` 两个范围，由调用方接到 `ReaderSession.visibleRangeChanged` 或面板的预取。
  - 重排最多两轮（W3.9）：非覆盖式滚动条在临界尺寸上会让视口在宽窄之间来回变（排完出现滚动条，按窄视口排完又隐藏）。第二轮后视口仍在变时，临时关掉 `autohidesScrollers`，按含滚动条的窄视口排，下次重排前恢复。
  - 项本身失败（如书架封面取不到）时 `CanvasItem.isFailed` 为真，显示与缩略图失败相同的错误标记，不请求缩略图；书架重新列出或点击该项时重试。
- 集合组件：列表和详情表格用 NSTableView，网格和瀑布流用画布引擎。
- 查看器：
  - 分页渲染器负责页帧图层、缩放模式计算、设备像素 1:1、放大镜、翻页时保持缩放与位置，以及以光标为中心缩放。
  - 分页时没有绑定命令的 ↑、↓ 滚一段，PageUp、PageDown 滚一屏，到头或没超出视口时翻页；竖条和瀑布流的 PageUp、PageDown 滚一屏，横条翻页。这四个键不进快捷键清单，用户绑了命令就按命令走。
  - 图片上下超出视口时，滚轮和触控板滚到头后由 `EdgeTurn` 判断翻页：滚轮停一下再滚，或到头后接着滚几格；触控板重新起手再推一段，惯性不翻，一次手势最多翻一页。滚着往后翻停在下一页顶部，往前翻停在上一页底部。
  - 翻到第一页、最后一页，或没有上一本、下一本时，状态栏用文字说明；翻页越界的提示音只在没有脚本订阅 `pageEnd` 时响（自带的“读完询问下一本”只处理最后一页）。
  - 缩放手势结束后，按新的设备像素尺寸重新请求图像；超过上限时请求原图或分块。
  - 视频用 AVPlayerLayer，每个窗口只有一个活动的播放器。双页里有两个视频时，播放当前页（点选或从画廊点开的那一页），另一页显示封面和播放按钮，点它换播；换回来接着原来的位置。
  - 视频悬停预览：画布与视频页共用 `VideoPreviewLoader`（按 `ContentIdentity` 向管线请求 `.near` 预览帧流，代次隔离丢弃旧请求晚到帧）。画廊视频项停留 150 ms 后随光标横向位置切换图块内容、进度线与时间角标，移出恢复封面并取消请求；点击预览中的视频从当前预览时间起播（`CanvasView.previewTime(at:)` → `PagedViewerView.startVideo(at:for:)`）。分页视频页的进度条上方悬停（含上下 6 pt 余量）显示 160 pt 宽预览浮层与等宽时间，夹在视频页边缘内，移出立即隐藏并取消请求；由 `GlobalSettings.videoHoverPreview` 控制，设置「浏览」页「视频」节可切换。
  - 视频画廊以 signpost 记录鼠标进入、取帧开始、首帧提交图层、20 帧交付、取消和结束；请求编号仅供关联观测，不含文件名。读取回落结合卷健康快照观察，进程内存另行采样。
  - 分页翻页以 signpost 记录调用、图像缓存查询及命中来源、图像就绪、图层赋值及事务提交；这些事件不包含文件名。图层事务提交表示提交给 Core Animation，不代表屏幕已呈现。
  - 图层用点，`ViewerTransform` 和 `PageFrameFit` 用设备像素；`decodeSize` 是向管线请求的尺寸（半页时是整页），`pixelSize` 是在视口中占的尺寸。
  - 连续和瀑布模式包 `CanvasView`，分页和连续之间切换时保持当前页。瀑布流尺寸按窗口保存在 `session.json`。
  - `CanvasView` 在 Debug 构建只在合成滚动进行期间（`SyntheticScroll.during`，调试接口的 `scroll` 命令和查看器自检）关掉响应式滚动，否则收不到合成事件；结束后恢复系统默认。开着调试接口时用户的真实滚动（`record-trackpad.sh` 录制）保持响应式滚动，`state` 的 `responsiveScrolling` 为真。
- 调试接口（`App/Debug/DebugSocket.swift`，只在 Debug 构建编译，只在传 `-MVDebugSocket <路径>` 时开启，权限 0600）：
  - Unix 域套接字，一行一个 JSON。请求 `{"id":1,"command":"state","args":{}}`，响应 `{"id":1,"ok":true,"result":{…}}` 或 `{"id":1,"ok":false,"error":"…"}`。不同连接可同时等待，命令在主线程执行，等待异步操作时允许其他命令读取状态。验收以 `open -n -g` 启动独立实例（`record-trackpad.sh` 给用户录制，仍用 `open -n -a`），套接字使用不超过 103 字节的绝对路径；support、cache 和 layout 均指向隔离目录，按本次实例的 PID 管理，退出结果以进程实际退出为准。测试实例（含 Mock）缺 `-MVSupportDirectory`、`-MVCacheDirectory`、`-MVLayoutFile` 任一项时，`AppDelegate` 的 `#if DEBUG` 分支打印 `FAIL` 后以 64 退出，不碰用户目录。
  - 不干扰用户：调试接口和自检不调用 `NSApp.activate()`。测试实例（传了调试接口或任一自检参数）的第一个窗口放在 `maximumFramesPerSecond` 最大的屏（本机是内置屏）可见区域中央，窗口出现时只用 `orderFrontRegardless` 抬到最上面，见 `App/Debug/TestPresentation.swift`，挂在 `AppDelegate` 的 `#if DEBUG` 分支里，Release 不变。

    | 命令 | 参数 | 结果 |
    |---|---|---|
    | `perform` | `command`（CommandID）、`arguments?` | 经 `CommandRegistry` 在前台窗口执行；`panel.settings` 用 `panel`（`bookshelf` 或 `pageList`）、`style?`、`itemExtent?` 修改面板设置 |
    | `open` | `path`、`page?`（从 0 开始） | 打开完成后返回窗口状态；打不开时 `ok: false` |
    | `resize` | `width`、`height`（点，内容区） | 调整前台窗口，返回窗口状态 |
    | `scroll` | `dx`、`dy`（点，负的 `dy` 向下）、`steps`、`intervalMs`；连续滚动另用 `durationMs` | 按 began、changed、ended 生成滚轮事件，经 `NSApp.sendEvent` 发到查看器中央；`durationMs > 0` 时持续滚动，到边界后反向。返回 `events`、`windowFront`、`responsiveScrolling`（滚动期间的值，应为假），连续滚动还返回 `scrollMovements` |
    | `state` | — | `windows[]`、`volumes[]`、`fileErrors[]`、`residentBytes`、`footprintBytes`、`memory`、`cacheBudgets`、`library`、`profiles`、`profilesError` |
    | `quit` | — | 正常退出流程 |

  - `windows[]`：`book`、`page`、`frame`、`frameCount`、`browseMode`、`scaleMode`、`zoom`、`viewport`（点）、`visibleRange`（`[起, 止)`，分页模式是当前页帧）、`loadError`（整本书或当前分页的加载错误）、`lastDisplay`（`{page, quality, milliseconds}`，从翻页调用到目标质量图设到图层的用时，只有分页模式）。
  - `windowFront`：窗口可见、`occlusionState` 含 `.visible`、所在屏是内置屏（`CGDisplayIsBuiltin`），不要求 App 处于激活状态。另有三个只读字段：`windowScreen`（`displayID`、`name`、`builtin`、`frame`、`visibleFrame`、`maximumFramesPerSecond`）、`windowFrame`（`[x, y, 宽, 高]`，全局坐标，点）和 `appActive`。
  - 验收用只读字段：`prefetchIdle`、`prefetchInFlightCount`、`windowFront`、`windowScreen`、`windowFrame`、`appActive`、`responsiveScrolling`、`docksVisible`、`hudVisible`、`firstScreenThumbnailMilliseconds`、`itemCount`、`effects`（`colorAdjust` 六个值或 `null`）、`effectsEnabled`、`background`、`effectFilterCount`（主视图效果挂点上实际挂着的滤镜数）；`volumes[]` 另有 `inFlight` 和 `bulkInFlight`（bulk 通道在途读取数，nas-fault 据此确认在途后注入）；`pageSlots` 返回各页的 `page`、`hasImage` 和 `quality`，可确认初始页图层已就绪。`panels` 返回书架和页面列表的 `style`、`itemExtent`、`sort`，`tiles` 返回当前分块的 `requested`、`cancelled`、`inFlight` 计数。
  - `memory` 返回 `rawBytes`、`decodedBytes`、`thumbnailMemoryBytes`、`preloadBytes`、`inFlightBytes` 和 `waitingTasks`；`cacheBudgets` 返回对应四项内存预算以及 `thumbnailDiskBytes`、`browseDiskBytes` 两项磁盘预算。
  - `footprintBytes` 是进程的物理内存 footprint；`residentBytes` 是驻留大小，两者口径不同。`windows[].canvasCacheBytes` 返回主区以及停靠的页面列表和书架画布当前仍在 `NSCache` 中的图像成本；它们可能与管线共享图像，不能直接相加当作实际占用。
  - `library` 返回 `historyCount`、按时间从新到旧的 `history`（`book`、`openedAt`）、完整 `bookmarks` 树（文件夹为 `folder`、`children`，书为 `book`、`label`）、`playlists`（`id`、`name`、`count`、`recent`）。服务没有资料库时为 `null`；读取失败时为含 `error` 的对象。
  - 合成滚动和屏幕状态有关：屏幕锁定时事件不生效。
  - 首屏计时的状态机和可见缩略图回报（`ReaderWindowController` 的 `beginFirstScreenThumbnails` 等、`CollectionView.onVisibleThumbnails`、`CanvasView.onImageApplied`）只在 Debug 编译，Release 二进制里没有这些符号。
- 自检：`-MVSelfTest`（外壳）、`-MVDockSelfTest <阶段>`、`-MVViewerSelfTest`、`-MVPanelSelfTest`、`-MVSettingsSelfTest`、`-MVSessionSelfTest <阶段>`、`-MVFileOpsSelfTest YES|net-kill|net-verify`（后两个是网络卷验收，见 S3-F2 报告）、`-MVLibrarySelfTest YES`（真实服务，历史、书签、播放列表与虚拟书；必须加 `-MVSelfTestActivate YES`，点击、拖放、按键走真实事件，右键菜单取视图的菜单后执行其动作，弹出按钮选择后发送其动作；详见 [S3-F1 报告](reports/S3-F1.md)）、`-MVEffectsSelfTest render|panel`（`render` 验效果滤镜挂点、背景、开关与复制/拖出调色 PNG；`panel` 验效果面板、调色滑块、背景、显示配置保存/套用/全局/路径规则与 `profiles.json` 错误恢复）、`-MVInputSelfTest viewer|settings`（`viewer` 验右键手势与右键菜单共存、Esc 取消、点击区域与拖动互斥、滚轮分派与自定义绑定、`menus.json` 驱动主菜单/右键菜单热重载与解析失败提示、模型驱动工具栏写回及命名布局方案；`settings` 验设置窗口的快捷键页多键录制/冲突替换/恢复默认、鼠标与触控板页点击区域/滚轮/手势录制与冲突提示、菜单与工具栏页右键菜单与主菜单树编辑/热重载/恢复默认及工具栏预览与自定义入口）、`-MVAppearanceSelfTest chrome|background|fonts|settings`（`chrome` 验标题栏三态与自动隐藏顶端浮出、多标签标签栏避让、无边框 ⌘ 拖动、置顶与浮动面板跟随、不透明度及全屏前后恢复、`settings.json` 热重载、深浅色与强调色热刷新，并在结束后拉起 `-MVAppearanceSelfTest restart-verify` 子进程验跨进程保持；`background` 验毛玻璃窗口透明底色、按图边缘取色及取消/换书防覆盖、效果面板 8 色块与显示配置、浅深色及中英文下背景区无截断；`fonts` 验 `.panels` / `.overlays` / `.menus` 三组字体实时切换、行高缩放、书架选中与滚动保持、未知字体回退系统字体及删除 `fonts` 后恢复基线；`settings` 验外观页主题/字体/窗口真实事件交互、布局方案保存/重名提示/改名/覆盖/删除/套用、多窗目标选择与无窗禁用、`layout-schemes.json` 解析失败容错、“管理布局方案…”跳转，以及 680/640 宽度下 10 页签单行居中与窗口菜单模型对照；需传独立 `-MVSupportDirectory`、`-MVCacheDirectory`、`-MVLayoutFile`，涉及全屏与真实点击的模式经 `open -n -W -a <App> --args …` 并加 `-MVSelfTestActivate YES` 运行）、`-MVVideoPreviewSelfTest gallery|viewer|settings`（用 `Fixtures/local/generated/video/` 验证画廊悬停切帧/封面防覆盖/取消/缓存与跨进程重启/代次隔离/无元数据/列表与滚动排除/主区滤镜与点击起播、分页视频进度条浮层与取消、以及设置浏览页「视频」开关读写与中英文不截断，并输出深浅色截图到 `-MVSelfTestOutput`）、`-MVScriptSelfTest commands|events|external|settings`（隔离临时目录自建夹具与脚本；`commands` 验脚本热加载同步命令清单、`⌃M` 真实按键执行与删后容错、`menus.json` 自定义主菜单与 `DynamicMenuID.scripts`、页面列表/查看器右键目标与空态禁用、跳到中间页、`mv.page`/`mv.book`/`mv.open` 四类书往返、`mv.confirm` sheet 取消/主线程响应/`stopAll` 关框、`mv.storage` 落盘重载及中英文翻译；`events` 验无脚本 `dispatchCount == 0`、单双页首末页真实按键触发 `pageEnd` 切书、300 ms `pageChanged` 不拖慢预载翻页及关窗/选中项快照隔离；`external` 注入 `applicationOpener` 替身验普通页与 zip 页应用类外部命令、特殊文件名 Shell `sips` 输出进日志与状态栏、程序不存在报错、目标文件已不可达时报错并写日志及 `external-commands.json` 写坏容错；`settings` 经真实事件操作设置「扩展」页，验主菜单「脚本 › 管理脚本与外部命令…」打开定位、放入脚本 2 秒内入表、语法错误标红与行号及修复恢复、死循环脚本运行中与 1 秒内停止且期间窗口可操作、外部命令新建/编辑/删除同步 `external-commands.json` 与主菜单及写坏 JSON 错误横幅与恢复、以及输出区 `console.log`/外部命令输出与错误行 danger 色，并在 `-MVSelfTestOutput` 输出整页截图）、`-MVPluginSelfTest commands|sources|filters|settings|panels`（隔离临时目录自建插件夹具；`commands` 验插件启用/禁用与热加载同步命令清单及菜单、`plugin.<plugin>.<command>` 快捷键与真事件执行、事件分派仅在有订阅者时运行、`network`/`commands` 权限开关拦截进日志与状态栏、无破坏性 `plugins.json` 解析失败容错及中英文菜单；`sources` 验主菜单「文件 › 打开来源」、本地 HTTP 测试服务器驱动的数据源列表/目录/zip/单图打开、直链下载与书签/历史/不可达来源恢复及重试、`Location.Root.displayName` 展示与删除/禁用来源回退；`filters` 验 `PluginSupport/python/macview_plugin.py` 打包到位、主区异步滤镜替换与先原图后替换、单页前后帧预热、滤镜关闭与切图取消、连续滚动仅处理可见项、动图/视频/大图跳过、插件崩溃错误提示且不阻断原图浏览与状态栏提示；`settings` 经真实事件操作设置「扩展」页「插件」一节与效果面板「插件滤镜」，验「管理来源…」打开定位、拷入插件 2 秒入表、清单错误标红行列原因与无开关、外部程序与 JS 两种权限确认表单及权限变更重新同意、死循环插件计时与 1 秒停止且窗口可操作、来源实例增删改与 `plugin-secrets.json` 权限 600 及编辑留空不改密码、效果面板灰度/参数/处理中/停用灰显与显示配置恢复，并在 `-MVSelfTestOutput` 输出插件一节、两种权限表单、来源编辑与效果面板截图；`panels` 验动态面板注册与停靠区/浮动位置保留、scheme 加载与越界/跨插件拦截、`mv` 异步桥与权限拒绝、无/有 `network` 权限与撤销重建、外部导航/iframe/`window.open` 拦截、深浅色与 `--mv-accent`/`--mv-font-family`/`--mv-font-size` 就地更新、文件改动自动重建、错误与 `console.*` 日志转发、死循环探测与重建恢复、单/多窗/浮动事件推送与 `pageChanged` 合并、`pluginPanels` 菜单与快捷键同步、以及 `page-notes` 示例插件笔记保存与冷重启恢复，并在 `-MVSelfTestOutput` 输出面板截图）、`-MVDataTransferSelfTest dialogs|export|import-verify|revert-verify|fresh|fresh-verify|errors|rollback|rollback-verify`（隔离目录验证用户数据导出／导入全流程：`dialogs` 经真实 `NSSavePanel`、`NSOpenPanel` 与确认框配合 `NSApp.sendEvent` 验默认文件名、忙碌期间菜单禁用与拒绝重入、回车取消删暂存不重启、点「导入并重启」才经 `AppRelauncher` 重启；`export`→`import-verify`→`revert-verify` 串联造齐 16 项数据导出 0600、进度表单与主线程计时器、③ 密码警示、⑤ 确认取消与重启接力、17 项数据含 `page-notes` 停靠笔记与本地 Basic Auth WebDAV 来源免密打开、`plugin-secrets.json` 0600、⑦ 完成提示与自动备份反悔；`fresh`→`fresh-verify` 验空目录导入与缺失本机路径书签变灰；`errors` 验三种坏文件 ⑥ 原因与逐文件哈希不变；`rollback`→`rollback-verify` 注入替换中途失败验 ⑧ 回滚提示与数据不变，并在 `-MVSelfTestOutput` 输出 ③⑤⑥⑦⑧ 截图）。截图输出到 `-MVSelfTestOutput`，`-MVAppearance dark|light` 选外观，`-AppleLanguages '(en)'` 选语言。依赖事件和前台窗口的项要在屏幕解锁时运行。自检默认不激活 App，离不开键盘焦点的项走未激活的回退或记 `SKIP`；加 `-MVSelfTestActivate YES` 才激活，留给用户键鼠空闲时跑；这时要经 LaunchServices（`open -n`）启动才拿得到前台，进不了前台的自检直接失败，汇总前打印前台采样比例。自检的临时文件放在 `-MVSupportDirectory` 下的 `selftest-tmp/`，不写持久偏好。结果行是 `SELFTEST OK|FAILED n commit=… cdhash=…`。
- 观测：用 os_signpost 标记帧时间和请求延迟，用 Instruments 的 Animation Hitches 验收。
- 构建身份：构建阶段“记录源码提交”把 `git rev-parse HEAD`（工作树有改动时加 `-dirty`）写进 Info.plist 的 `MVSourceCommit`。验收证据和录制都记 App 的 commit 与 CDHash，`run.py --g2` 只认与被验收 App 一致的证据，见 [S2-T2 报告](reports/S2-T2.md)。

### 3.9 P1 扩展点

- 数据源插件（S5-T2 阶段 1 已实现 Core）：`PluginSourceProvider` 以 `ContainerProvider` 注册到 `SourceRegistry`，处理 `.plugin(id: "source/<UUID>")` 的单层非压缩包位置；组合根先登记 `ArchiveProvider`（单层读取按根分派到插件来源或文件系统）再登记 `PluginSourceProvider`，使远端目录中的 zip/tar 与本地同样可浏览，视频走 `ByteSourceAsset`；直链下载经 `HTTPByteSource`（每来源 4 并发、按 `IOPriority` 排序，200 回退存入共享 `ExtractStore`），冷启动直开某页自动回填父目录。来源密码单独存在 `plugin-secrets.json`（权限 0600），不进 `plugins.json`。
- 插件宿主与脚本命令（S5-T2 阶段 1 已实现 Core）：`MVPlugins` 扫描监视 `Plugins/<id>/manifest.json`，提供 JS（专用线程常驻 `JSContext`，复用 `MVScripting.JSBridge`，权限检查 `network`/`commands` 在模块内完成）与外部程序（独立进程组 stdio 按行 JSON-RPC 2.0，按需启动、闲置 5 分钟退出、崩溃自动重启）两种运行时；默认文件菜单新增 `DynamicMenuID.sources`（「打开来源」），应用侧接线已随 S5-T2 完成。外部程序插件按完全信任处理：清单权限只约束经宿主的调用，不是系统沙盒。
- HTML/JS 面板（S5-F1）：Core 侧清单支持 `panels` 声明（`PluginPanelDeclaration` / `DockEdgeName`），只有面板的插件可省略 `runtime` 且不建运行时连接；`PluginHost.panelCall` 为面板调用应用 API 的唯一入口（校验启用、同意与 `commands` 权限，拒绝或失败写入 `PluginHost.log`）；`MVLayout` 的 `DockLayout.sanitized` 保留 `plugin.` 前缀面板，`displayed(available:)` 与 `merging(unavailableFrom:available:)` 分离显示布局与保存布局；`MVCommands` 新增 `DynamicMenuID.pluginPanels` 位于「窗口」菜单面板一节末尾。App 侧 `DockPanels` 改为「内置 + 插件」动态注册表，`PluginCoordinator` 随已启用且就绪（`.ready`/`.running`）插件同步面板类型（ID `plugin.<插件>.<面板>`）、显示命令（`plugin.<插件>.panel.<面板>`，全局作用域）与快照更新；`PluginWebPanel` 每实例一个非持久 `WKWebView`（`isInspectable = true`），通过 `macview-plugin://<id>/` 自定义 scheme 仅读本插件目录、无 `network` 权限时装 `WKContentRuleList` 拦截 `http(s)`/`ws(s)`、主框架与子框架仅允许本插件地址并禁止开新窗；文档开始注入 Promise 垫片 `window.mv`（`book`/`page`/`pages`/`selection`/`command`/`goTo`/`open`/`toast`/`confirm`/`prompt`/`storage.get|set|remove`/`on`/`off`，每次调用开始时固定作用窗口与选择快照，桥经 `WKScriptMessageHandlerWithReply` 校验主框架与来源后转交 `PluginHost.panelCall`）、外观 CSS 变量（`--mv-accent`/`--mv-font-family`/`--mv-font-size`，外观或面板字体变化时就地更新，深浅色走 `prefers-color-scheme`）以及 `window.onerror`/`unhandledrejection`/`console.*` 日志转发（跳过已由 `panelCall` 记录的桥拒绝）；递归 FSEvents 监视插件目录 300 ms 去抖重建；按代次与队列单路投递 `bookOpened`/`pageChanged`（合并最新）/`pageEnd`/`windowStateChanged`/`targetChanged`（无监听时不构造载荷）；在事件投递、面板可见时按需发一次 `40+2`（3 秒超时）检测无响应，崩溃或卡死时显示原因与「重新载入」按钮并以新 configuration 与非持久存储重建。示例插件位于 `Examples/Plugins/page-notes/`。
- 停止与恢复的保证范围（G5 复核）：分三层，彼此不能互相代替。界面恢复：面板重建、错误页消失即可继续操作。请求取消：宿主调用与在途请求取消，结果不再交付。线程与进程退出：JS 死循环依赖非公开 `JSContextGroupSetExecutionTimeLimit`，符号缺失时只能在下一次调用 `mv` 时停，不调 `mv` 的纯计算循环停不下（JS 插件的 30 秒执行上限同样依赖它）；外部程序按进程组 TERM、250 ms 后 KILL，自行脱离进程组的子进程不一定能结束；卡死网页重建后，旧 WebContent 进程可能继续占一个 CPU 核直到 App 退出。界面上「已停止」「已重新载入」只表示前两层。
- 显示配置（S4-T1 已实现）：`DisplayProfile` 存进 `profiles.json`，按所选组保存 `BookSettings` 子集，套用时按模板语义经 `BookSettings.merge(_:)` / `ResolvedBookSettings.applying(_:)` 写入对应设置层，不新增层级。
- 效果链（S4-T1 已实现调色，S5-T2 阶段 1 新增插件滤镜 Core）：`ColorAdjust`、`PluginFilterEffect`、`Effect`（`.colorAdjust` / `.plugin`）、`EffectChain`、`ViewerBackground` 放在 `MVSettings`；调色在前端呈现时用 Core Image 实时应用，插件滤镜经 `MVPipeline.PluginFilterExecuting`（由 `MVPlugins.PluginFilterRunner` 实现、单插件串行、取消出队）与 `ImagePipeline.filteredImage` 产出派生图并进 `caches.browse` / `decoded` / `preload` 缓存，缓存键含插件版本与参数规范 JSON 的 SHA-256 前 16 位。

## 4. Core 协议契约

契约已由 S0-T4 落成代码，实现时的调整已在 G0 并入本节。字段与默认值、行为约定等细节以代码和文档注释为准，说明见 [S0-T4 报告](reports/S0-T4.md)。修改公开接口时同步更新本节。

**用户数据归档（MVServices）**

- `UserDataItem` 的 16 项包含 12 个 JSON 文件（`settings.json`、`keybindings.json`、`menus.json`、`path-rules.json`、`profiles.json`、`layout.json`、`layout-schemes.json`、`session.json`、`external-commands.json`、`script-storage.json`、`plugins.json`、`plugin-secrets.json`）、两个数据库（`state.sqlite`、`library.sqlite`）和两个目录（`Scripts/`、`Plugins/`）。布局文件使用调用方提供的路径。导出只收录存在的项，导入后这 16 项与归档一致，缺项会删除本机对应项。缓存、`transfers.json` 和其他清单外文件保持原样。
- 格式 1 使用 ZIP。顶层 `manifest.json` 包含 `format`、`appVersion`、`appBuild`、`createdAt`（ISO 8601）、`host`、`summary` 和 `items`，载荷位于 `data/`。SQLite 用独立只读连接执行 `VACUUM INTO`，归档只收主文件。历史、书签条目、播放列表数取自资料库快照，脚本数为 `Scripts/` 顶层的 JS 文件数，插件数为 `Plugins/` 下含 `manifest.json` 的子目录数。目录内保留文件权限与符号链接。归档含明文来源密码，导出文件以 0600 原子写入，覆盖已有文件时同样生效。
- `export`、`stage` 和 `applyPendingImport` 均要求 App 通过 `appValidators` 提供会话、布局及布局方案的校验。其余 JSON 项复用各自存储的版本与解码规则。手动导出与导入前备份共用打包函数，对即将归档的 JSON 副本执行与暂存相同的版本和解码校验。校验未通过的项从 `data/` 和 `manifest.items` 中略去，日志只记项名。恢复该归档时删除本机对应项，存储使用默认值。SQLite 快照失败会终止导出或备份。
- `UserDataArchive.stage` 先检查相对条目路径，再在 `.import-staging/` 核对清单、种类和完整性。JSON 校验失败或 SQLite 未通过 `quick_check` 时拒绝整个归档并清理暂存。确认时 `commitStaged` 核对本次 token 并写入 `ready`，取消时 `discardStaged` 删除暂存。
- 启动时 `applyPendingImport` 先处理上次替换记录。新导入须有 `ready`，无标记的暂存直接清除。有标记时先按同一格式备份至 `Backups/before-import.macviewdata`，仅保留最近一份。写入每项原先是否存在的回滚记录后再整体替换，原 SQLite 连同 `-wal`、`-shm` 保存。恢复 `plugin-secrets.json` 的 0600 权限后标记已提交，再依次清理暂存和回滚目录。
- 替换失败或中断时按记录恢复原文件并清除本次新增项，恢复可重复执行，期间保留已有备份。已提交的记录只需完成清理。恢复失败时保留现场并返回 `.recoveryFailed`，App 在创建服务前退出。

```swift
// MVFoundation
public struct Location: Hashable, Sendable, Codable {
    public enum Root: Hashable, Sendable, Codable { case local; case network(scheme: String, host: String, share: String); case plugin(id: String) }
    public var root: Root
    public var layers: [[String]]
    public static let playlistRootID: String
    public static func playlist(_ id: UUID) -> Location
    public var playlistID: UUID? { get }
    public var prefixKey: String { get }   // 相等或以 prefix + 分隔符开头，与 hasPrefix 等价
    public func canonicalJSONData() throws -> Data   // sortedKeys 编码的稳定 JSON 字节
    public func canonicalJSONKey() throws -> String   // sortedKeys 编码的稳定 UTF-8 JSON 字符串键
}
public struct ContentIdentity: Hashable, Sendable, Codable { public var location: Location; public var size: Int64; public var modificationNanos: Int64; public var checksum: UInt32?; public var cacheKey: String { get } }
public struct PixelSize: Hashable, Sendable, Codable { public var width: Int; public var height: Int }
public struct ImageMetadata: Sendable, Codable, Hashable { public var pixelSize: PixelSize; public var frameCount: Int; public var duration: Double?; public var capturedAt: Date?; public var colorSpace: String?; public var rating: Int?; public var tags: [String]? }   // pixelSize 已按 EXIF 方向换算；rating 0–5（nil 表示无）；tags nil 表示未读到，[] 表示为空
public enum ArchiveFormat: String, Sendable, Codable { case zip, tar, tarGzip, gzip }
public enum EntryKind: Hashable, Sendable, Codable { case directory, archive(ArchiveFormat), image, video, other; public init(fileName: String) }   // init 按扩展名判断，不读内容
public struct Entry: Hashable, Sendable, Codable { public var identity: ContentIdentity; public var name: String; public var kind: EntryKind; public var created: Date? }   // location、size、modified 由 identity 计算
public struct SessionID: Hashable, Sendable { public let raw: UUID }
public enum JSONValue: Hashable, Sendable, Codable { case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue]) }
public enum Availability: Sendable, Hashable { case available, missing, volumeUnavailable(Location.Root) }   // MVLibraryData 重新导出
public enum FileChange: Sendable, Hashable { case added(Entry), removed(Location), moved(from: Location, to: Entry), rewritten(Entry, previous: ContentIdentity, metadata: ImageMetadata) }   // rewritten：仅改写元数据，metadata 由写入时内存字节探测得到
public enum ConflictPolicy: String, Sendable, Codable { case appendNumber, skip }
public enum TransferMode: String, Sendable, Codable { case move, copy }
public enum ResampleFilter: String, Sendable, Codable { case lanczos, nearest }   // MVSettings 也要用，所以放在这里
public enum NameOrder { public static func compare(_ lhs: String, _ rhs: String) -> ComparisonResult }   // 数字感知与中文拼音排序

// MVIO
public enum IOPriority: Int, Sendable, Comparable { case visible, near, book, adjacent, background }   // 按声明顺序，visible 最高
public struct IORequestGroup: Hashable, Sendable { public let id: UUID; public init(id: UUID = UUID(), operation: Bool = false) } // operation 为 true 时启用操作级无进展期限
public protocol ByteSource: Sendable {
    var identity: ContentIdentity { get }
    func read(_ range: Range<Int64>, priority: IOPriority, group: IORequestGroup?) async throws -> Data
}
public struct FileLease: Sendable { public let url: URL; public init(url: URL, holder: (any Sendable)? = nil) }
public protocol ContainerProvider: Sendable {
    func canHandle(_ location: Location) -> Bool
    func children(of container: Location, priority: IOPriority) -> AsyncThrowingStream<[Entry], any Error>   // 分批返回
    func entry(at location: Location) async throws -> Entry
    func open(_ location: Location) async throws -> any ByteSource
    func fileLease(for location: Location) async throws -> FileLease   // 压缩包内的条目解出到 extract/，持有者释放后才可以淘汰
}
public enum VolumeState: Sendable, Equatable { case healthy, degraded(String), unavailable }
public struct VolumeHealth: Sendable { public var root: Location.Root; public var state: VolumeState; public var inFlight: Int; public var bulkInFlight: Int; public var stuck: Int }   // inFlight 是两个通道执行中的调用数，bulkInFlight 是其中大块读取通道的
public enum IOError: Error, Sendable { case timeout, cancelled, volumeUnavailable(Location.Root), volumeDegraded(Location.Root), notFound(Location), alreadyExists(Location), crossVolume, unsupported(Location), unsupportedFormat(Location, String), corrupted(Location, String), underlying(String) }   // volumeDegraded：卷连续超时，暂停访问；unsupportedFormat：位置和实际格式名（RAR、7z）
public protocol SourceRegistry: Sendable {
    func provider(for location: Location) throws -> any ContainerProvider
    func location(for fileURL: URL) async throws -> Location   // 打开面板与拖放的入口；要查询卷信息，所以是异步的
    func volumeHealth() -> AsyncStream<[VolumeHealth]>
}
extension Location.Root {
    public static func network(fileSystem: String, source: String) -> Location.Root?   // 从 statfs 挂载来源解析网络根
    public func mountPoint() -> String?   // 只读 getfsstat(MNT_NOWAIT) 查询当前网络卷挂载点
    public var mountURL: URL? { get }     // “连接”按钮交给 NSWorkspace 打开的 smb:// 或 nfs:// URL
}
public struct IOConfiguration: Sendable { public var local, network: Channels; public var smallReadLimit: Int; public var deadline: Duration; public var degradeAfterTimeouts: Int; public var probeInterval: Duration; public var helperExecutable: URL?; public init(helperExecutable: URL?) }   // Channels：metadata、bulk 并发与 chunk
public enum FileIORequestContext { @TaskLocal public static var group: IORequestGroup?; @TaskLocal public static var priority: IOPriority? } // 请求组与打开来源时的优先级；未指定时按可见请求处理
public final class IOScheduler: Sendable {
    public init(configuration: IOConfiguration)
    public func cancel(_ group: IORequestGroup)                       // 排队中的出队，之后的新请求立即失败
    public func setPriority(_ priority: IOPriority, for group: IORequestGroup)
    public func currentVolumeHealth() -> [VolumeHealth]               // 当下快照，不订阅或发布流
    public func volumeHealth() -> AsyncStream<[VolumeHealth]>   // 锁内只改订阅表并复制要发的值，锁外再 yield/finish；持锁发布会和订阅方取消时的任务锁反转（S3-F1 关窗口卡死）
    public func shutdown()                                            // 杀掉辅助进程，不等卡住的调用
}
public enum FileSystemItemType: Sendable, Equatable { case regular, directory, symbolicLink, other }
public final class FileSystemProvider: ContainerProvider {
    public init(scheduler: IOScheduler)
    public func prepareRetry(at location: Location) async throws // 等旧超时调用及已弃用辅助进程退出，再探测卷；可取消
    public func itemWithoutFollowingLinks(at location: Location) async throws -> (entry: Entry, type: FileSystemItemType) // lstat，返回链接自身
    public func readUncached(_ location: Location, range: Range<Int64>, priority: IOPriority) async throws -> Data // 每次新开、F_NOCACHE、读后关闭
    public func createFile(at location: Location) async throws
    public func write(_ data: Data, at offset: Int64, to location: Location, priority: IOPriority) async throws
    public func finishFile(at location: Location, modificationNanos: Int64?) async throws
    public func rename(_ source: Location, to target: Location, exclusive: Bool) async throws
    public func makeDirectory(at location: Location) async throws
    public func remove(_ location: Location) async throws
    public func moveToTrash(_ location: Location) async throws -> Location
    public func isNetworkVolume(_ location: Location) throws -> Bool
    public func volumeRoot(of location: Location) throws -> Location
    public func mountedNetworkRoots() -> [Location]
}   // 只接受一层 Location；写入经调度器；网络卷不支持系统废纸篓
public final class FileSourceRegistry: SourceRegistry { public init(scheduler: IOScheduler); public let scheduler: IOScheduler; public let fileSystem: FileSystemProvider; public func register(_ provider: any ContainerProvider); public func currentVolumeHealth() -> [VolumeHealth] }   // provider(for:) 先问登记的 provider，再交给 fileSystem；压缩包 provider 由组合根登记；健康快照直接读取调度器
public enum IOHelper { public static func runIfRequested() }   // 宿主 main 开头调用：作为辅助进程启动时进入请求循环，不返回
public final class ByteSourceAsset: Sendable {
    public let asset: AVURLAsset
    public init(source: any ByteSource, priority: IOPriority = .visible)
    public func invalidate()   // 可重复调用；挂起及后续加载请求以 CancellationError 结束，不再调用 ByteSource.read
}   // 网络卷与单层插件来源视频经 AVAssetResourceLoader 读取；调用方持有它直到不再用 asset
public final class ExtractStore: Sendable {
    public let directory: URL
    public init(directory: URL, budget: Int64 = 10 << 30) throws
    public func temporaryURL() -> URL
    public func acquire(_ key: String) -> ExtractLease?
    public func install(_ temporary: URL, key: String, size: Int64, pathExtension: String = "", fileName: String? = nil) async throws -> ExtractLease // UUID 子目录隔离同名文件；传入原名时供外部应用显示
}   // 启动轮换目录并在后台回收旧内容；组合根建一份共享实例给 ArchiveProvider 与 PluginSourceProvider
public final class ExtractLease: Sendable { public let url: URL; public let size: Int64 }

// MVMetadata
public struct XMPFields: Sendable, Hashable, Codable { public var rating: Int?; public var tags: [String]? }   // nil 表示不改；写入时 rating=0 清除评分，tags=[] 清除 dc:subject
public enum MetadataWritability: Sendable, Equatable { case writable, unsupportedFormat(String), insideArchive }
public enum MetadataError: Error, Sendable, Equatable { case unsupportedFormat(String), verificationFailed, encodeFailed }
public struct ImageDetails: Sendable, Hashable {
    public var pixelSize: PixelSize?; public var format: String?; public var colorSpace: String?
    public var cameraMake, cameraModel, lens: String?; public var focalLength, aperture, exposureTime: Double?; public var iso: Int?
    public var capturedAt: Date?; public var latitude, longitude: Double?; public var fields: XMPFields?
}
public enum MetadataFormat { public static func writability(fileName: String, header: Data?) -> MetadataWritability }   // 按文件头识别 JPEG/TIFF/HEIC；无头按扩展名
public enum XMPReader {
    public static func fields(fromHeader data: Data) -> XMPFields?   // 前 64 KB；xmp:Rating 优先，回退 MicrosoftPhoto:Rating（1/25/50/75/99→1–5，0→nil）；dc:subject
    public static func details(fromHeader data: Data) -> ImageDetails?
}
public enum XMPWriter {
    public static func write(_ change: XMPFields, into original: Data) throws(MetadataError) -> Data   // 内存改写并逐字节校验扫描段（JPEG）或首帧像素（TIFF/HEIC），失败抛 verificationFailed
}

// MVFileOps
public struct Relocation: Sendable, Hashable { public var source: Location; public var target: Location }
public indirect enum FileOperation: Sendable, Hashable {
    case delete([Location]), deletePermanently([Location]), rename(Location, to: String)
    case transfer([Location], into: Location, mode: TransferMode, conflict: ConflictPolicy)
    case relocate([Relocation]), makeDirectory(in: Location, name: String), removeEmptyDirectory(Location)
    case setMetadata([Location], XMPFields), sequence([FileOperation])
}   // setMetadata：原子写同目录临时文件、无缓存读回 SHA-256 校验、覆盖 rename（释放目标描述符）；inverse 为各文件原值组成的 .sequence
public enum FileOpsError: Error, Sendable, Equatable { case readOnly, invalidName(String), recycleUnavailable(String), verificationFailed, intoItself, metadataUnsupported(String) }
public struct FileFailure: Sendable { public var location: Location; public var error: any Error }
public struct FileProgress: Sendable, Hashable { public var completedItems, totalItems: Int; public var completedBytes, totalBytes: Int64 } // 成功、跳过和失败均算已处理；跳过/失败的估算字节从总量扣除，取消未处理项不算完成
public struct FileOperationResult: Sendable { public var changes: [FileChange]; public var inverse: FileOperation?; public var skipped: [Location]; public var failures: [FileFailure]; public var retry: FileOperation? }   // retry 只含失败项，不含 skip；sequence 遇失败即停，重试从该步未完成的项接续后续步骤；跨卷已发布目标只核对并删源
public struct RecycleBin: Sendable, Hashable { public var location: Location; public var batchCount: Int }
public struct ResumePending: Sendable, Hashable { public var source, target: Location; public var phase: Phase; public var reason: Reason } // 阶段：临时项、目标、源、恢复；原因：卷不可用、降级、超时、取消
public struct ResumeReport: Sendable, Hashable { public var completed, pending, failed: Int; public var pendingItems: [ResumePending] }
public final class FileOperationService: Sendable {
    public init(fileSystem: FileSystemProvider, journalURL: URL) throws
    public func perform(_ operation: FileOperation, progress: (@Sendable (FileProgress) -> Void)? = nil) async -> FileOperationResult
    public func changes() -> AsyncStream<[FileChange]>
    public func resumeInterruptedTransfers() async -> ResumeReport
    public func recycleBins() async -> [RecycleBin]
    // #if DEBUG: public func setStepDelay(_ delay: Duration?)   // App 自检用的逐项／分块延迟，nil 恢复正常速度
}

`perform` 的返回结果是本批操作的终态：成功项由 `changes` 表示，跳过项在 `skipped`，失败项在 `failures` 和可用的 `retry` 中；部分成功、全部跳过和取消都不以源文件消失或字节计数判断结束。App 根据该结果登记撤销、显示完成/跳过或失败；文件变更的异步传播仍以 `appliedFileChanges()` 为准。

// MVArchive
public final class ArchiveProvider: ContainerProvider {
    public convenience init(fileSystem: FileSystemProvider, extractDirectory: URL, extractBudget: Int64 = 10 << 30) throws
    public init(fileSystem: FileSystemProvider, extracts: ExtractStore, outerProvider: @escaping @Sendable (Location) throws -> any ContainerProvider)
}   // 认领压缩包与多层位置，不持有 registry。单层压缩包自身的 entry/open/fileLease 经注入的 outerProvider 解析（文件系统或插件来源），嵌套层通过自身递归读取
// fileLease 的文件保留到租约释放；ByteSource 存活期间保留对应解出文件

// MVCache：键由调用方用 ContentIdentity.cacheKey 生成；本模块不决定预取策略
public final class MemoryCache<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    public init(budget: Int64)
    public func value(for key: Key) -> Value?                         // 命中后移到最近使用
    public func insert(_ value: Value, for key: Key, cost: Int64)     // 单项超过预算不存
    public func removeValue(for key: Key)
    public var budget: Int64 { get }; public var totalCost: Int64 { get }
    public func setBudget(_ budget: Int64)                            // 缩小时立即淘汰
    public func trim(toFraction fraction: Double)                     // warning 0.5 / critical 0.25，预算不变；MVServices 统一订阅压力
}
public final class CacheIndex: Sendable { public init(databaseURL: URL) throws; public func flush() async throws }   // 单 DatabasePool/WAL，访问时间批量写回；shutdown 调用 flush
public enum DiskTier: String, Sendable { case thumbnails, browse }
public final class DiskCache: Sendable {
    public init(tier: DiskTier, cacheDirectory: URL, budget: Int64, index: CacheIndex) throws
    public func contains(_ key: String) async throws -> Bool          // 仅查当前 tier/key 的 disk_entries 索引行；不读文件、不检查文件存在、不更新访问时间
    public func data(for key: String) async throws -> Data?
    public func data(for keys: [String]) async throws -> [String: Data]   // 先查索引，并发读文件
    public func store(_ data: Data, for key: String) async throws       // 临时文件 → 改名 → 索引，超预算按访问时间淘汰
    public func setBudget(_ budget: Int64) async throws
    public func rekey(prefix old: String, to new: String) async throws  // 以 old 开头的 key（各尺寸后缀）改挂到 new 开头，旧的不在时跳过
}   // 文件位于 cacheDirectory/<tier>/<键前两位>/；启动只清 tmp/，不扫描其余分目录；淘汰时抽查孤儿
public final class MetadataIndex: Sendable {
    public init(index: CacheIndex)
    public func values(in container: Location) async throws -> [String: ImageMetadata]   // 一次按容器的索引范围查询，取回该容器内全部条目
    public func values(for keys: [String]) async throws -> [String: ImageMetadata]
    public func store(_ values: [String: ImageMetadata], in container: Location) async throws   // container 为条目所在的容器，即 location.parent；同事务维护 metadata_tags
    public func remove(for keys: [String]) async throws
    public func move(_ pairs: [(from: String, to: String, container: Location)]) async throws   // 文件改名、移动后元数据（含评分、标签）跟到新 key
}
public struct DirectoryListing: Codable, Sendable, Hashable { public var entries: [Entry]; public var directoryModificationNanos: Int64?; public init(entries: [Entry], directoryModificationNanos: Int64? = nil) }
public struct ListingDiff: Sendable, Hashable { public var added: [Entry]; public var removed: [Location]; public var changed: [Entry]; public init(added: [Entry], removed: [Location], changed: [Entry]) }   // changed：同一位置的 identity 变了
public final class DirectoryCache: Sendable {
    public init(index: CacheIndex)
    public func cachedChildren(of container: Location) async throws -> DirectoryListing?
    public func update(_ container: Location, listing: DirectoryListing) async throws -> ListingDiff   // 同事务维护 search_entries
    public func apply(_ changes: [FileChange]) async throws           // 只更新已有缓存；同事务维护 search_entries（含目录删除/移动按前缀处理与 .rewritten）
}
public enum SearchKind: String, Sendable, Codable { case image, video, archive, directory }
public struct SearchQuery: Sendable, Hashable {
    public var terms: [String]; public var scope: Location; public var minimumRating: Int?   // minimumRating：1–5；0 表示“未评分”
    public var tags: [String]; public var kinds: Set<SearchKind>; public var limit: Int      // 默认 5000；tags 全部命中；kinds 空表示全部
}
public struct SearchHit: Sendable, Hashable { public var entry: Entry; public var rating: Int?; public var tags: [String]? }
public struct SearchResult: Sendable { public var hits: [SearchHit]; public var truncated: Bool; public var indexedCount: Int }
public final class SearchCatalog: Sendable {
    public init(index: CacheIndex)
    public func query(_ query: SearchQuery) async throws -> SearchResult
    public func tagSuggestions(prefix: String, limit: Int) async throws -> [String]   // 按出现次数降序
    public func indexedCount(under scope: Location) async throws -> Int
}

// MVMedia
public struct DisplayTarget: Sendable, Hashable { public var pixelSize: PixelSize; public var filter: ResampleFilter; public var sharpen: Float }
public enum RenditionQuality: Int, Sendable, Comparable { case placeholder, browse, exact, original }
public struct RenderedImage: @unchecked Sendable { public let image: CGImage; public let quality: RenditionQuality; public let surface: IOSurface? }   // surface 与 image 共用像素、带色彩空间标记，设为 CALayer.contents 时用它；Mock 的图像没有
public protocol AnimatedFrameSource: Sendable { var frameCount: Int { get }; var loopCount: Int { get }; func duration(at index: Int) -> Double; func frame(at index: Int) async throws -> RenderedImage }   // loopCount 为文件记录的循环次数，0 为无限
public protocol TiledImageSource: Sendable { var pixelSize: PixelSize { get }; func tile(_ rect: CGRect, scale: Double) async throws -> RenderedImage }   // rect 为显示方向下原图的像素坐标
public enum MediaError: Error, Sendable, Equatable { case unsupported, decodeFailed(String), requiresTiling(PixelSize) }
public enum ProbeResult: Sendable, Equatable { case metadata(ImageMetadata), needsMoreData(Int?) }   // nil：需要整个文件（动图）
public enum MediaProbe {
    public static let initialHeaderLength: Int   // 64 KB
    public static let headerLimit: Int           // 1 MB，超过后改要整个文件
    public static func image(_ data: Data, isComplete: Bool) throws(MediaError) -> ProbeResult   // 同时解析 XMP 评分与标签（XMPReader.fields）
    public static func video(_ asset: AVAsset) async throws -> ImageMetadata
}
public final class ImageDecoder: Sendable {   // 不做 I/O；解码在并发上限为性能核心数的专用队列上，等待中的按调用方任务的优先级出队
    public static let defaultConcurrency: Int; public static let maxTextureSide: Int
    public init(maxConcurrentDecodes: Int = ImageDecoder.defaultConcurrency)
    public static func needsTiling(_ size: PixelSize, maxDecodeLongSide: Int) -> Bool
    public func image(_ data: Data, target: DisplayTarget, quality: RenditionQuality = .exact) async throws -> RenderedImage   // 也用来解码缓存的渲染件
    public func original(_ data: Data, maxDecodeLongSide: Int) async throws -> RenderedImage   // 超限抛出 requiresTiling
    public func tiledSource(_ data: Data) throws(MediaError) -> any TiledImageSource
    public func animatedFrames(_ data: Data, target: DisplayTarget) throws(MediaError) -> any AnimatedFrameSource
    public func videoPoster(_ asset: AVAsset, maxPixel: Int) async throws -> RenderedImage
    public func videoFrames(_ asset: AVAsset, times: [Double], maxPixel: Int) -> AsyncThrowingStream<(index: Int, image: RenderedImage), any Error>   // 零容差、按时间顺序交付（index 对应输入下标）；已转正、带 IOSurface、quality .exact；单帧失败结束整条流，消费方取消时取消生成器
}
extension PixelSize { public func fitting(longSide: Int) -> PixelSize; public func fitting(within bounds: PixelSize) -> PixelSize }   // 等比缩小，不放大
public enum RenditionEncoding: String, Sendable, Codable, CaseIterable { case heic, jpeg, png; public static let `default`: RenditionEncoding /* jpeg */; public static let defaultQuality: Double /* 0.8 */; public static func forRendition(_ image: CGImage) -> RenditionEncoding; public func encode(_ image: CGImage, quality: Double = defaultQuality) throws(MediaError) -> Data }

// MVPipeline
public enum VideoPreview {
    public static let frameCount = 20
    public static let longSide = 640
    public static func time(of index: Int, duration: Double) -> Double   // (index + 0.5) / frameCount × duration
    public static func index(at fraction: Double) -> Int                // 横向位置夹到 0..<frameCount
}
public struct VideoPreviewFrame: Sendable { public var index: Int; public var time: Double; public var duration: Double; public var image: RenderedImage }   // time 与 duration 单位为秒
public enum RenditionSpec: Sendable, Hashable { case metadata, thumbnail, browse, display(DisplayTarget) }
public struct PrefetchItem: Sendable, Hashable { public var identity: ContentIdentity; public var renditions: Set<RenditionSpec>; public var priority: IOPriority; public init(identity: ContentIdentity, renditions: Set<RenditionSpec>, priority: IOPriority) }   // renditions 为空表示仅读取原始字节
public struct PrefetchPlan: Sendable, Equatable { public var items: [PrefetchItem]; public init(items: [PrefetchItem] = []) }
public struct PluginFilterRequest: Sendable, Hashable { public var plugin: String; public var filter: String; public var parameters: [String: JSONValue] }
public protocol PluginFilterExecuting: Sendable {
    func version(of plugin: String) -> String?                                        // 插件未启用时 nil
    func apply(_ request: PluginFilterRequest, input: URL, output: URL) async throws  // 随调用方 Task 取消
}
public protocol ImagePipeline: Sendable {
    func metadata(for identity: ContentIdentity, priority: IOPriority) async throws -> ImageMetadata
    func thumbnail(for identity: ContentIdentity, maxPixel: Int, priority: IOPriority) async throws -> RenderedImage
    func thumbnails(for identities: [ContentIdentity], maxPixel: Int, priority: IOPriority) -> AsyncStream<(ContentIdentity, Result<RenderedImage, any Error>)>
    func image(for identity: ContentIdentity, target: DisplayTarget, allowOriginal: Bool, priority: IOPriority) -> AsyncThrowingStream<RenderedImage, any Error>
    func cachedImage(for identity: ContentIdentity, target: DisplayTarget) -> RenderedImage?   // 只查内存，精确尺寸图命中时同步返回（预载图按前台命中提升），否则 nil；翻到已预载的页由页槽在当前主线程调用里直接上屏；关停后返回 nil
    func tiledSource(for identity: ContentIdentity) async throws -> any TiledImageSource
    func animatedFrames(for identity: ContentIdentity, target: DisplayTarget) async throws -> any AnimatedFrameSource
    func videoPoster(for identity: ContentIdentity, maxPixel: Int, priority: IOPriority) async throws -> RenderedImage
    func videoPreviewFrames(for identity: ContentIdentity, priority: IOPriority) -> AsyncThrowingStream<VideoPreviewFrame, any Error>   // 缓存帧先交付，再按时间顺序补缺帧；只支持视频，否则抛 MediaError.unsupported；关停后抛 CancellationError
    func setPrefetchPlan(_ plan: PrefetchPlan, session: SessionID)
    func cancelAll(session: SessionID)
    func carryOver(from old: ContentIdentity, to new: ContentIdentity) async   // 协议扩展有默认空实现；像素未变时改挂磁盘缓存并清理旧内存条目
    func filteredImage(for identity: ContentIdentity, filters: [PluginFilterRequest], target: DisplayTarget, priority: IOPriority) async throws -> RenderedImage   // 默认实现抛 MediaError.unsupported；缓存键逐级拼接版本与参数 SHA-256 前 16 位，字节进 caches.browse，解码进 decoded/preload
}
public struct PipelineCaches: Sendable {
    public var raw: MemoryCache<String, Data>; public var decoded: MemoryCache<String, RenderedImage>
    public var thumbnailMemory: MemoryCache<String, RenderedImage>; public var preload: MemoryCache<String, RenderedImage>
    public var thumbnails: DiskCache; public var browse: DiskCache?; public var metadata: MetadataIndex
    public init(raw: MemoryCache<String, Data>, decoded: MemoryCache<String, RenderedImage>, thumbnails: DiskCache, browse: DiskCache?, metadata: MetadataIndex,
                thumbnailMemory: MemoryCache<String, RenderedImage>, preload: MemoryCache<String, RenderedImage>)
}   // 生命周期、预算与 flush 由组合根管理；四块内存预算都由调用方显式给出
public struct PipelineConfiguration: Sendable {
    public var thumbnailLongSide: Int; public var browseBounds: PixelSize; public var maxDecodeLongSide: Int; public var pluginFilterExecutor: (any PluginFilterExecuting)?
    public init(thumbnailLongSide: Int = 1024, browseBounds: PixelSize, maxDecodeLongSide: Int = 16384, pluginFilterExecutor: (any PluginFilterExecuting)? = nil)
}
public final class FileImagePipeline: ImagePipeline {
    public init(sources: any SourceRegistry, decoder: ImageDecoder, caches: PipelineCaches, configuration: PipelineConfiguration)
    public func cancelBackgroundPrefetch()   // 只取消 background 预取，不影响其他优先级的消费者
    public func shutdown() async   // 停止接收新工作，新请求抛 CancellationError；取消并排空读取、解码和缓存写入，包括独立衍生件任务
}

public struct PipelineMemorySnapshot: Sendable {
    public var rawBytes: Int64; public var decodedBytes: Int64; public var thumbnailMemoryBytes: Int64; public var preloadBytes: Int64
    public var inFlightBytes: Int64; public var waitingTasks: Int
}
extension FileImagePipeline {
    public var memory: PipelineMemorySnapshot { get }   // 四块缓存实际字节、基础图在途字节和等额度任务数
    public var maxDecodeLongSide: Int { get }
    public func setMaxDecodeLongSide(_ value: Int)   // 由 MVServices 在全局设置变化时调用
}

// MVSettings
public struct CacheBudgets: Codable, Sendable, Hashable {
    public var rawBytes: Int64; public var decodedBytes: Int64; public var thumbnailMemoryBytes: Int64; public var preloadBytes: Int64
    public var thumbnailBytes: Int64; public var browseBytes: Int64; public var browseCacheEnabled: Bool
    public init(rawBytes: Int64, decodedBytes: Int64, thumbnailBytes: Int64, browseBytes: Int64, browseCacheEnabled: Bool,
                thumbnailMemoryBytes: Int64, preloadBytes: Int64)
}   // 默认值是 `CacheBudgets.default`，见 §3.4；设置文件缺字段时 FileSettingsStore 补默认值
public enum BrowseMode: String, Codable, Sendable { case paged, waterfall, verticalStrip, horizontalStrip }
public enum PageMode: String, Codable, Sendable { case single, double }
public enum ReadingDirection: String, Codable, Sendable { case leftToRight, rightToLeft }
public enum WidePagePolicy: String, Codable, Sendable { case asIs, single, split }
public enum ScaleMode: String, Codable, Sendable { case original, fitWindow, fitWidth, fitHeight, fill, fixed, devicePixel }
public enum SortKey: String, Codable, Sendable { case name, modified, created, size, type, random }
public struct SortSpec: Codable, Sendable, Hashable { public var key: SortKey; public var ascending: Bool; public var foldersFirst: Bool; public var randomSeed: UInt64? }
public struct RecursionSpec: Codable, Sendable, Hashable { public var enabled: Bool; public var maxDepth: Int }
public struct ColorAdjust: Codable, Sendable, Hashable { public var brightness: Double; public var contrast: Double; public var saturation: Double; public var gamma: Double; public var temperature: Double; public var tint: Double; public static let identity: ColorAdjust; public var isIdentity: Bool { get } }   // 除 gamma 为 0.25…4（默认 1）外均为 −1…1（默认 0），解码时夹到范围
public struct PluginFilterEffect: Codable, Sendable, Hashable { public var plugin: String; public var filter: String; public var parameters: [String: JSONValue]; public var enabled: Bool }
public enum Effect: Codable, Sendable, Hashable { case colorAdjust(ColorAdjust); case plugin(PluginFilterEffect) }   // JSON：{"type":"colorAdjust"|"plugin", ...字段}；未知插件条目照常保留
public struct EffectChain: Codable, Sendable, Hashable { public var effects: [Effect]; public static let empty: EffectChain; public var isIdentity: Bool { get }; public var colorAdjust: ColorAdjust { get set } }   // 写 identity 时移除该项
public enum ViewerBackground: Codable, Sendable, Hashable { case auto, black, gray, white, checkerboard, frostedGlass, imageColor; case custom(red: Double, green: Double, blue: Double) }   // 预设编码为同名字符串；custom sRGB 0…1，解码时夹到范围
public enum DisplayProfileGroup: String, Codable, Sendable, CaseIterable { case layout, scale, effects, background }
public struct DisplayProfile: Codable, Sendable, Hashable, Identifiable { public var id: UUID; public var name: String; public var settings: BookSettings; public var groups: Set<DisplayProfileGroup> { get }; public init(id: UUID = UUID(), name: String, capturing resolved: ResolvedBookSettings, groups: Set<DisplayProfileGroup>) }   // settings 只含所选组字段，groups 由非空字段推出
public struct BookSettings: Codable, Sendable, Hashable {   // 每层只写自己覆盖的字段
    public var browseMode: BrowseMode?; public var pageMode: PageMode?; public var direction: ReadingDirection?
    public var firstPageSingle: Bool?; public var widePage: WidePagePolicy?; public var sort: SortSpec?; public var recursion: RecursionSpec?
    public var scaleMode: ScaleMode?; public var allowUpscale: Bool?; public var fixedScale: Double?; public var keepZoomOnPageTurn: Bool?
    public var resample: ResampleFilter?; public var sharpen: Float?
    public var effects: EffectChain?; public var background: ViewerBackground?
    public mutating func merge(_ other: BookSettings)   // 用 other 里非空字段覆盖自己
}   // “仅缩小不放大” = 适合类缩放模式 + allowUpscale=false
public struct ResolvedBookSettings: Codable, Sendable, Hashable { /* 与 BookSettings 字段相同，全部非可选；effects 默认 .empty，background 默认 .auto；applying(_:) 同步合并 */ }
public struct ClassifyTarget: Codable, Sendable, Hashable { public var location: Location; public var listsSubfolders: Bool }
public struct FileOperationSettings: Codable, Sendable, Hashable { public var nameConflict: ConflictPolicy; public var classifyMode: TransferMode; public var classifyTargets: [ClassifyTarget] }   // 默认 appendNumber、move、空列表
public enum AppearanceMode: String, Codable, Sendable, CaseIterable { case system, light, dark }
public enum AccentColorMode: String, Codable, Sendable, CaseIterable { case clay, system }
public enum FontRole: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable { case panels, overlays, menus }
public struct FontSpec: Codable, Sendable, Hashable { public var family: String?; public var size: Double?; public init(family: String? = nil, size: Double? = nil) }   // nil 使用系统字体或该组默认字号；解码时 size 须在 8…32
public enum TitleBarMode: String, Codable, Sendable, CaseIterable { case shown, autoHide, borderless }
public struct WindowAppearance: Codable, Sendable, Hashable { public var titleBar: TitleBarMode; public var keepOnTop: Bool; public var opacity: Double; public init(titleBar: TitleBarMode = .shown, keepOnTop: Bool = false, opacity: Double = 1) }   // 解码时 opacity 须在 0.3…1
public struct AppearanceSettings: Codable, Sendable, Hashable { public var mode: AppearanceMode; public var accent: AccentColorMode; public var fonts: [FontRole: FontSpec]; public var window: WindowAppearance; public init(mode: AppearanceMode = .system, accent: AccentColorMode = .clay, fonts: [FontRole: FontSpec] = [:], window: WindowAppearance = WindowAppearance()); public static let `default`: AppearanceSettings }   // fonts 缺少某组时使用该组默认字体，以角色名为 JSON 对象键
public struct GlobalSettings: Codable, Sendable, Hashable { public var defaultBook: ResolvedBookSettings; public var cache: CacheBudgets; public var prefetch: PrefetchRanges; public var maxDecodeLongSide: Int; public var fileOperations: FileOperationSettings; public var historyLimit: Int; public var appearance: AppearanceSettings; public var videoHoverPreview: Bool }   // historyLimit 默认 1000，appearance 默认 .default，videoHoverPreview 默认 true（旧文件缺字段同样取 true）；CacheBudgets、PrefetchRanges 的字段与默认值见 §3.4
// appearance 及其子字段缺省时使用各自默认值，不触发全局字段缺失提示；未知枚举值或字号、不透明度超范围时解码失败，经 SettingsChange.fileError 报告并保留上一份可用设置。
extension PathRule { public static func matching(_ rules: [PathRule], for book: Location) -> [PathRule] }   // 越具体越靠后，相同时按原顺序；解析和设置窗口共用
public struct PathRule: Codable, Sendable { public var id: UUID; public var name: String; public var prefix: Location; public var settings: BookSettings }
public struct BookMemory: Codable, Sendable { public var book: Location; public var settings: BookSettings; public var lastPage: Location?; public var lastPageIndex: Int?; public var openedAt: Date }
public enum SettingsChange: Sendable, Equatable { case global, pathRules, profiles, fileError(file: String, message: String), displayModeRemembered }   // displayModeRemembered 之后总会再发一次 global
public protocol SettingsStore: Sendable {
    func resolve(for book: Location) async -> ResolvedBookSettings
    func bookMemory(for book: Location) async -> BookMemory?
    func saveBookMemory(_ memory: BookMemory) async
    func relocateBookMemory(from source: Location, to target: Location) async
    func global() async -> GlobalSettings
    func updateGlobal(_ change: @Sendable (inout GlobalSettings) -> Void) async throws
    func rememberDisplayMode(_ mode: BookSettings) async throws   // 并入 defaultBook；与现值相同时不写入
    func pathRules() async -> [PathRule]
    func updatePathRules(_ change: @Sendable (inout [PathRule]) -> Void) async throws
    func profiles() async -> [DisplayProfile]
    func updateProfiles(_ change: @Sendable (inout [DisplayProfile]) -> Void) async throws
    func changes() -> AsyncStream<SettingsChange>
}
public enum DocumentChange: Sendable, Equatable { case reloaded, fileError(message: String) }   // 解析错误带行列号，保留上一份可用值
public final class JSONDocumentStore<Value: Codable & Sendable>: Sendable {
    public convenience init(fileURL: URL, version: Int, defaultValue: Value) throws
    public static func validate(_ data: Data, version supported: Int) throws
    public func value() -> Value
    public func update(_ change: @Sendable (inout Value) -> Void) async throws
    public func changes() -> AsyncStream<DocumentChange>
}   // 顶层 {"version": Int, "value": Value}；原子写入并监听外部修改，未来版本报 fileError；缺文件时首次 update 才写出
public final class FileSettingsStore: SettingsStore { public init(directory: URL) throws; public func flush() async throws; public func relocateBookMemory(from: Location, to: Location) async }   // settings.json、path-rules.json、profiles.json 与 state.sqlite（书记忆），shutdown 调用 flush
extension FileSettingsStore { public static func validateDocument(_ item: String, data: Data) throws }
// relocateBookMemory 按前缀迁移书位置及全部记忆中的 lastPage；目标已有记忆时保留目标。FileSettingsStore 与 Mock 一致。
// keybindings.json（v2，兼容 v1）与 menus.json（v1）由 MVServices 用 JSONDocumentStore 管理；App 可用同一存储管理 layout.json 与 layout-schemes.json（v1）

// MVCommands
public struct CommandID: RawRepresentable, Hashable, Codable, Sendable { public var rawValue: String; public init(_ rawValue: String) }   // 例如 "page.next"，JSON 中为字符串
// 资料库：bookmarkAdd = library.bookmark.add（⌘D）、playlistAddCurrent = library.playlist.addCurrent（⌘L），viewer/list，归“书”菜单。
// playlistRemoveItem = library.playlist.removeItem、playlistOpenContainingBook = library.playlist.openContainingBook，无默认键；historyToggle / bookmarksToggle / playlistToggle 为 global，⌥⌘4/5/6，归“窗口”菜单。
// file.reveal 默认 ⌥⌘R（viewer、list）；viewer 的 ⇧⌘R 仍用于递归。
// 搜索与评分标签：rating.set.0–5（⌥0–⌥5）、metadata.tags.edit（⌥T）、search.focus（⌘F）、search.indexFolder、panel.info.toggle（⌥⌘I）；zoomDevicePixel 默认绑定调整为 ⌥⇧1 以避免与 rating.set.1（⌥1）冲突。
// 显示配置与效果：displayProfile.apply（⌃1–⌃9，viewer/list，参数 slot 1–9）、effects.toggle（E，viewer）、panel.effects.toggle（⌥⌘E，global）。
// 窗口外观与布局：window.keepOnTop.toggle（置顶）、window.titleBar.autoHide.toggle（自动隐藏标题栏）、window.borderless.toggle（无边框）、layout.scheme.manage（管理布局方案…）均属 window 分类，无默认按键；按窗口命令的 global 作用域配置绑定。作用域保存在 KeyBinding 中，这些无默认绑定的 CommandDescriptor 不单独保存作用域。
// 默认“窗口”菜单中，前三项位于全屏一节后的新节；布局方案管理位于 layout.scheme.apply 后、动态布局方案子菜单前，动态子菜单保持不变。
public enum InputScope: String, Codable, Sendable { case global, viewer, list, textInput, classify }
public struct KeyModifiers: OptionSet, Hashable, Codable, Sendable { public let rawValue: UInt8 /* command, option, control, shift, function */ }
public struct KeyChord: Hashable, Codable, Sendable { public var key: String; public var modifiers: KeyModifiers }   // key 为逻辑键名，如 "Right"、"a"
public struct KeyBinding: Codable, Sendable, Hashable { public var sequence: [KeyChord]; public var command: CommandID; public var arguments: [String: JSONValue]?; public var scope: InputScope }
public enum ResolveResult: Sendable, Equatable { case command(CommandID, [String: JSONValue]?), pending([KeyChord]), unmatched }
public struct BindingResolver: Sendable { public init(bindings: [KeyBinding], sequenceTimeout: Duration = .seconds(1)); public mutating func feed(_ chord: KeyChord, scope: InputScope, overlay: InputScope? = nil, at time: ContinuousClock.Instant) -> ResolveResult; public static func conflicts(in bindings: [KeyBinding]) -> [BindingConflict] }   // 同作用域的相同序列或前缀冲突；textInput 不回退全局
public enum PointerDirection: String, Codable, Sendable, Hashable, CaseIterable { case up, down, left, right }
public struct MouseGestureBinding: Codable, Sendable, Hashable { public var directions: [PointerDirection]; public var command: CommandID?; public var arguments: [String: JSONValue]? }   // 1…4 个相邻不重复方向；command 为 nil 表示取消默认
public enum TrackpadInput: String, Codable, Sendable, Hashable, CaseIterable { case swipeLeft, swipeRight, doubleTap, rotateLeft, rotateRight }
public struct TrackpadBinding: Codable, Sendable, Hashable { public var input: TrackpadInput; public var command: CommandID?; public var arguments: [String: JSONValue]? }   // command 为 nil 表示取消默认
public enum ClickZone: String, Codable, Sendable, Hashable, CaseIterable { case left, center, right }
public struct ClickZoneBinding: Codable, Sendable, Hashable { public var zone: ClickZone; public var command: CommandID?; public var arguments: [String: JSONValue]? }   // command 为 nil 表示取消默认
public enum WheelDevice: String, Codable, Sendable, Hashable, CaseIterable { case mouse, trackpad }
public enum WheelAction: Codable, Sendable, Hashable { case standard, zoom, commands(up: CommandID, down: CommandID), none }
public struct WheelBinding: Codable, Sendable, Hashable { public var device: WheelDevice; public var modifiers: KeyModifiers; public var action: WheelAction }
public struct InputBindingDefaults: Sendable, Hashable { public var mouseGestures: [MouseGestureBinding]; public var trackpad: [TrackpadBinding]; public var clickZones: [ClickZoneBinding]; public var wheel: [WheelBinding]; public static let standard: InputBindingDefaults }
public enum InputConflict: Sendable, Hashable { case key(BindingConflict), mouseGesture(first: MouseGestureBinding, second: MouseGestureBinding), trackpad(first: TrackpadBinding, second: TrackpadBinding), clickZone(first: ClickZoneBinding, second: ClickZoneBinding), wheel(first: WheelBinding, second: WheelBinding) }
public struct InputBindings: Sendable, Hashable {
    public static func effective(defaults: InputBindingDefaults = .standard, user: KeyBindingsFile) -> InputBindings   // 默认值叠加用户覆盖；同一输入用户替换默认，command == nil 取消默认
    public func command(forGesture directions: [PointerDirection]) -> (CommandID, [String: JSONValue]?)?
    public func command(for input: TrackpadInput) -> (CommandID, [String: JSONValue]?)?
    public func command(for zone: ClickZone) -> (CommandID, [String: JSONValue]?)?
    public func wheelAction(device: WheelDevice, modifiers: KeyModifiers) -> WheelAction   // 未绑定的修饰键组合回到该设备无修饰键动作
    public static func conflicts(in file: KeyBindingsFile) -> [InputConflict]
}
public struct MouseGestureTracker: Sendable { public let minSegment: CGFloat; public private(set) var directions: [PointerDirection]; public var hasMoved: Bool { get }; public init(origin: CGPoint, minSegment: CGFloat = 24); public mutating func add(_ point: CGPoint) }   // AppKit 视图坐标按 minSegment 折成四向序列并合并相邻同向；未移动时 App 弹右键菜单
public struct KeyBindingsFile: Codable, Sendable, Hashable { public var bindings: [KeyBinding]; public var mouseGestures: [MouseGestureBinding]?; public var trackpad: [TrackpadBinding]?; public var clickZones: [ClickZoneBinding]?; public var wheel: [WheelBinding]?; public init(bindings: [KeyBinding] = [], mouseGestures: [MouseGestureBinding]? = nil, trackpad: [TrackpadBinding]? = nil, clickZones: [ClickZoneBinding]? = nil, wheel: [WheelBinding]? = nil) }   // keybindings.json v2；新字段均可缺省，兼容 v1 读取
public struct BindingConflict: Sendable, Hashable { public var scope: InputScope; public var first: KeyBinding; public var second: KeyBinding; public init(scope: InputScope, first: KeyBinding, second: KeyBinding) }
extension KeyBinding { public static func effective(defaults: [CommandDescriptor], user: [KeyBinding]) -> [KeyBinding] }   // 用户按命令覆盖全部默认绑定；空序列可取消默认绑定
public struct CommandDescriptor: Sendable { public var id: CommandID; public var title: LocalizedStringResource; public var category: String; public var defaultBindings: [KeyBinding]; public var symbol: String?; public var verbatimTitle: String? }   // verbatimTitle 非 nil 时供界面原样显示
public struct CommandContext: Sendable { public var session: SessionID?; public var scope: InputScope; public var selection: [Location] }
public enum CommandError: Error, Sendable, Equatable { case unknownCommand(CommandID), disabled(CommandID) }
@MainActor public final class CommandRegistry {
    public init()
    public func register(_ d: CommandDescriptor, isEnabled: @escaping @MainActor (CommandContext) -> Bool, perform: @escaping @MainActor (CommandContext, [String: JSONValue]?) async throws -> Void)
    public func unregister(_ id: CommandID)   // 不存在时无操作；重新登记排到末尾
    public func isEnabled(_ id: CommandID, context: CommandContext) -> Bool   // 菜单项和工具栏按钮用
    public func perform(_ id: CommandID, arguments: [String: JSONValue]?, context: CommandContext) async throws   // 没登记或不可用时抛出 CommandError
    public func descriptors() -> [CommandDescriptor]
}
public enum DynamicMenuID: String, Codable, Sendable, Hashable, CaseIterable { case openWith, moveTo, copyTo, rating, displayProfiles, layoutSchemes, scripts, sources, pluginPanels }   // sources 位于默认「文件」菜单打开项之后；pluginPanels 位于默认「窗口」菜单面板一节末尾
public indirect enum MenuNode: Codable, Sendable, Hashable { case command(CommandID), submenu(titleKey: String, children: [MenuNode]), dynamic(DynamicMenuID), separator }
public struct MenuModel: Codable, Sendable, Hashable { public var roots: [MenuNode] }
public struct ToolbarItemID: RawRepresentable, Codable, Hashable, Sendable { public var rawValue: String; public init(rawValue: String); public init(_ rawValue: String); public init(command: CommandID); public static let flexibleSpace, space, dockLeft, dockRight, bookTitle, viewWaterfallOptions, viewBrowse, viewOptions, windowFullScreen: ToolbarItemID }
public struct MenuFile: Codable, Sendable, Hashable { public var mainMenu: [MenuNode]?; public var viewerContextMenu: [MenuNode]?; public var toolbar: [ToolbarItemID]?; public init(mainMenu: [MenuNode]? = nil, viewerContextMenu: [MenuNode]? = nil, toolbar: [ToolbarItemID]? = nil); public var resolvedViewerContextMenu: [MenuNode] { get }; public var resolvedToolbar: [ToolbarItemID] { get } }   // menus.json（v1）；任一字段为 nil 时取默认
public enum CoreCommands { public static let all: [CommandDescriptor]; public static let defaultMenu: MenuModel; public static let defaultViewerContextMenu: [MenuNode]; public static let defaultToolbar: [ToolbarItemID] }   // 文件、显示、翻页、书、脚本、窗口；标题用中文键与 .main bundle
extension CommandID {   // 每个默认命令一个常量，rawValue 见 Sources/MVCommands/CoreCommands.swift
    public static let scriptStopAll, scriptRevealFolder, scriptManage: CommandID   // script 分类，无默认键
    public static let frameNext, framePrevious, frameLeft, frameRight, pageNext, pagePrevious, pageFirst, pageLast, pageJump: CommandID
    public static let bookNext, bookPrevious, fileOpen, bookReveal: CommandID
    public static let fileDelete, fileRename, fileCopy, fileCopyPath, fileReveal, fileOpenWith, recycleEmpty: CommandID
    public static let dataExport, dataImport: CommandID   // data.export、data.import，全局文件命令，无默认快捷键
    public static let classifyTarget, classifyModeToggle, classifyNewTarget, classifyPanelToggle, editUndo, editRedo: CommandID
    public static let browsePaged, browseWaterfall, browseVerticalStrip, browseHorizontalStrip: CommandID
    public static let pageModeToggle, readingDirectionToggle, firstPageSingleToggle, widePageAsIs, widePageSingle, widePageSplit: CommandID
    public static let zoomOriginal, zoomFitWindow, zoomFitWidth, zoomFitHeight, zoomFill, zoomFixed, zoomDevicePixel, zoomIn, zoomOut: CommandID
    public static let zoomAllowUpscaleToggle, magnifierToggle, keepZoomOnPageTurnToggle: CommandID
    public static let sortName, sortModified, sortCreated, sortSize, sortType, sortRandom, sortAscending, sortDescending, sortFoldersFirstToggle, recursionToggle: CommandID
    public static let windowNew, windowNewTab, fullScreenToggle, bookshelfToggle, pageListToggle, docksToggle, retryFailed, settingsOpen: CommandID
    public static let windowKeepOnTopToggle, windowTitleBarAutoHideToggle, windowBorderlessToggle: CommandID
    public static let layoutSchemeSave, layoutSchemeApply, layoutSchemeManage: CommandID
    public static let ratingSet0, ratingSet1, ratingSet2, ratingSet3, ratingSet4, ratingSet5, metadataTagsEdit, searchFocus, searchIndexFolder, infoPanelToggle: CommandID
    public static let displayProfileApply, effectsToggle, effectsPanelToggle: CommandID
}

// MVReading
public struct Page: Sendable, Identifiable, Hashable { public var entry: Entry; public var metadata: ImageMetadata?; public var id: Location { get }; public init(entry: Entry, metadata: ImageMetadata? = nil) }
public struct Book: Sendable, Hashable { public var location: Location; public var pages: [Page]; public var isEnumerated: Bool; public init(location: Location, pages: [Page] = [], isEnumerated: Bool = false) }
public enum BookLoadEvent: Sendable { case appended([Page]), sorted([Page]), metadata([Location: ImageMetadata]), availability([Location: Availability]), playlistRevision(UInt64) }
// 缓存未命中时按到达顺序 appended，枚举完成后发 sorted；缓存命中时先发缓存的 sorted，不发 appended，后台刷新有差异时再发 sorted。
// metadata 先交付缓存，再从 startingAt 开始探测；流结束表示全部完成。ReaderSession 收到 sorted 时按页身份保持当前页。
// availability 仅由虚拟书加载器发送：每个容器校验结束（含失败、超时）发一次，覆盖容器内全部列表项；占位元数据只用于排版，不代表来源可用。
// playlistRevision 在列表快照 sorted 之前发送；序号与快照来自同一存储读取。
public protocol BookLoader: Sendable { func load(_ location: Location, settings: ResolvedBookSettings, startingAt page: Location?) -> AsyncThrowingStream<BookLoadEvent, any Error> }
public final class FileBookLoader: BookLoader {
    public init(sources: any SourceRegistry, directories: DirectoryCache, metadata: MetadataIndex, pipeline: any ImagePipeline)
}
public enum ShelfEvent: Sendable { case appended([Entry]), sorted([Entry]) }
public enum NavigationDirection: Sendable { case forward, backward }
public protocol Bookshelf: Sendable {
    func items(in directory: Location, sort: SortSpec) -> AsyncThrowingStream<ShelfEvent, any Error>   // 书：子文件夹与压缩包
    func cover(of book: Location, priority: IOPriority) async throws -> Location?
    func rememberBook(_ book: Location) async   // 存在时记住排序所需信息，协议扩展默认空实现
    func neighbor(of book: Location, _ direction: NavigationDirection, sort: SortSpec) async throws -> Location?
    func passThrough(_ location: Location) async throws -> Location
}
public final class FileBookshelf: Bookshelf { public init(sources: any SourceRegistry, directories: DirectoryCache) }
public enum PagePart: Sendable, Hashable { case whole, leftHalf, rightHalf }
public struct PageFrameElement: Sendable, Hashable { public var page: Int; public var part: PagePart; public init(page: Int, part: PagePart = .whole) }
public struct PageFrame: Sendable, Hashable { public var elements: [PageFrameElement]; public init(elements: [PageFrameElement]) }   // 元素按画面从左到右，页帧序列按阅读顺序
public struct PageLayout: Sendable, Hashable { public var pageMode: PageMode; public var direction: ReadingDirection; public var firstPageSingle: Bool; public var widePage: WidePagePolicy; public init(pageMode: PageMode, direction: ReadingDirection, firstPageSingle: Bool, widePage: WidePagePolicy) }
public enum PageFrameEngine { public static func frames(aspectRatios: [Double?], layout: PageLayout) -> [PageFrame] }
public struct FittedPage: Sendable, Hashable {
    public var element: PageFrameElement
    public var pixelSize: PixelSize     // 在视口中占的设备像素
    public var decodeSize: PixelSize    // 向管线请求的尺寸；半页时是整页尺寸，宽高比与源一致
}
public struct PageFrameFit: Sendable, Hashable {   // 查看器与预解码共用；元素顺序与 frame.elements 相同
    public var pages: [FittedPage]
    public var size: PixelSize
    public init(pages: [FittedPage], size: PixelSize)
    public static func fit(frame: PageFrame, pages: [Page], viewport: PixelSize, backingScale: Double, settings: ResolvedBookSettings) -> PageFrameFit
    public func displayTargets(settings: ResolvedBookSettings, maxDecodeLongSide: Int) -> [(element: PageFrameElement, target: DisplayTarget)]
}
public enum PageMove: Sendable, Equatable { case nextFrame, previousFrame, nextPage, previousPage, first, last, index(Int) }
public enum NeighborOutcome: Sendable, Equatable { case opened(skipped: Int), noMore, failed }
@MainActor @Observable public final class ReaderSession {
    public let id: SessionID
    public init(id: SessionID = SessionID(), loader: any BookLoader, settings: any SettingsStore, bookshelf: any Bookshelf, pipeline: any ImagePipeline)   // 由 CoreServices.makeSession() 调用
    public private(set) var book: Book?; public private(set) var frames: [PageFrame]; public private(set) var currentFrame: Int
    public private(set) var settings: ResolvedBookSettings; public private(set) var loadError: (any Error)?
    public private(set) var loadID: Int   // 每次 open / reloadBook 开始新一轮加载时递增；前端据此丢掉上一轮的页级失败（见 §3.5）
    public func open(_ location: Location, at page: Location?) async
    public var onBookOpened: (@MainActor (Location) -> Void)?   // 第一批非空页到达后，每次 open 调用一次
    public var onBoundaryReached: (@MainActor (NavigationDirection) -> Void)?   // 在首末帧继续前后翻时触发，位置不变
    public var isVirtualBook: Bool { get }
    public private(set) var unavailablePages: Set<Location>
    public func setAvailability(_ results: [Location: Availability])   // 不可用立即占位；available 仅触发重新校验，不直接清除占位
    public func reloadBook()   // 当前页还在则保持身份，否则停在原序号，越界取最后一页
    public func playlistChanged(revision: UInt64)   // 序号新于当前快照时重载；快照未到时暂存通知
    public func go(_ move: PageMove)
    public func applyFileChanges(_ changes: [FileChange])   // 组合根转发；递归新增页按平铺顺序插入
    @discardableResult public func openNeighborBook(_ direction: NavigationDirection, sort: SortSpec, willOpen: ((_ skipped: Int) -> Void)? = nil) async -> NeighborOutcome   // sort 是书架面板当前的排序，与书内页面的排序无关；跳过没有图片或视频的文件夹
    public func neighborBook(_ direction: NavigationDirection, sort: SortSpec) async throws -> (location: Location, skipped: Int)?   // 只找不打开
    public func update(_ change: (inout BookSettings) -> Void)   // 写入书层，去抖后持久化；只改 effects 或 background 时不重排页帧、不重设预取计划
    public func switchDisplayMode(_ change: BookSettings)   // 只看 browseMode、pageMode、scaleMode、fixedScale；写入书层并成为全局默认，没有书时只改默认
    public private(set) var isPeeking: Bool
    public func beginPeek()   // 从瀑布流或连续模式临时用分页看，不写入任何设置
    public func endPeek()     // 回到原来的浏览方式，停在当前页；打开别的书或切换浏览方式时自动结束
    public func visibleRangeChanged(_ pages: Range<Int>)        // 连续和瀑布模式由前端回报
    public func viewportChanged(_ pixels: PixelSize, backingScale: Double)   // 设备像素；未回报前不预解码
    public var currentPage: Int { get }   // 分页模式下是当前页帧中阅读顺序靠前的一页，连续和瀑布模式下是回报的当前页
    public var maxDecodeLongSide: Int { get }   // 查看器和预解码用同一个值，设置改变时热生效并通知观察者
    public var neighborSort: SortSpec { get }   // 切相邻书用的排序
    public private(set) var lastMoveAt: ContinuousClock.Instant?   // 最近一次 go 的时刻，统计翻页到上屏的用时
    public func shelfSortChanged(_ sort: SortSpec)             // 书架面板的排序；未回报前不预取相邻书和封面
    public func flush() async   // 立即把最新书记忆快照写入 SettingsStore；数据库落盘由组合根负责
}
// 分页模式在视口回报后，对当前帧前后各 viewerDecodeFrames 个页帧（不含当前帧）按 PageFrameFit.displayTargets 预解码；连续模式仍按可见范围。相邻书与封面在排序回报后以 .adjacent 合进同一份计划。
// 虚拟书打开时即消费加载器可用性；只有加载器明确报 available，或撤销得到真实 Entry 且成功取图，才移出 unavailablePages。文件变更或后续不可用结果使旧的在途结果失效。
// 首批页前发生的变更在页面到达时重放，删除状态随位置迁移，先占位再预取；锚点在页面尚未到达时也随移动更新。
// moved 的对象就是此页时，to 才是该页的真实 Entry，可在成功取图后恢复；目录移动中的不可用子页仅改写快照位置，必须先由加载器重新校验来源。

public struct ReadingListing: Sendable { public static func isVisible(_ entry: Entry) -> Bool }   // 以 . 开头的名字不显示
public enum ReadingOrder { public static func sorted(_ entries: [Entry], by sort: SortSpec) -> [Entry] }   // 书架和页面列表面板自己的排序用它

// MVLibraryData：完整类型和方法签名以 Sources/MVLibraryData/LibraryTypes.swift 为准（见 §3.6 链接）。
// LibraryStore.playlistSnapshot(_:) 原子返回条目和进程内递增序号；playlistChanges() 广播列表内容变更及删除的 ID 和序号。
// 快照和通知序号在同一存储实例内比较；独立实例与重启之间不比较。
// SQLiteLibraryStore(databaseURL:historyLimit:) 实现 LibraryStore；flush() 冲刷 WAL。
// SQLiteLibraryStore.summary(databaseURL:) throws -> LibrarySummary 只读统计历史、书签条目（跳过文件夹）和播放列表。
// AvailabilityChecker(sources:directories:store:).check(_:) 返回 AsyncStream<[Location: Availability]>。
// PlaylistBookLoader(store:sources:directories:metadata:pipeline:) 符合 BookLoader，缺列表抛 IOError.notFound。
// 快照 sorted → 容器独立校验及 availability → 必要时原序 sorted、静默回写 → 元数据；不可用项交付占位尺寸且流结束。
// apply 只迁移 moved，单事务并仅发 relocated；updateSnapshots 不改顺序、不通知；变化写成后广播给多订阅者。

// MVSearch
public struct IndexProgress: Sendable, Hashable {
    public var phase: Phase; public var listed: Int; public var probed: Int; public var toProbe: Int; public var failures: Int
    public enum Phase: Sendable, Hashable { case listing, probing, finished }
}
public final class FolderIndexer: Sendable {
    public init(sources: any SourceRegistry, directories: DirectoryCache, metadata: MetadataIndex)
    public func index(_ folder: Location) -> AsyncThrowingStream<IndexProgress, any Error>   // 两步索引（递归枚举 + 低优先级增量探测）；枚举每批更新已发现计数，当前目录在枚举完成后写缓存；取消即停；同卷串行排队；超时或卷降级时整步报错、已写入部分保留
}

// MVScripting
public final class JSExecutionControl: Sendable {
    public enum TerminationReason: Sendable, Equatable { case stopped, timedOut }
    public init(); public var isStopped: Bool { get }; public var terminationReason: TerminationReason? { get }
    public func begin(timeout: Duration? = nil); public func end(); public func endAndSnapshot() -> (stopped: Bool, reason: TerminationReason?); public func stop()
    public func syncCall(_ operation: @escaping @Sendable () async throws -> JSONValue) throws -> JSONValue
}
public enum JSBridge {
    public static func makeContext(call: @escaping @Sendable (ScriptAPI.Method, [JSONValue]) throws -> JSONValue, log: @escaping @Sendable (ScriptLogEntry.Level, String) -> Void, extraMethods: [String: @Sendable ([JSONValue]) throws -> JSONValue] = [:]) -> JSContext?
    public static func jsValue(_ value: JSONValue, in context: JSContext) -> JSValue
    public static func jsonValue(_ value: JSValue) -> JSONValue
    public static func setExecutionTimeLimit(on context: JSContext, interval: TimeInterval = 0.1, control: JSExecutionControl) -> Bool
    public static func clearExecutionTimeLimit(on context: JSContext)
    public static func resetAfterTermination(on context: JSContext, interval: TimeInterval = 0.1, control: JSExecutionControl) -> Bool
    public static func exceptionProblem(from context: JSContext) -> ScriptProblem?
}
public enum ScriptEventName: String, Sendable, Codable, CaseIterable { case startup, bookOpened, pageChanged, pageEnd, windowStateChanged }
public struct ScriptProblem: Sendable, Hashable { public var line: Int?; public var message: String }
public struct ScriptInfo: Sendable, Hashable, Identifiable { public var id: String; public var fileURL: URL; public var name: String; public var summary: String?; public var events: [ScriptEventName]; public var problem: ScriptProblem? }
public final class ScriptLibrary: Sendable {
    public init(directory: URL); public var directory: URL { get }
    public func scripts() -> [ScriptInfo]; public func changes() -> AsyncStream<[ScriptInfo]>; public func source(of id: String) throws -> String
}   // 目录新建时复制示例；首次扫描与语法检查异步，完成前 scripts 为空，完成后 changes 推送并向后续订阅者提供当前列表；监视合并 200 ms；id 为文件名去掉 .js，保留 stopAll / revealFolder / manage
public struct ScriptCallContext: Sendable, Hashable { public var caller: String; public var callerName: String; public var session: SessionID?; public var selection: [String]; public init(caller: String, callerName: String, session: SessionID?, selection: [String]) }
public protocol ScriptHost: Sendable { func call(_ method: ScriptAPI.Method, _ args: [JSONValue], context: ScriptCallContext) async throws -> JSONValue }
public enum ScriptAPI { public enum Method: String, Sendable, CaseIterable { case book, page, pages, selection, command, goTo, open, toast, confirm, prompt, storageGet, storageSet, storageRemove }; public static let syncShimSource: String }
public enum ScriptTrigger: Sendable, Hashable { case command, event(ScriptEventName) }
public struct ScriptRun: Sendable, Hashable { public var runID: UInt64; public var scriptID: String; public var session: SessionID?; public var trigger: ScriptTrigger }
public enum ScriptRunState: Sendable, Hashable { case idle, queued, running(since: Date) }
public enum ScriptRunEvent: Sendable { case started(ScriptRun), finished(ScriptRun), failed(ScriptRun, ScriptProblem), stopped(ScriptRun) }
public final class ScriptRuntime: Sendable {
    public init(library: ScriptLibrary, log: ScriptLog, maxConcurrent: Int = 4)
    public func setHost(_ host: any ScriptHost)
    public func run(_ id: String, arguments: [String: JSONValue]?, context: ScriptCallContext)
    public func dispatch(_ event: ScriptEventName, payload: [String: JSONValue], session: SessionID?)
    public func hasSubscribers(for event: ScriptEventName) -> Bool
    public func stop(_ id: String); public func stopAll()
    public func runStates() -> [String: ScriptRunState]; public func runStateChanges() -> AsyncStream<[String: ScriptRunState]>; public func events() -> AsyncStream<ScriptRunEvent>
}   // 同组串行；pageChanged 排队仅留最新，其他同组最多排 8 项
public struct ScriptLogEntry: Sendable, Hashable, Identifiable { public var id: UInt64; public var date: Date; public var source: String; public var level: Level; public var text: String; public enum Level: String, Sendable { case info, warning, error } }
public final class ScriptLog: Sendable { public init(capacity: Int = 500); public func append(source: String, level: ScriptLogEntry.Level, text: String); public func entries() -> [ScriptLogEntry]; public func changes() -> AsyncStream<[ScriptLogEntry]>; public func clear() }
public final class ScriptStorage: Sendable { public init(fileURL: URL) throws; public func get(_ script: String, _ key: String) -> JSONValue; public func set(_ script: String, _ key: String, _ value: JSONValue) async throws; public func remove(_ script: String, _ key: String) async throws; public func changes() -> AsyncStream<DocumentChange> }   // 转发底层存储的重载和文件错误；缺文件时首次写入才创建
public struct ExternalCommand: Codable, Sendable, Hashable, Identifiable { public enum Kind: String, Codable, Sendable { case application, program, shell }; public var id: String; public var name: String; public var kind: Kind; public var program: String?; public var arguments: String; public var workingDirectory: String?; public var showOutput: Bool }
public struct ExternalCommandFile: Codable, Sendable, Hashable { public var commands: [ExternalCommand] }
public struct TemplateValues: Sendable { public var files: [String]; public var book: String?; public var page: Int? }
public enum CommandTemplate { public static func programArguments(_ template: String, values: TemplateValues) throws -> [String]; public static func shellInvocation(_ template: String, values: TemplateValues) -> ShellInvocation; public static let placeholders: [String] }
public struct ShellInvocation: Sendable, Hashable { public var script: String; public var positional: [String]; public var environment: [String: String] }   // 文件值通过位置参数及环境变量传入，不拼入脚本
// Shell 模板推荐直接写占位符，不自行加引号；单引号内不展开，双引号内在 zsh 默认选项（不拆词）下可用。
// 回显遵循 Shell 自身语义：命令替换 $(…) 会移除输出末尾的换行。
public struct ProcessResult: Sendable, Hashable { public var exitCode: Int32; public var stdout: String; public var stderr: String }
public final class ProcessRunner: Sendable { public init(); public func run(executable: String, arguments: [String], workingDirectory: String?) async throws -> ProcessResult; public func runShell(_ invocation: ShellInvocation, workingDirectory: String?) async throws -> ProcessResult }   // shell 固定 /bin/zsh -l；进程组取消时 TERM，250 ms 后 KILL；输出各保留最后 64 KB

// MVPlugins
public enum PluginPermission: String, Sendable, Codable, CaseIterable, Hashable { case network, commands }
public enum PluginRuntimeKind: Sendable, Hashable, Codable { case javascript(entry: String), process(command: String, arguments: [String]) }
public enum DockEdgeName: String, Sendable, Hashable, Codable { case left, right, bottom }
public struct PluginPanelDeclaration: Sendable, Hashable, Codable, Identifiable { public var id, title, entry: String; public var symbol: String?; public var defaultEdge: DockEdgeName? }
public struct PluginProblem: Sendable, Hashable, Error, LocalizedError { public var file: String; public var line: Int?; public var column: Int?; public var message: String }
public struct PluginManifest: Sendable, Hashable, Codable {
    public var name, version: String; public var description: String?; public var runtime: PluginRuntimeKind?
    public var permissions: [PluginPermission]; public var commands: [PluginCommandDeclaration]; public var events: [ScriptEventName]
    public var sources: [PluginSourceDeclaration]; public var filters: [PluginFilterDeclaration]; public var panels: [PluginPanelDeclaration]
    public static func isValidPluginID(_ id: String) -> Bool
    public static func parse(data: Data, file: String = "manifest.json") -> Result<PluginManifest, PluginProblem>
}
public struct PluginInfo: Sendable, Hashable, Identifiable { public var id: String; public var directory: URL; public var manifest: PluginManifest?; public var problem: PluginProblem? }
public final class PluginLibrary: Sendable { public let directory: URL; public init(directory: URL); public func plugins() -> [PluginInfo]; public func changes() -> AsyncStream<[PluginInfo]> }
public struct PluginState: Codable, Sendable, Hashable { public var enabled: Bool; public var grantedPermissions: [PluginPermission] }
public struct SourceInstance: Codable, Sendable, Hashable, Identifiable { public var id: UUID; public var plugin, type, name: String; public var values: [String: String]; public static func partitionValues(_ allValues: [String: String], declaration: PluginSourceDeclaration?) -> (publicValues: [String: String], secretValues: [String: String]) }
public struct PluginSettingsFile: Codable, Sendable, Hashable { public var plugins: [String: PluginState]; public var sources: [SourceInstance] }
public enum PluginStatus: Sendable, Hashable { case disabled, needsConsent, ready, running(since: Date), failed(String), invalid(PluginProblem) }
public final class PluginSecrets: Sendable { public init(fileURL: URL) throws; public func values(for source: UUID) -> [String: String]; public func set(_ values: [String: String], for source: UUID) async throws; public func remove(source: UUID) async throws }   // 原子 0600 权限；读取发现宽松权限自动修正
public protocol PluginAPIHost: Sendable { func call(plugin: String, method: ScriptAPI.Method, params: [JSONValue], context: ScriptCallContext) async throws -> JSONValue }
public struct PluginHostConfiguration: Sendable { public var pythonLibraryDirectory: URL?; public var supportDirectory: URL?; public var appVersion, language: String; public var idleTimeout, requestTimeout, filterTimeout: Duration; public var httpHandler: (@Sendable (PluginHTTPRequest) async throws -> PluginHTTPResponse)? }
public final class PluginHost: Sendable {
    public let log: ScriptLog
    public init(library: PluginLibrary, settings: JSONDocumentStore<PluginSettingsFile>, secrets: PluginSecrets, log: ScriptLog, configuration: PluginHostConfiguration = PluginHostConfiguration())
    public func setAPIHost(_ host: any PluginAPIHost)
    public func statuses() -> [String: PluginStatus]; public func statusChanges() -> AsyncStream<[String: PluginStatus]>
    public func enabledPlugins() -> [PluginInfo]
    public func panelCall(plugin: String, method: ScriptAPI.Method, params: [JSONValue], context: ScriptCallContext) async throws -> JSONValue
    public func runCommand(plugin: String, command: String, arguments: [String: JSONValue]?, context: ScriptCallContext) async throws -> JSONValue
    public func hasSubscribers(for event: ScriptEventName) -> Bool
    public func dispatch(_ event: ScriptEventName, payload: [String: JSONValue], session: SessionID?)
    public func stop(_ plugin: String); public func shutdown()
}
public final class HTTPByteSource: ByteSource, Sendable { public let identity: ContentIdentity; public let url: URL; public let headers: [String: String] }
public final class PluginSourceProvider: ContainerProvider, Sendable {
    public init(host: PluginHost, extracts: ExtractStore, requestTimeout: TimeInterval = 15)
    public static func root(for source: UUID) -> Location.Root
    public static func sourceID(of root: Location.Root) -> UUID?
}
public final class PluginFilterRunner: PluginFilterExecuting, Sendable { public init(host: PluginHost) }

// MVServices
public struct LibraryBookLoader: BookLoader {
    public init(files: any BookLoader, playlists: any BookLoader)
}   // playlistID 非 nil 时分派到列表加载器，其余走文件加载器；Mock 共用。
public struct CoreConfiguration: Sendable {
    public var supportDirectory: URL; public var cacheDirectory: URL
    public var browseBounds: PixelSize; public var helperExecutable: URL?; public var pythonLibraryDirectory: URL?
    public init(supportDirectory: URL, cacheDirectory: URL, browseBounds: PixelSize, helperExecutable: URL? = nil, pythonLibraryDirectory: URL? = nil)
}   // browseBounds 由 App 提供显示器像素尺寸；helperExecutable 为辅助进程可执行文件；pythonLibraryDirectory 加入外部程序插件 PYTHONPATH
@MainActor public final class CoreServices {
    public static func make(configuration: CoreConfiguration) async throws -> CoreServices
    public convenience init(sources: any SourceRegistry, pipeline: any ImagePipeline, settings: any SettingsStore, commands: CommandRegistry, bookshelf: any Bookshelf, loader: any BookLoader, library: (any LibraryStore)? = nil, search: SearchCatalog? = nil, indexer: FolderIndexer? = nil)   // Mock 等消费方的构造入口
    public let sources: any SourceRegistry; public let pipeline: any ImagePipeline; public let settings: any SettingsStore
    public let commands: CommandRegistry; public let bookshelf: any Bookshelf; public let keyBindings: JSONDocumentStore<KeyBindingsFile>?; public let menus: JSONDocumentStore<MenuFile>?   // Mock 为 nil；keybindings.json v2（兼容 v1），menus.json v1
    public let scriptLibrary: ScriptLibrary?; public let scriptRuntime: ScriptRuntime?; public let externalCommands: JSONDocumentStore<ExternalCommandFile>?
    public let scriptStorage: ScriptStorage?; public let scriptLog: ScriptLog?   // make 创建，Mock 为 nil
    public let pluginLibrary: PluginLibrary?; public let pluginHost: PluginHost?; public let pluginSettings: JSONDocumentStore<PluginSettingsFile>?; public let pluginSecrets: PluginSecrets?   // make 创建，Mock 为 nil
    public let fileOperations: FileOperationService?   // Mock 为 nil
    public let library: (any LibraryStore)?   // make 为 SQLite；makeMock 为内存 MockLibraryStore
    public let availability: AvailabilityChecker?   // Mock 为 nil
    public let search: SearchCatalog?   // make 为真实 SearchCatalog；makeMock 使用临时目录的 CacheIndex 接入真实 SearchCatalog
    public let indexer: FolderIndexer?  // make 与 makeMock 均接入真实 FolderIndexer
    public func appliedFileChanges() -> AsyncStream<[FileChange]>   // 目录缓存、元数据迁移/改挂、书记忆、资料库迁移尝试和活跃会话处理后广播；资料库失败仍交付本批，支持多个订阅者，Mock 为空流
    public func interruptedTransfersReport() async -> ResumeReport?   // 等待启动恢复并返回同一份结果；Mock 为 nil
    public nonisolated func metadataDetails(for entry: Entry) async throws -> ImageDetails   // 经 SourceRegistry 增量读前 64 KB（上限 MediaProbe.headerLimit），压缩包内条目同样可读
    public func makeSession() -> ReaderSession   // 组合根弱引用会话，以便退出时 flush
    public func flushPersistentState() async throws   // 导出前等待待写历史，冲刷书记忆与资料库
    public func shutdown() async   // 先停止脚本与插件；会话 flush → pipeline.shutdown → 设置 flush → 资料库 flush → 缓存索引 flush → 调度器 shutdown；总时限 1 秒，超时返回且不再开始写入
}
// 组合根订阅文件变更：先收集 moved 涉及的元数据迁移对（含目录后代）→ 目录缓存 → MetadataIndex.move 与 .rewritten 的 store/remove + pipeline.carryOver → 冲刷相关会话及待写历史 → 按每个 moved 迁移书记忆与 library.apply → 会话（.rewritten 仅原位更新 identity 与 metadata，不重载）→ 广播。
// library.apply 失败只记日志，其事务保持三表原样；会话照常跟随真实文件位置并广播本批，不补偿、不重试。旧资料库项由检查器显示找不到，由用户移除或重新加入。
// makeSession 的 onBookOpened 记录历史；退出先等已排队的历史，再冲刷会话与持久化。启动时异步恢复中断传输。
// library.items / playlistRemoved 重载所有打开对应列表的会话；relocated 不重载，快照回写不通知。
// make 创建空 CommandRegistry，命令处理器由 App 登记。组合根统一订阅内存压力和全局设置变化：
// warning/critical 将四块内存缓存收缩至预算的 50%/25% 并取消 background 预取；设置变化更新全部缓存预算，L3 开关下次启动生效。
// MVTestSupport：extension CoreServices { static func makeMock(_ options: MockOptions = MockOptions()) -> CoreServices }

// MVLayout：App 侧的纯计算，不依赖 AppKit
public struct ViewerTransform: Sendable, Hashable {
    public var zoom: Double      // 相对 PageFrameFit 的倍数
    public var offset: CGPoint   // 页帧中心相对视口中心，设备像素
    public func zoomed(by factor: Double, around point: CGPoint, frame: CGSize, viewport: CGSize) -> ViewerTransform   // 光标处的内容不动
    public func panned(by delta: CGPoint, frame: CGSize, viewport: CGSize) -> ViewerTransform
    public func clamped(frame: CGSize, viewport: CGSize) -> ViewerTransform   // 小于视口时居中，大于视口时不留空
    public func isAtVerticalEdge(goingDown: Bool, frame: CGSize, viewport: CGSize) -> Bool   // 往下或往上看是否到头
}
/// 图片上下超出视口时，滚到头之后何时翻页。
public struct EdgeTurn: Sendable {
    public enum Phase: Sendable { case wheel, began, changed, ended, momentum }
    public enum Action: Sendable, Equatable { case pan, turn, ignore }
    public init()
    public mutating func feed(deltaY: Double, atEdge: Bool, phase: Phase, time: Double) -> Action
}
public enum CollectionLayoutKind: String, Codable, Sendable, CaseIterable { case masonry, grid, verticalStrip, horizontalStrip; public var isHorizontal: Bool { get } }
public enum LayoutMove: Sendable { case up, down, left, right }
public struct LayoutAnchor: Sendable, Hashable { public var index: Int; public var offset: Double; public var extent: Double; public init(index: Int, offset: Double, extent: Double) }
// offset 是沿阅读方向，锚点项前沿到视口前沿的点数，项跨过视口前沿时为负；此时按 extent 把 offset 换算到项的新长度。
public struct CollectionLayout: Sendable {   // 砌体和两种条只排已知宽高比的最长前缀；网格与宽高比无关，所有项都排
    public let kind: CollectionLayoutKind; public let viewportSize: CGSize; public let itemExtent: Double; public let spacing: Double; public let direction: ReadingDirection
    public private(set) var contentSize: CGSize; public let columnCount: Int
    public init(kind: CollectionLayoutKind, viewportSize: CGSize, itemExtent: Double, spacing: Double, direction: ReadingDirection)
    public var count: Int { get }
    public mutating func setAspectRatios(_ ratios: [Double?])   // 已排部分不变时在尾部追加，变了就从头重排
    public func frame(of index: Int) -> CGRect?
    public func items(in rect: CGRect) -> [(index: Int, frame: CGRect)]
    public func index(moving index: Int, _ move: LayoutMove) -> Int?   // 方向键：按画面几何找相邻项
    public func leadingAnchor(in viewport: CGRect) -> LayoutAnchor?   // 尺寸、种类、方向变化时用
    public func reorderAnchor(in viewport: CGRect, selected: Int?) -> LayoutAnchor?   // 整体重排时用：选中项，没有时取中心项
    public func viewportOrigin(restoring anchor: LayoutAnchor) -> CGPoint?   // 锚点项还没排时为 nil
}
public struct PanelID: RawRepresentable, Hashable, Codable, Sendable, CodingKeyRepresentable { public var rawValue: String; public init(rawValue: String); public init(_ rawValue: String); public var isPluginPanel: Bool { get } }
public enum DockEdge: String, Codable, Sendable, CaseIterable { case left, right, bottom }
public enum DockStackStyle: String, Codable, Sendable { case tabs, split }
public struct DockArea: Codable, Sendable, Hashable {
    public var panels: [PanelID]; public var style: DockStackStyle; public var selected: PanelID?; public var weights: [PanelID: Double]; public var size: Double; public var isCollapsed: Bool
    public init(panels: [PanelID] = [], style: DockStackStyle = .tabs, selected: PanelID? = nil, weights: [PanelID: Double] = [:], size: Double, isCollapsed: Bool = false)
}
public struct DockFrame: Codable, Sendable, Hashable { public var x: Double; public var y: Double; public var width: Double; public var height: Double; public init(x: Double, y: Double, width: Double, height: Double) }
public struct FloatingPanel: Codable, Sendable, Hashable {
    public var panel: PanelID; public var frame: DockFrame; public var home: DockEdge; public var isHidden: Bool; public var settings: JSONValue?
    public init(panel: PanelID, frame: DockFrame, home: DockEdge, isHidden: Bool = false, settings: JSONValue? = nil)
}
public enum DockTarget: Hashable, Sendable { case area(DockEdge, index: Int), floating(DockFrame) }   // index 是可见面板中的位置
public enum PanelPlacement: Hashable, Sendable { case docked(DockEdge, index: Int), floating(index: Int) }   // docked 的 index 含隐藏的面板
public struct DockLayout: Codable, Sendable, Hashable {   // layout.json 的内容；变换都是纯函数，返回新的布局
    public var left: DockArea; public var right: DockArea; public var bottom: DockArea
    public var floating: [FloatingPanel]; public var hidden: Set<PanelID>; public var settings: [PanelID: JSONValue]
    public init(left: DockArea, right: DockArea, bottom: DockArea, floating: [FloatingPanel] = [], hidden: Set<PanelID> = [], settings: [PanelID: JSONValue] = [:])
    public subscript(edge: DockEdge) -> DockArea { get }
    public func placement(of panel: PanelID) -> PanelPlacement?
    public func visiblePanels(in edge: DockEdge) -> [PanelID]
    public func isShowing(_ edge: DockEdge) -> Bool
    public func currentTab(in edge: DockEdge) -> PanelID?
    public func isPanelVisible(_ panel: PanelID) -> Bool
    public func settings(of panel: PanelID) -> JSONValue?
    public func moving(_ panel: PanelID, to target: DockTarget) -> DockLayout
    public func inserting(_ panel: PanelID, at target: DockTarget, settings: JSONValue?) -> DockLayout   // 跨窗口移动的两端
    public func removing(_ panel: PanelID) -> DockLayout
    public func docking(_ panel: PanelID) -> DockLayout   // 浮动面板回到原来的区
    public func togglingStyle(_ edge: DockEdge) -> DockLayout
    public func selecting(_ panel: PanelID) -> DockLayout
    public func resizing(_ edge: DockEdge, to size: Double) -> DockLayout
    public func reweighting(_ edge: DockEdge, _ weights: [PanelID: Double]) -> DockLayout
    public func settingCollapsed(_ edge: DockEdge, _ isCollapsed: Bool) -> DockLayout
    public func togglingArea(_ edge: DockEdge) -> DockLayout
    public func togglingAllAreas() -> DockLayout
    public func togglingPanel(_ panel: PanelID, defaultEdge: DockEdge) -> DockLayout
    public func movingFloating(_ panel: PanelID, to frame: DockFrame) -> DockLayout
    public func settingSettings(_ value: JSONValue, for panel: PanelID) -> DockLayout
    public func adoptingFloating(of other: DockLayout) -> DockLayout   // 浮动面板全应用一份：采用对方的浮动列表，并移走自己停靠着的同一面板
    public func sanitized(knownPanels: Set<PanelID>) -> DockLayout   // 整理从文件读入的布局；plugin. 前缀面板视同已知
    public func displayed(available: Set<PanelID>) -> DockLayout     // 去掉不在 available 中的面板，选中项不可用时为 nil
    public func merging(unavailableFrom saved: DockLayout, available: Set<PanelID>) -> DockLayout   // 把 saved 中不可用面板按原位并回显示布局
}
public struct LayoutScheme: Codable, Sendable, Hashable { public var name: String; public var layout: DockLayout; public init(name: String, layout: DockLayout) }
public struct LayoutSchemesFile: Codable, Sendable, Hashable { public var schemes: [LayoutScheme]; public init(schemes: [LayoutScheme] = []) }   // layout-schemes.json（v1）的内容
```

## 5. 关口

| 关口 | 时机 | 决定内容 | 依据 |
|---|---|---|---|
| G0 | S0 完成 | 见下方说明 | 见下方说明 |
| G1 | S1 完成 | 契约是否稳定，解码与管线是否满足预算；编写 S2 的任务文档 | 各任务的测试和集成测试 |
| G2 | S2 完成 | P0 是否完成 | requirements.md §5 的验收项全部实测通过 |
| G3–G5 | 各 P1 阶段末 | 阶段功能是否完成 | 阶段任务的验收 |
| G6 | 发布前 | 能否公开仓库 | P1 全部完成，隐私审查通过 |

G0 的决定内容：
- NAS 访问方式：用系统挂载（SMB 或 NFS），还是内置 SMB。
- 是否用 XPC 隔离网络 I/O。
- 契约定稿，把 S0-T4 的差异并入 §4。
- 编写 S1 的任务文档。

G0 的依据：
- S0-T2 的实测数据和复杂度估算。
- 用户的规则：只有在系统挂载上解决延迟的复杂度明显高于内置 SMB 时，才改用内置 SMB。
- 内置 SMB 会牵涉凭据管理、LGPL 动态链接和视频的读取方式，选它之前先征求用户同意。

G0 已于 2026-11-01 完成：
- 用系统挂载，协议用 NFS，不内置 SMB（§3.2）。
- 网络卷上的阻塞调用放进辅助进程（§3.2）。
- §4 已并入 S0-T4 的差异，§3.8 已写入 S0-F1 的结论。
- S1 的任务文档见 `docs/plans/tasks/S1-*.md`。

在每个关口，向用户汇报结论与证据；需要用户决定的事项先询问。必要时更新本文，再编写下一阶段的任务文档。
