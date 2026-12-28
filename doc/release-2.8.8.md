# Venera Prime 2.8.8

## 本次更新

- **冷启动本地 SAF 封面缓存与初始化门控 #92**（@JieZhiF，`634aa13`）：新增 `ensureSafInitialized()` 并加固 `SAFTaskWorker` 初始化、执行与销毁生命周期，避免冷启动首帧触发 `LateInitializationError` 与 2 秒退避重试；`android://` 本地封面接入 `CacheManager`（独立前缀键 `local_cover:`，共用 `cache.db` 与「清除缓存」入口），消除双重 `exists()` 扫描并在删除漫画时失效缓存。
- **导入弹窗卡死修复、取消支持与原生 SAF 目录扫描 #93**（@JieZhiF，`aea98cb`）：修复点击「在后台继续」后外层 `_ImportComicsWidget` 弹窗卡死及关闭按钮禁用的问题（补充 `PopScope` 与启动防护）；6 条导入路径统一支持取消与后台继续（`X`／返回键保持最小化到后台）；Android SAF 目录扫描改为原生 4 线程 `scanComicDirectory`（`flutter_saf/metadata`），复用首章封面，显著缩短多章节 SAF 导入耗时。
- **全应用统一错误提示并保留原始错误内容 #94**（@JieZhiF，`26895a0`）：新增 `formatUserError` 覆盖 WebDAV、网络、HTTP `400–5xx`、DNS/TLS/代理/超时/连接中断、文件与归档异常等常见错误，统一展示「中文简要说明 + 空行 + `原始错误：<脱敏且去堆栈内容>`」；保留 `AppDio.onError` 原有英文契约与 `CloudflareException:` / `REMOTE_BACKUP_NEWER:` 透传；`Toast` 移除 3 行截断并支持滚动，`showDialogMessage` 与 `NetworkError` 支持滚动选中与复制。
- **本地漫画 SAF 目录大小原生批量统计与持久化缓存 #95**（@JieZhiF，`6f95150`）：新增原生 `directorySize`（`flutter_saf/metadata` 独立线程池与 4 线程 BFS 查询 `COLUMN_SIZE`），绕开串行 `SAFTaskWorker`；引入 `_LocalComicSizeCache` 并持久化至本机 `appdata.implicitData['local_comic_sizes']`（不参与 WebDAV 同步），重进本地库或重启秒显不重扫，仅在章节增删、`createdAt` 变更、删除漫画或手动刷新书库时失效。
- **本地漫画收藏筛选收进顶部菜单 #96**（@suppermanzero，`20b5967`、`a642bd1`）：移除本地漫画页常驻的「全部 / 已收藏 / 未收藏」筛选条，恢复原有分类标签排版；在顶部 `...` 菜单「分类排序」后新增「收藏状态」子菜单（默认「全部」，当前项勾选，支持系统返回键回退，不持久化）；交换顶部 `...` 菜单与 `grid_view` 分类布局图标位置，并补齐 `zh_CN` / `zh_TW` 词条。
- **设置搜索直达定位、英文别名高亮与跳转动画优化 #97**（@JieZhiF，`487820b`、`000b9a4`）：点击设置搜索结果后直接跳到对应设置项位置；搜索「Auto Sync Data」等 WebDAV 子项时自动打开弹窗一次并高亮对应条目（关闭后不重复弹出）；通过英文键名、关键词或跨字段副标题命中时在搜索结果和详情页橙色高亮中文化标题；收起单栏跳转前的搜索框焦点，复用并释放过渡动画控制器，优化全屏阴影、`BlurEffect` 与 `SliverAppbar` 模糊以及多处 `MediaQuery.of` 订阅。REDMI K90 MAX 120Hz 实测有键盘跳转掉帧率从 `5.9–44.4%` 降至 `2.4–12.9%`，无键盘 `med_fence` 从 `2.3–4.1ms` 降至 `2.0–2.6ms`。
- **本地漫画默认排序改为按日期降序并展示日期**（@JieZhiF，`d3bccfa`）：默认排序改为 `timeDesc`（优先最后观看时间降序，未观看记录按下载/导入时间降序，最后导入排在最上），主页本地书架预览同步该顺序；排序选项调整为「日期降序 → 日期 → 名称」；在本地漫画卡片按 `YYYY-MM-DD HH:mm` 显示日期，不改动 `LocalComic.description`、不对主页 `SimpleComicTile` 叠加日期，也不强制迁移既有排序偏好。
- **下载漫画持久化 `venera_chapters.json` 章节名映射 #98**（@JieZhiF，`8e369c5`）：不重命名章节文件夹，在每本已下载漫画根目录写入 `venera_chapters.json`（按原图源顺序保存已下载章节的 `目录名 -> 章节标题`，特殊/无编号标题原样保留并维持原位）；`completeTask` 串行并原子写入（POSIX 路径复用 `atomicWriteString`），`deleteComicChapters` 同步更新或删空清理，`restoreDownloadBackup` 补写；`ImportComic` 与 `LocalManager.refresh()` 读取恢复章节标题与顺序（刷新已有 `ComicType.local` 漫画时同步重排并保留自定义标题）。边界说明：修复前已重新导入为 `ComicType.local` 且无映射文件的漫画无法自动恢复原始服务端章节名；当前按 `allChapters` 扁平记录，不含分组名。

## 请更新后验证并反馈

请关联 issue 的提出者安装 2.8.8，按原来的复现步骤复查：

- 若问题已解决，请在原 issue 中确认，并及时关闭尚未关闭的 issue。
- 若问题仍存在，请在原 issue 提供版本号、系统与设备、漫画源、复现步骤，以及必要的日志或录屏；已关闭的问题也可继续留言或重新打开。
- 日志、截图和录屏请遮盖账号、密码、令牌及 WebDAV 私有地址等敏感信息。
- 关联 issue 不代表所有设备、漫画源及服务端都已验证，也不会自动关闭这些 issue。

## 历史待确认问题

| 相关 issue | 提出者 | 请复查的行为 |
| --- | --- | --- |
| #56 | @Cid0110（@LoliMeoww 代发） | 在历史记录或本地收藏中多选漫画后批量加入下载队列，检查去重与下载表现。 |
| #75 | @Placidh | 在阅读设置中开启「本漫画跳过首尾页」并设置起止页数，检查普通模式与瀑布流是否跳过指定页且短章节仍完整显示。 |
| #49 | @sakana155（@LoliMeoww 代发） | 阅读禁漫等漫画源如再次遇到纯黑图片，尝试单图刷新或在「设置 → 应用 → 清除缓存」后复查是否恢复显示。 |

以上历史问题对应的相关改动已包含在此前版本中，本次再次关联以收集升级后的复查结果；表内 issue 均已于发布前核实为 `OPEN` 状态。

## 验证范围

- **版本与发布校验**：发布提交执行 `RELEASE_TAG=v2.8.8 python3 tool/check_version.py` 核验 `pubspec.yaml`（`2.8.8+288`）、`lib/foundation/app.dart`（`2.8.8`）、`doc/release-2.8.8.md` 与 `v2.8.8` 标签一致。
- **静态分析与自动化测试**（模拟数据与模拟漫画源）：本次发布包含的各功能提交均已通过对应 `dart analyze`、双轴 `/code-review` 与回归测试（其中 `8e369c5` 相关 6 个测试文件 26 通过 / 1 跳过；`d3bccfa` 相关 5 个测试文件 24/24 通过；此前 `2.8.9-MT` 对应功能已通过相应测试与小米平板 6 SAF 导入/错误提示/大小缓存验证，REDMI K90 MAX 已验证 `#96` 与 `#97` 对应改动）。
- **六平台构建与发布**：本版本通过 `.github/workflows/dispatch-release.yml` 触发机器人 `Build ALL` 流程执行 Android、iOS、macOS、Windows、Linux x64、Linux ARM64 六平台全量构建与发布。
- **未验证范围**：正式包覆盖升级安装、iOS / macOS / Windows / Linux 桌面端实机表现、`android://` SAF 下 `venera_chapters.json` 写路径、全部第三方漫画源及外部 WebDAV 服务端场景尚未逐一真机复测。

AI 模型：`Gemini 4 Helium (High)`｜参与范围：发布准备、版本更新、测试核验、发布说明编写与六平台机器人发布触发。
