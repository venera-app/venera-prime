# Venera Prime 2.8.9

> **兼容性提示**：由于本版本更新了 Flutter、AGP / Gradle / Kotlin 及 PDFium 等构建组件，部分设备、系统版本或插件场景可能出现兼容性问题，欢迎反馈并附上版本号、设备/系统信息与相关日志。

## 本次更新

- **升级 Flutter 工具链至 `3.50.4` 并对齐 Android / iOS / Linux 构建配置**（`176a2a7`、`d80e7be`、`5893a9d`）：
  - Flutter / Dart 约束经 `3.47.9` 过渡升级至 `3.50.4` / `>=3.14.0`，刷新锁文件并放宽 `packages/avif_native` 的 `code_assets` / `hooks` 依赖范围以适配 `hooks 2.2.0` 与 `code_assets 2.2.0`。
  - Android 对齐 Gradle `9.5.0`、AGP `9.3.1`、Kotlin `2.4.20`，移除 AGP 9 已废弃的 `android.defaults.buildfeatures.buildconfig=true`，启用 `android.nonFinalResIds=true` 与迁移标志（`android.builtInKotlin=false`、`android.newDsl=false`）；`android/build.gradle` 为 `flutter_inappwebview_android` 重定向 `proguard-android.txt` 至 `proguard-android-optimize.txt`，并将旧插件对齐至 `compileSdk 36` / `ndkVersion 28.0.13004108`；`packages/rhttp` 迁至 `ExecOperations`。
  - iOS 最低部署目标统一调整为 `15.0`（`Podfile`、`project.pbxproj`、`AppFrameworkInfo.plist`）；CI 中 `Build_Linux_ARM64` 升级至 Flutter `3.50.4`，`Build_Linux` 与 `Build_Linux_ARM64` 补充安装 `clang` 以编译 `pdfium_dart` 原生钩子。
  - 保留正式包多 ABI 构建配置（`armeabi-v7a`、`arm64-v8a`、`x86_64` 与通用 APK）及包名 `com.github.wgh136.venera.prime`。
- **新增 PDF 漫画导入支持（路线 A，导入期转存为本地图片目录）**（`d94ba3c`、`8808207`）：
  - 在导入菜单的归档选项与 EhViewer 之间新增「一个 PDF 文件」与「多个 PDF 文件」入口；与归档语义一致，默认转存至本地库目录并隐藏「复制到本地存储目录」。
  - 满足单对象、无旋转、无批注、无透明、无裁剪且为 `DeviceGray`/`DeviceRGB` 的 `DCTDecode` JPEG 页面直接无损直提原始字节流；非 JPEG 单纯单图页按原生分辨率提取；其余页面回退 `page.render()`（白底、上限 `4096×4096`）。Android 端 `≤ 800 万像素` 非 JPEG 页走 `venera/image_encode` 原生编码（含销毁期回调保护），超限或异常退回纯 Dart `Isolate.run`。
  - 单本导入遇到加密 PDF 时弹出密码框（支持显示/隐藏密码、回车提交、输错重试提示、取消时静默清理）；批量导入跳过加密 PDF（不污染错误列表）并在完成后弹窗汇总。
  - 补加 `%PDF-` 魔数识别与大小写不敏感扩展名校验，新增 `PdfImportException` 保留已翻译错误文案；`android://` SAF 源改用异步流式拷贝（`SAFTaskWorker`，`256 KiB` 分块，支持取消，兼容未知文件长度）；像素上限改用防 `uint32` 乘积溢出的除法比较；`sanitizeFileName` 增加 UTF-8 255 字节上限（按 rune 截断）与 Windows 保留设备名防护；引入 `pdfium_flutter ^0.4.4` 协同 iOS 15+ / macOS 12+ XCFramework 链接。
  - 边界说明：导入后的 PDF 为单话平铺目录（`chapters: null`、`downloadedChapters: []`）。
- **修复删除本地漫画文件未清历史时的 ID 复用串记录问题**（`64ae9e2`）：
  - `LocalManager.findValidId(ComicType.local)` 同时扫描 `HistoryManager().getAllTimes()` 中的本地记录 ID，避免仅删除文件未清阅读历史时，新导入漫画继承已删除漫画的旧进度。
- **消除 SAF 主线程线性扫描与 120Hz 翻页卡顿**（`61191ec`）：
  - 新增线程安全、有界 LRU 的 `SafDirectoryCache`（含 `dirVersions` / `globalVersion` 与 `putListingIfCurrent()` 防旧扫描覆盖），在 `_list()`、`loadChildren()`、`scanComicDirectory()`（要求 `docId` 完整）填充缓存，并在创建/写入/重命名/删除/拷贝等变更时精准失效。
  - `resolveNode()` 复用缓存 `isDir`（消除逐级 `getUriMime()` 查询），`onOpenPath()` 对子项跳过 `existsUri()`（保留根目录校验）；`fopen()`（仅 `mode == "r"` 且无 `_uriHandles` 冲突时）与 `statDoc()` 增加自愈重试；`file_io.h` 为普通文件增加 `fstat()` `reserve()` 预留提示（上限 `128 MiB`）。
  - `SAFTaskWorker` 升级为双 isolate 最小在途任务池（含 `onExit`/`onError`/`onDone`、`send()` 防护与 10s `readyPort` 超时清理）。
  - 新增共享异步 `readLocalFileBytes()`，移除 `ReaderImageProvider`、`CachedImageProvider`、`ImageFavoritesProvider`、`LocalManager.getImages()` 及阅读器保存/复制/收藏等路径中的同步 `File(...)` 与冗余 `exists()` 调用；同时为本地 `file://` 缩略图读取跳过网络并发槽位限制（`176a2a7`）。
  - `PhotoViewGallery.builder` 开启 `allowImplicitScrolling: true`；预加载移出 `builder()` 并以 `_lastPreCacheSignature` 和 `ImageCache.statusForKey` 去重（本地 `file://` 图库模式向前预加载最多 3 页、连续模式最多 2 页）；工具栏收起后通过 `AnimatedPositioned.onEnd` 将 `BackdropFilter` 模糊设为 `0`；Android 启用 `GestureBinding.instance.resamplingEnabled = true`。
  - `HistoryManager` 在正常打开与损坏恢复时统一设置 `PRAGMA busy_timeout = 5000;` 与 `PRAGMA journal_mode = WAL;`，并保护 `updateHistory()` 异步错误，缓解与并发 `VACUUM INTO` 备份的锁冲突。
- **新增本地漫画章节索引（`venera_chapters.json`）重建功能**（`e12a215`）：
  - 在本地页 **顶部 `...` 菜单**（全库）、**多选 `...` 菜单**（所选漫画）和 **单本卡片右键/菜单** 中新增「重建章节索引」。
  - 弹窗展示去重后的目标漫画数量，默认「**仅补齐缺失**」（保留已有 `venera_chapters.json`），可选「**全部覆盖重建**」（按数据库当前章节名与顺序重写），支持后台运行、进度条、中途取消与汇总提示（区分已写入、已存在跳过、无章节跳过、目录缺失、记录已移除、失败）。
  - 与 `completeTask`/`deleteComicChapters` 共享 `_runChapterMapTask` 按目录串行队列，目录并发变更时按 `current.baseDir` 二次加锁重读；`android://` SAF 路径复用单次 `openFileAsyncOrNull` 句柄，返回 `null` 时显式计为失败而不静默回退至原始 `dart:io` `File`；无章节记录的漫画（含单话平铺存储的 PDF 导入漫画）安全跳过且不会误删目录内已有映射文件。
  - 补齐 `zh_CN` / `zh_TW` 词条，结果分隔符按语言环境选择（避免污染全局标点字典）。

## 请更新后验证并反馈

- 请关联 issue 的提出者安装 2.8.9，按原来的复现步骤复查。
- 已解决时，请在原 issue 中确认，并及时关闭尚未关闭的 issue。
- 仍存在时，请在原 issue 提供版本号、系统与设备、漫画源、复现步骤，以及必要的日志或录屏；已关闭的问题也可继续留言或重新打开。
- 日志、截图和录屏请遮盖账号、密码、令牌及 WebDAV 私有地址等敏感信息。
- 关联 issue 不代表所有设备、漫画源及服务端都已验证，也不会自动关闭这些 issue。

## 历史待确认问题

| 相关 issue | 提出者 | 请复查的行为 |
| --- | --- | --- |
| #89 | @zhihezihe | 在阅读器保存或分享含特殊字符或超长标题的图片时，确认文件名正确转义并可正常保存／分享。 |
| #83 | @HHHHia | 在首页「随机漫画」弹窗修改并保存来源、收藏夹或阅读状态筛选条件，重启后确认条件保留且失效收藏夹可安全回退。 |
| #82 | @HHHHia | 在本地页顶部 `...` 菜单「收藏状态」子菜单中切换「全部 / 已收藏 / 未收藏」（该入口已于 2.8.8 收进顶部菜单），确认筛选即时生效且不改动收藏数据。 |
| #75 | @Placidh | 在阅读设置中开启「本漫画跳过首尾页」并设置起止页数，检查普通模式与瀑布流是否跳过指定页且短章节仍完整显示。 |
| #49 | @sakana155（@LoliMeoww 代发） | 阅读禁漫等漫画源如再次遇到纯黑图片，尝试单图刷新或在「设置 → 应用 → 清除缓存」后复查是否恢复显示。 |

以上历史问题对应的相关改动已包含在此前版本中，本次再次关联以收集升级后的复查结果；表内 issue 均已于 2026-12-29 核实为 `OPEN` 状态（`#56` 已于 `2026-12-28` 关闭，不再列入）。

## 验证范围

- **版本与发布校验**：`RELEASE_TAG=v2.8.9 python3 tool/check_version.py` 通过（`pubspec=2.8.9+289`、`runtime=2.8.9`、`doc/release-2.8.9.md`、`v2.8.9`）。
- **静态分析**：`assets/translation.json` 通过 `python3 -m json.tool` 校验；Flutter `3.50.4` 执行 `flutter analyze --no-pub --no-fatal-infos` 通过（0 error、0 warning，131 条既有弃用/风格 `info`）。
- **自动化测试**（模拟数据与临时目录，`flutter test --no-pub -j 1`）：
  - 10 个核心回归测试文件（`file_type_test`、`pdf_import_test`、`import_comic_test`、`local_find_valid_id_test`、`read_local_file_bytes_test`、`local_chapter_names_test`、`local_comics_page_test`、`local_comics_sort_test`、`release_workflow_test`、`issues_82_83_89_90_test`）**`66/66` 通过**（补充本文件前初跑 65/66，唯一失败为缺少 `doc/release-2.8.9.md`；补充后重跑 `release_workflow_test.dart` `6/6` 通过）。
  - `tool/test_release_identity.py`：7 项中 5 项通过（含 `test_maintainer_jiezhif_commit_allowed`）；2 项既有 `Anonymous` fixture 用例延续历史失败状态，未改动测试 fixture。
  - 同源 Kotlin 单元测试 `SafDirectoryCacheTest` 已于此前 MT 2.9.2-MT 分支通过 **`7/7`**（本分支代码一致）。
- **真机实测参考（同源 MT 构建）**：
  - `61191ec` 同源改动已在平板 `23043RP34C`（`pipa`，Android 14，120Hz，272 页 SAF PDF）对比实测：`Choreographer: Skipped frames` `204/77 -> 0`、`99th percentile` `1,700 ms -> 20 ms`、`Janky frames` `7.50% (6/80) -> 2.34% (10/427)`、末 120 帧最慢 `vsyncDelay` `1,725.3 ms -> 0.0 ms`。
  - `d94ba3c` / `8808207` 同源 PDF 导入与加密弹窗已在上述平板验证；`e12a215` 单话 PDF 漫画重建章节索引已确认提示「无章节跳过」。
- **六平台构建与发布**：本版本将通过 `.github/workflows/dispatch-release.yml` 触发机器人 `Build ALL` 流程执行 Android、iOS、macOS、Windows、Linux x64、Linux ARM64 六平台全量构建与发布（14 个标准附件）。
- **未验证范围**：正式包覆盖升级安装、多章节漫画在 `android://` SAF 下的 `venera_chapters.json` 写入/覆盖实测、iOS / macOS / Windows / Linux 桌面端实机表现、`armeabi-v7a` / `x86_64` 真机运行、全部第三方漫画源及外部 WebDAV 服务端场景尚未逐一复测；全量测试套件未在本分支全跑。

AI 模型：`Gemini 4 Helium High`｜参与范围：代码移植适配、版本更新、测试验证、发布说明编写与发布准备。
