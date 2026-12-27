# Venera Prime 2.8.7

## 本次更新

- **SAF 取消清理、失败明细、worker 释放与冷启动自动续传开关 #90**（@suppermanzero；实现贡献：@JieZhiF）：
  - 在 `safDownloadMode = staging` 下对已有本地漫画重新下载或追加时，启动原生批量拷贝前即登记新增 SAF 目标路径，取消时一并清理新增页与空新建章节目录，并保留原有文件；同时优化 Android SAF 取消清理路径。
  - 补齐元数据加载（`comicInfo`）、封面下载（`cover`）与收尾校验（`finalize`）路径的失败明细记录，以及对应阶段重试成功后的自动清理。
  - `_deleteDirectoriesInIsolate` 改为仅在涉及 `android://` 路径时初始化 `SAFTaskWorker`，并在 `try / finally` 中调用 `dispose()`。
  - 在网络设置中新增「启动后自动继续未完成的下载」开关（默认关闭，维持原手动继续行为；开启后重启应用时自动恢复队列中未完成的下载任务）。
- **#90 补充静态审阅问题修复 #90**（@suppermanzero；实现贡献：@JieZhiF）：
  - 阅读页加载期间对 `_imageViewController` 增加空值保护，避免单击、复制或保存触发空指针异常。
  - `retryAllErroredDownloads` 改为先清理错误标记再统一调用 `scheduleDownloads()`，不再逐任务调用 `startTaskManually`，遵守最大同时下载数限制。
  - `switchToExistingLibrary` 先扫描目标目录再原子替换失效相对路径记录；扫描失败或目录消失时保留旧数据。
  - `openFavPanel` 不再把整个侧栏生命周期包在 `DataSync.runBatched` 中，减少 WebDAV 自动同步延迟窗口。
  - 「调试 → 清理中转缓存」前检查是否存在未完成下载任务，提示「请先完成或取消未完成的下载任务。」而非仅判断运行中任务。
  - 将「没有图片」「未知错误」「打开文件夹失败」等提示文案接入 `.tl` 翻译，并修复 `lib/pages/settings/about.dart` 中 `sort_child_properties_last` lint 提示。
- **冷启动漫画源异步初始化与无感首屏修复 #91**（@suppermanzero；实现贡献：@JieZhiF）：
  - `ComicSourceManager` 暴露初始化就绪／进行中／错误状态，通过 `ensureComicSourcesInitialized()` 统一门控，移除原有固定 500ms 延迟；启动门控仅在首帧回调后放行（移除 50ms 兜底定时器），无头模式显式跳过门控。
  - 分类、发现、搜索、聚合搜索、收藏及阅读页在源初始化期间改为静默延迟加载指示（`DelayedProgressIndicator`）或可重试错误状态，不再误显示空态或丢失已保存的网络收藏夹；统一 `SearchPage` 各状态 sliver 结构并跳过冷启动首次 200ms 展开动画，为 `FavoritesOverview` 预留网络收藏夹高度。
  - 首页漫画源卡片在初始化或错误状态下隐藏 `0` 数量徽标并预留单行高度；`NaviPane` 首帧直接落到目标响应式断点；`storeState()` 补齐 `mounted` 守卫。
  - 清理无效收藏（`removeInvalid`）等待初始化完成，失败时返回 `0` 且不删除数据；`LocalComic` 保留原网络下载来源的 `comicType`，使收藏／历史角标与收藏转换保持准确；`Unknown:<int>` source key 可往返还原原 `ComicType`。
- **本地页按收藏状态筛选 #82**（@HHHHia；实现贡献：@JieZhiF）：在本地漫画页新增「全部 / 已收藏 / 未收藏」筛选条，并监听收藏与漫画源变化即时刷新列表。
- **随机漫画记住上次筛选条件 #83**（@HHHHia；实现贡献：@JieZhiF）：在首页「随机漫画」弹窗中持久化来源、收藏夹与阅读状态筛选条件，并新增「保存偏好」按钮。
- **阅读器保存／分享文件名转义与长度限制 #89**（@zhihezihe；实现贡献：@JieZhiF）：新增 `sanitizeSaveFileName()`，统一处理 `saveFile` 与 `Share` 的路径分隔符、特殊字符及 UTF-8 字节长度（保留合法扩展名，避免长标题或特殊字符导致保存失败），并为阅读器保存图片补齐异常捕获与日志记录。
- **设置页搜索与 SAF 下载模式切换防护**（实现贡献：@JieZhiF）：
  - 在设置页标题旁新增「搜索设置」入口，支持模糊匹配并在结果与子页面中高亮关键词。
  - 切换外置目录（SAF）下载模式前等待下载队列就绪，存在未完成下载时拦截并提示，同时在当前为本地内部存储或检测到残留中转文件时给出确认提示。
- **清除磁盘缓存时同步清理内存图片缓存 #49**（原作者 @sakana155，`LoliMeoww` 代发；实现贡献：@JieZhiF）：在「设置 → 应用 → 清除缓存」执行 `CacheManager().clear()` 后同步调用 `imageCache.clear()` 与 `imageCache.clearLiveImages()`，避免已解码的异常纹理继续留在内存中。关联 #49，该改动仅作为清理手段补充，待原提出者确认黑图问题是否仍有发生。
- **调试页磁盘缓存拆项显示与冷启动 `Unknown:<hash>` 缓存污染修复**（实现贡献：@JieZhiF）：
  - 调试页将原先统称为「磁盘缓存」的 `App.cachePath` 测量拆分为「浏览/阅读图片缓存」「下载中转缓存」「其他/系统文件」（含 `oat_primary` 等说明）和「缓存目录总计」；增加 `_measureGeneration` 并发防竞态守卫，并在清理中转缓存后立即更新统计。
  - `ImageDownloader`（`loadThumbnail`、`_loadComicImage`、`invalidateComicImage`）在源初始化完成前解析 `Unknown:<hash>` key，若初始化后仍未解析则跳过 `CacheManager` 读写，避免重复缓存；修复 `CachedImageProvider` 本地封面回退改用 `comicTypeFromSourceKey`，简化 `LocalFavoriteImageProvider` 的 `sourceKey` 回退。

> 另注：GitHub API 返回 403 时在「关于 → 检查更新」中补充限流／权限提示文案（`lib/pages/settings/about.dart`）。

## 请更新后验证并反馈

请关联 issue 的提出者安装 2.8.7，按原来的复现步骤复查：

- 若问题已解决，请在原 issue 中确认，并及时关闭尚未关闭的 issue。
- 若问题仍存在，请在原 issue 提供版本号、系统与设备、漫画源、复现步骤，以及必要的日志或录屏；已关闭的问题也可继续留言或重新打开。
- 日志、截图和录屏请遮盖账号、密码、令牌及 WebDAV 私有地址等敏感信息。
- 关联 issue 不代表所有设备、漫画源及服务端都已验证，也不会自动关闭这些 issue。

## 历史待确认问题

| 相关 issue | 提出者 | 请复查的行为 |
| --- | --- | --- |
| #56 | @Cid0110 | 在历史记录或本地收藏中多选漫画后批量加入下载队列，检查去重与下载表现。 |
| #75 | @Placidh | 在阅读设置中开启「本漫画跳过首尾页」并设置起止页数，检查普通模式与瀑布流是否跳过指定页且短章节仍完整显示。 |
| #49 | @sakana155 | 阅读禁漫等漫画源如再次遇到纯黑图片，尝试单图刷新或在「设置 → 应用 → 清除缓存」后复查是否恢复显示。 |

以上历史问题对应的相关改动已包含在此前版本中，本次再次关联以收集升级后的复查结果；表内 issue 均已于发布前核实为 `OPEN` 状态（#80、#81 已于 2026-12-26 由提出者确认关闭，不再列入）。

## 验证范围

- 使用 Flutter 3.41.4（Dart 3.11.1，Linux WSL 环境）执行全库静态分析（`LD_LIBRARY_PATH=/home/viola/.local/lib flutter analyze --no-pub`）：`No issues found!`（耗时 20.2s）。
- 版本一致性校验（`RELEASE_TAG=v2.8.7 python3 tool/check_version.py`）：通过（`pubspec=2.8.7+287`、`runtime=2.8.7`、`doc/release-2.8.7.md`、`v2.8.7`）。
- 发布工作流测试（`test/release_workflow_test.dart`）：6 项全部通过。
- 发布身份校验测试（`python3 -m unittest -v tool/test_release_identity.py`）：7 项中 5 项通过（含新增的 `test_maintainer_jiezhif_commit_allowed`）；2 项既有测试（`test_bot_with_anonymous_commit`、`test_explicit_personal_trigger_opt_in`）因测试 fixture 使用 `Anonymous` 身份（不在 `permitted` 列表内）而失败，未改动既有 fixture。
- 全量自动化测试（`LD_LIBRARY_PATH=/home/viola/.local/lib flutter test --no-pub --reporter compact`）：120s 超时前共完成 496 项通过、16 项跳过；2 项异常分别为 `test/issues_82_83_89_90_test.dart` 中的 `Issue #83: RandomComicFilter persistence`（并发下临时目录与异步 `writeImplicitData()` 竞态，单独重跑该文件 7 项全部通过）与 `test/reader_chapter_direction_test.dart`（全量与单独 90s 超时均未完成，本版未改动阅读翻页方向逻辑）。
- 未验证范围：本次 `v2.8.7` 正式升版提交未在真机上验证正式包覆盖升级、iOS / macOS / Windows / Linux 桌面端实机表现，以及全部第三方漫画源和外部 WebDAV 服务端场景（此前 `86abf29` 对应的 MT 构建 `2.8.9-MT` 已在 Xiaomi 23043RP34C / `arm64-v8a` 上验证安装与 `cache.db` 无 `Unknown:` 污染，该结果不代表正式包覆盖升级已验证）。

AI 模型：Gemini Helium (High)（具体型号未提供）｜参与范围：发布准备、版本更新、维护者身份白名单更新、测试核验与发布说明
