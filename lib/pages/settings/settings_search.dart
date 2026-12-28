part of 'settings_page.dart';

const double _kSettingsSearchCacheExtent = 10000;
const double _kSettingsJumpTopGap = 24;

class SettingsSearchTarget {
  SettingsSearchTarget({
    required this.categoryIndex,
    required this.titleKey,
    required this.token,
  });

  final int categoryIndex;
  final String titleKey;
  final int token;
  bool _handled = false;

  bool get isHandled => _handled;

  bool claim() {
    if (_handled) return false;
    _handled = true;
    return true;
  }

  void expire() {
    _handled = true;
  }
}

class _SettingsCategoryScope extends InheritedWidget {
  const _SettingsCategoryScope({
    required this.categoryIndex,
    required super.child,
  });

  final int categoryIndex;

  static int? maybeOf(BuildContext context) {
    return context
        .getInheritedWidgetOfExactType<_SettingsCategoryScope>()
        ?.categoryIndex;
  }

  @override
  bool updateShouldNotify(_SettingsCategoryScope oldWidget) =>
      categoryIndex != oldWidget.categoryIndex;
}

class SettingsSearchScope extends InheritedWidget {
  const SettingsSearchScope({
    super.key,
    required this.query,
    this.target,
    this.aliasMatchedTitles = const {},
    required super.child,
  });

  final String query;
  final SettingsSearchTarget? target;
  final Map<int, Set<String>> aliasMatchedTitles;

  static SettingsSearchScope? maybeOf(BuildContext context) {
    return context.dependOnInheritedWidgetOfExactType<SettingsSearchScope>();
  }

  static String queryOf(BuildContext context) {
    return maybeOf(context)?.query ?? '';
  }

  static double? cacheExtentOf(BuildContext context) {
    final target = maybeOf(context)?.target;
    return (target != null && !target.isHandled)
        ? _kSettingsSearchCacheExtent
        : null;
  }

  static bool isAliasMatchedTitle(BuildContext context, String text) {
    final scope = maybeOf(context);
    if (scope == null || scope.aliasMatchedTitles.isEmpty) return false;
    final categoryIndex = _SettingsCategoryScope.maybeOf(context);
    if (categoryIndex == null) return false;
    return scope.aliasMatchedTitles[categoryIndex]?.contains(text) ?? false;
  }

  @override
  bool updateShouldNotify(SettingsSearchScope oldWidget) =>
      query != oldWidget.query ||
      target?.token != oldWidget.target?.token ||
      !identical(aliasMatchedTitles, oldWidget.aliasMatchedTitles);
}

class FuzzyMatchResult {
  const FuzzyMatchResult({
    required this.score,
    required this.matchedIndices,
  });

  final int score;
  final Set<int> matchedIndices;
}

class SettingsSearchEntry {
  const SettingsSearchEntry({
    required this.categoryIndex,
    required this.categoryKey,
    required this.titleKey,
    this.subtitleKey,
    this.keywords = const [],
    this.isVisible,
  });

  final int categoryIndex;
  final String categoryKey;
  final String titleKey;
  final String? subtitleKey;
  final List<String> keywords;
  final bool Function()? isVisible;

  bool get visible => isVisible?.call() ?? true;
}

class SettingsSearchResult {
  const SettingsSearchResult({
    required this.entry,
    required this.score,
    required this.titleMatches,
    required this.subtitleMatches,
    this.categoryMatches = const <int>{},
    this.matchedAlias,
    this.aliasMatches = const <int>{},
  });

  final SettingsSearchEntry entry;
  final int score;
  final Set<int> titleMatches;
  final Set<int> subtitleMatches;
  final Set<int> categoryMatches;
  final String? matchedAlias;
  final Set<int> aliasMatches;

  bool get isAliasOnlyMatch =>
      titleMatches.isEmpty && subtitleMatches.isEmpty && matchedAlias != null;
}

List<String> _splitTokens(String normalizedQuery) {
  return normalizedQuery
      .split(RegExp(r'\s+'))
      .where((token) => token.isNotEmpty)
      .toList();
}

Set<int> _matchTokensInText(String lowerText, List<String> tokens) {
  final indices = <int>{};
  for (final token in tokens) {
    final match = _matchSingleToken(lowerText, token);
    if (match != null) {
      indices.addAll(match.matchedIndices);
    }
  }
  return indices;
}

bool _isBoundaryChar(String text, int index) {
  if (index <= 0) return true;
  final prev = text.codeUnitAt(index - 1);
  return prev == 0x20 ||
      prev == 0x2D ||
      prev == 0x5F ||
      prev == 0x2F ||
      prev == 0x28 ||
      prev == 0xFF08;
}

FuzzyMatchResult? _matchSingleToken(String lowerText, String token) {
  if (token.isEmpty || lowerText.isEmpty) return null;

  // 1) Direct substring match (highest rank).
  final directIndex = lowerText.indexOf(token);
  if (directIndex >= 0) {
    final indices = <int>{
      for (var i = directIndex; i < directIndex + token.length; i++) i,
    };
    final prefixBonus = directIndex == 0 ? 150 : 0;
    final boundaryBonus = _isBoundaryChar(lowerText, directIndex) ? 50 : 0;
    final lengthPenalty = (lowerText.length - token.length).clamp(0, 100);
    return FuzzyMatchResult(
      score: 1000 + prefixBonus + boundaryBonus - directIndex - lengthPenalty,
      matchedIndices: indices,
    );
  }

  // 2) Ordered subsequence fuzzy match (tries each occurrence of token[0] and
  // picks the tightest / most contiguous span).
  if (token.length > lowerText.length) return null;
  FuzzyMatchResult? best;
  final firstUnit = token.codeUnitAt(0);
  for (var start = 0; start < lowerText.length; start++) {
    if (lowerText.codeUnitAt(start) != firstUnit) continue;
    final matched = <int>[start];
    var ti = 1;
    var cursor = start + 1;
    var consecutive = 0;
    var boundaryHits = _isBoundaryChar(lowerText, start) ? 1 : 0;
    while (ti < token.length && cursor < lowerText.length) {
      final targetUnit = token.codeUnitAt(ti);
      var found = -1;
      for (var j = cursor; j < lowerText.length; j++) {
        if (lowerText.codeUnitAt(j) == targetUnit) {
          found = j;
          break;
        }
      }
      if (found < 0) break;
      if (found == matched.last + 1) {
        consecutive++;
      } else if (_isBoundaryChar(lowerText, found)) {
        boundaryHits++;
      }
      matched.add(found);
      cursor = found + 1;
      ti++;
    }
    if (ti < token.length) break;
    final span = matched.last - matched.first + 1;
    final gapPenalty = (span - token.length) * 8;
    final score = (400 +
            consecutive * 35 +
            boundaryHits * 15 -
            gapPenalty -
            start)
        .clamp(1, 900);
    if (best == null || score > best.score) {
      best = FuzzyMatchResult(score: score, matchedIndices: matched.toSet());
    }
  }
  return best;
}

/// Fuzzy-matches [query] against [text], returning a score and exact character
/// indices in [text] to highlight.
///
/// Supports:
/// - direct substring match (highest rank)
/// - whitespace-separated multi-token match in any order
/// - ordered subsequence fuzzy match (e.g. `"外置模式"` matching `"外置目录（SAF）下载模式"`)
FuzzyMatchResult? fuzzyMatchText(String text, String query) {
  final trimmed = query.trim().toLowerCase();
  if (trimmed.isEmpty || text.isEmpty) return null;
  final lowerText = text.toLowerCase();

  // Direct substring match against the full trimmed query.
  final direct = _matchSingleToken(lowerText, trimmed);
  if (direct != null && direct.score >= 1000) {
    return direct;
  }

  // Multi-token match in any order.
  final tokens = _splitTokens(trimmed);
  if (tokens.length > 1) {
    final combinedIndices = <int>{};
    var totalScore = 700;
    var allMatched = true;
    for (final token in tokens) {
      final tokenMatch = _matchSingleToken(lowerText, token);
      if (tokenMatch == null) {
        allMatched = false;
        break;
      }
      combinedIndices.addAll(tokenMatch.matchedIndices);
      totalScore += tokenMatch.score >= 1000 ? 60 : 20;
    }
    if (allMatched && combinedIndices.isNotEmpty) {
      final minIdx = combinedIndices.reduce(math.min);
      final maxIdx = combinedIndices.reduce(math.max);
      final spanPenalty = ((maxIdx - minIdx + 1) - combinedIndices.length)
          .clamp(0, 200);
      return FuzzyMatchResult(
        score: (totalScore - spanPenalty).clamp(1, 999),
        matchedIndices: combinedIndices,
      );
    }
  }

  // Ordered subsequence fallback (strip whitespace for single compacted pass).
  final compact = tokens.join();
  return _matchSingleToken(lowerText, compact);
}

Set<int> _collectHighlightIndices(String text, String query) {
  final trimmed = query.trim();
  if (trimmed.isEmpty || text.isEmpty) return const <int>{};
  final full = fuzzyMatchText(text, trimmed);
  if (full != null) return full.matchedIndices;

  // For multi-token queries where one token matched category/keywords and
  // another token matched this text field, still highlight matched tokens.
  final tokens = _splitTokens(trimmed.toLowerCase());
  if (tokens.length <= 1) return const <int>{};
  return _matchTokensInText(text.toLowerCase(), tokens);
}

class HighlightedText extends StatefulWidget {
  const HighlightedText({
    super.key,
    required this.text,
    this.query,
    this.matchedIndices,
    this.highlightAll = false,
    this.style,
    this.maxLines,
    this.overflow,
    this.softWrap,
  });

  final String text;
  final String? query;
  final Set<int>? matchedIndices;
  final bool highlightAll;
  final TextStyle? style;
  final int? maxLines;
  final TextOverflow? overflow;
  final bool? softWrap;

  @override
  State<HighlightedText> createState() => _HighlightedTextState();
}

class _HighlightedTextState extends State<HighlightedText> {
  int? _scheduledTargetToken;

  void _scheduleJumpIfNeeded(SettingsSearchScope? scope) {
    final target = scope?.target;
    if (target == null || target.isHandled) return;
    final categoryIndex = _SettingsCategoryScope.maybeOf(context);
    if (categoryIndex != null && categoryIndex != target.categoryIndex) {
      return;
    }
    if (widget.text != target.titleKey.tl) return;
    if (_scheduledTargetToken == target.token) return;
    _scheduledTargetToken = target.token;

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final currentScope = context
          .getInheritedWidgetOfExactType<SettingsSearchScope>();
      final currentTarget = currentScope?.target;
      if (currentTarget == null ||
          currentTarget.token != target.token ||
          currentTarget.isHandled) {
        return;
      }
      final scrollable = Scrollable.maybeOf(context);
      final renderObject = context.findRenderObject();
      if (scrollable == null ||
          renderObject == null ||
          !renderObject.attached ||
          !scrollable.position.hasContentDimensions) {
        _scheduledTargetToken = null;
        return;
      }
      final viewport = RenderAbstractViewport.maybeOf(renderObject);
      if (viewport == null) {
        _scheduledTargetToken = null;
        return;
      }
      final revealed = viewport.getOffsetToReveal(renderObject, 0.0);
      if (!revealed.offset.isFinite) {
        _scheduledTargetToken = null;
        return;
      }
      if (!currentTarget.claim()) return;

      final topInset =
          MediaQuery.paddingOf(context).top +
          SliverAppbar.defaultToolbarHeight +
          _kSettingsJumpTopGap;
      final position = scrollable.position;
      final desired = (revealed.offset - topInset).clamp(
        position.minScrollExtent,
        position.maxScrollExtent,
      );
      if ((position.pixels - desired).abs() > 0.5) {
        position.jumpTo(desired);
      }
    });
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (widget.query != null) return;
    _scheduleJumpIfNeeded(SettingsSearchScope.maybeOf(context));
  }

  @override
  void didUpdateWidget(covariant HighlightedText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text) {
      _scheduleJumpIfNeeded(
        context.getInheritedWidgetOfExactType<SettingsSearchScope>(),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final effectiveQuery = widget.query ?? SettingsSearchScope.queryOf(context);
    final indices =
        widget.matchedIndices ??
        _collectHighlightIndices(widget.text, effectiveQuery);
    final highlightWhole =
        widget.highlightAll ||
        (indices.isEmpty &&
            widget.matchedIndices == null &&
            widget.query == null &&
            SettingsSearchScope.isAliasMatchedTitle(context, widget.text));

    if (indices.isEmpty && !highlightWhole) {
      return Text(
        widget.text,
        style: widget.style,
        maxLines: widget.maxLines,
        overflow: widget.overflow,
        softWrap: widget.softWrap,
      );
    }

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final highlightColor = isDark
        ? Colors.orange.shade400
        : Colors.orange.shade800;
    final highlightStyle = (widget.style ?? const TextStyle()).copyWith(
      color: highlightColor,
      fontWeight: FontWeight.w700,
      backgroundColor: Colors.orange.withValues(alpha: 0.18),
    );

    if (highlightWhole) {
      return Text(
        widget.text,
        style: highlightStyle,
        maxLines: widget.maxLines,
        overflow: widget.overflow,
        softWrap: widget.softWrap,
      );
    }

    final spans = <InlineSpan>[];
    var runStart = 0;
    var runHighlighted = indices.contains(0);
    for (var i = 1; i < widget.text.length; i++) {
      final isHighlighted = indices.contains(i);
      if (isHighlighted != runHighlighted) {
        spans.add(
          TextSpan(
            text: widget.text.substring(runStart, i),
            style: runHighlighted ? highlightStyle : null,
          ),
        );
        runStart = i;
        runHighlighted = isHighlighted;
      }
    }
    spans.add(
      TextSpan(
        text: widget.text.substring(runStart),
        style: runHighlighted ? highlightStyle : null,
      ),
    );

    return Text.rich(
      TextSpan(style: widget.style, children: spans),
      maxLines: widget.maxLines,
      overflow: widget.overflow ?? TextOverflow.clip,
      softWrap: widget.softWrap,
    );
  }
}

final List<SettingsSearchEntry> kSettingsSearchEntries = [
  // 0: Explore
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Display mode of comic tile",
    keywords: ["tile", "brief", "detailed", "封面", "卡片", "漫画显示模式"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Size of comic tile",
    keywords: ["tile", "grid", "size", "封面大小", "网格"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Explore Pages",
    keywords: ["explore", "发现页", "探索页"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Category Pages",
    keywords: ["category", "分类页"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Network Favorite Pages",
    keywords: ["network", "favorite", "网络收藏"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Search Sources",
    keywords: ["search", "source", "搜索源"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Choose sources for aggregated search",
    keywords: ["aggregated", "search", "聚合搜索"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Show favorite status on comic tile",
    keywords: ["favorite", "badge", "收藏标记"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Show history on comic tile",
    keywords: ["history", "badge", "历史记录标记"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Reverse default chapter order",
    keywords: ["chapter", "order", "reverse", "章节顺序", "倒序"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Keyword blocking",
    keywords: ["block", "filter", "关键词屏蔽", "黑名单"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Comment keyword blocking",
    keywords: ["comment", "block", "评论屏蔽"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Default Search Target",
    keywords: ["search", "default", "默认搜索源"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Auto Language Filters",
    keywords: ["language", "filter", "语言筛选"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Initial Page",
    keywords: ["home", "startup", "初始页面", "启动页"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 0,
    categoryKey: "Explore",
    titleKey: "Display mode of comic list",
    keywords: ["paging", "continuous", "列表模式", "分页"],
  ),

  // 1: Reading
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Enable device specific settings",
    keywords: ["device", "specific", "reader", "设备独立设置", "设备特定阅读设置"],
  ),
  SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Reader screen orientation behavior",
    keywords: ["orientation", "portrait", "landscape", "屏幕方向", "横屏", "竖屏"],
    isVisible: () => App.isAndroid,
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Tap to turn Pages",
    keywords: ["tap", "turn", "翻页", "点击翻页"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Reader background",
    keywords: ["background", "color", "阅读背景"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Page margin",
    keywords: ["margin", "边距", "页边距"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Page margin size",
    keywords: ["margin", "size", "边距大小"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Night mode",
    keywords: ["night", "dark", "夜间模式", "护眼"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Night mode intensity",
    keywords: ["night", "brightness", "夜间模式强度", "亮度"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Reverse tap to turn Pages",
    keywords: ["reverse", "tap", "翻页", "反向点击翻页"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Page animation",
    keywords: ["animation", "翻页动画"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Flash white screen on page turn",
    subtitleKey: "Useful for reducing ghosting on e-ink screens.",
    keywords: ["e-ink", "eink", "ghosting", "墨水屏", "闪白"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Sync white flash setting with WebDAV",
    keywords: ["webdav", "e-ink", "同步"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Reading mode",
    keywords: ["gallery", "continuous", "vertical", "阅读模式", "条漫", "翻页"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Two-page spread",
    keywords: ["spread", "double", "双页"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Auto page turning interval",
    keywords: ["auto", "interval", "自动翻页"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "The number of pic in screen for landscape (Only Gallery Mode)",
    keywords: ["landscape", "gallery", "横屏", "同屏图片数"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "The number of pic in screen for portrait (Only Gallery Mode)",
    keywords: ["portrait", "gallery", "竖屏", "同屏图片数"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Show single image on first page",
    keywords: ["cover", "first page", "首页单图"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Mouse scroll speed",
    keywords: ["mouse", "wheel", "scroll", "鼠标滚轮"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Double tap to zoom",
    keywords: ["zoom", "double tap", "双击缩放"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Long press to zoom",
    keywords: ["zoom", "long press", "长按缩放"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Long press zoom position",
    keywords: ["zoom", "position", "长按缩放位置"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Waterfall reading (across chapters)",
    keywords: ["waterfall", "chapter", "瀑布流", "跨章节"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Limit image width",
    subtitleKey: "When using Continuous(Top to Bottom) mode",
    keywords: ["width", "limit", "限制图片宽度"],
  ),
  SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Turn page by volume keys",
    keywords: ["volume", "keys", "音量键翻页", "翻页"],
    isVisible: () => App.isAndroid,
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Display time & battery info in reader",
    keywords: ["time", "battery", "时间", "电量"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Show system status bar",
    keywords: ["status bar", "状态栏"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Quick collect image",
    keywords: ["image", "favorite", "快捷收藏图片"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Custom Image Processing",
    keywords: ["image", "js", "filter", "自定义图像处理"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Number of images preloaded",
    keywords: ["preload", "cache", "预加载"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Show Page Number",
    keywords: ["page number", "页码"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Remove from Read Later when complete",
    keywords: ["read later", "稍后再看"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Show Chapter Comments",
    keywords: ["comments", "吐槽", "章节评论"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Hide Duplicate Chapters",
    keywords: ["duplicate", "chapters", "重复章节"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 1,
    categoryKey: "Reading",
    titleKey: "Show Comments at Chapter End",
    keywords: ["comments", "chapter", "章末评论"],
  ),

  // 2: Appearance
  const SettingsSearchEntry(
    categoryIndex: 2,
    categoryKey: "Appearance",
    titleKey: "Customize home",
    keywords: ["home", "layout", "首页布局", "自定义首页"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 2,
    categoryKey: "Appearance",
    titleKey: "Theme Mode",
    keywords: ["theme", "dark", "light", "主题", "深色模式", "暗黑"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 2,
    categoryKey: "Appearance",
    titleKey: "Theme Color",
    keywords: ["theme", "color", "主题色", "配色"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 2,
    categoryKey: "Appearance",
    titleKey: "Custom theme color",
    keywords: ["theme", "hex", "rgb", "自定义主题色", "颜色"],
  ),

  // 3: Local Favorites
  const SettingsSearchEntry(
    categoryIndex: 3,
    categoryKey: "Local Favorites",
    titleKey: "Show local favorites before network favorites",
    keywords: ["favorites", "local", "本地收藏优先"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 3,
    categoryKey: "Local Favorites",
    titleKey: "Auto close favorite panel after operation",
    keywords: ["favorite", "panel", "自动关闭收藏面板"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 3,
    categoryKey: "Local Favorites",
    titleKey: "Tap favorite folder name",
    keywords: ["folder", "title", "收藏夹标题"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 3,
    categoryKey: "Local Favorites",
    titleKey: "Add new favorite to",
    keywords: ["favorite", "order", "新收藏位置"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 3,
    categoryKey: "Local Favorites",
    titleKey: "Move favorite after reading",
    keywords: ["favorite", "read", "阅读后移动收藏"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 3,
    categoryKey: "Local Favorites",
    titleKey: "Favorite button action",
    keywords: ["favorite", "button", "收藏按钮行为"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 3,
    categoryKey: "Local Favorites",
    titleKey: "Default favorite folder",
    keywords: ["default", "folder", "默认收藏夹"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 3,
    categoryKey: "Local Favorites",
    titleKey: "Follow updates folder",
    keywords: ["follow", "updates", "追更收藏夹"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 3,
    categoryKey: "Local Favorites",
    titleKey: "Latest chapter NEW! badge",
    keywords: ["new", "badge", "更新标记"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 3,
    categoryKey: "Local Favorites",
    titleKey: "Click favorite",
    keywords: ["click", "read", "点击收藏"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 3,
    categoryKey: "Local Favorites",
    titleKey: "Delete all unavailable local favorite items",
    keywords: ["delete", "invalid", "unavailable", "清理失效收藏"],
  ),

  // 4: APP
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Floating task button",
    subtitleKey: "Hiding the button does not stop background tasks.",
    keywords: ["task", "floating", "后台任务悬浮球"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Background tasks",
    keywords: ["tasks", "queue", "后台任务"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Storage Path for local comics",
    keywords: ["storage", "path", "saf", "存储路径", "本地漫画路径"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Set New Storage Path",
    keywords: ["storage", "path", "saf", "sd", "设置存储路径", "外置目录"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Restore default storage path",
    keywords: ["storage", "restore", "恢复默认存储路径"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Clean abandoned downloads",
    keywords: ["clean", "download", "清理废弃下载"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Refresh local library",
    keywords: ["refresh", "local", "library", "刷新本地书库"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Cache Size",
    keywords: ["cache", "size", "缓存大小"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Keep unused cache",
    keywords: ["cache", "retention", "clean", "缓存保留", "缓存清理"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Clear Cache",
    keywords: ["cache", "clear", "清理缓存", "清除缓存"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Cache Limit",
    keywords: ["cache", "limit", "mb", "缓存上限"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Export App Data",
    keywords: ["export", "backup", "导出数据", "备份"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Import App Data",
    keywords: ["import", "restore", "导入数据", "恢复"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Data Sync",
    keywords: ["webdav", "sync", "cloud", "数据同步", "云同步"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Auto Sync Data",
    keywords: ["webdav", "auto", "sync", "自动同步数据", "云同步"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Reading statistics",
    keywords: ["statistics", "stats", "阅读统计"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "WebDAV config QR code",
    subtitleKey: "Quickly migrate WebDAV settings to another device.",
    keywords: ["webdav", "qr", "migrate", "二维码"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Scan WebDAV config QR code",
    keywords: ["webdav", "qr", "scan", "扫描二维码"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Language",
    keywords: ["locale", "chinese", "english", "语言"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Convert Traditional Chinese to Simplified",
    keywords: ["opencc", "chinese", "繁转简", "简繁转换"],
  ),
  SettingsSearchEntry(
    categoryIndex: 4,
    categoryKey: "APP",
    titleKey: "Authorization Required",
    keywords: ["auth", "lock", "biometric", "fingerprint", "应用锁", "身份验证"],
    isVisible: () => !App.isLinux,
  ),

  // 5: Network
  const SettingsSearchEntry(
    categoryIndex: 5,
    categoryKey: "Network",
    titleKey: "Proxy",
    keywords: ["proxy", "socks", "http", "代理"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 5,
    categoryKey: "Network",
    titleKey: "DNS Overrides",
    keywords: ["dns", "sni", "hosts", "覆写", "域名解析"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 5,
    categoryKey: "Network",
    titleKey: "Download Concurrency (Network)",
    keywords: ["download", "concurrency", "threads", "下载并发"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 5,
    categoryKey: "Network",
    titleKey: "Concurrent Images per Comic",
    keywords: ["download", "threads", "concurrency", "单本图片并发", "并发数"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 5,
    categoryKey: "Network",
    titleKey: "Max Concurrent Comics",
    keywords: ["download", "concurrency", "comics", "最大同时下载漫画数", "并发数"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 5,
    categoryKey: "Network",
    titleKey: "Chapter Prefetch Window",
    keywords: ["prefetch", "chapter", "download", "章节预取"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 5,
    categoryKey: "Network",
    titleKey: "Auto resume downloads on startup",
    keywords: ["resume", "download", "startup", "启动自动恢复下载"],
  ),
  SettingsSearchEntry(
    categoryIndex: 5,
    categoryKey: "Network",
    titleKey: "External Storage (SAF) Writing",
    keywords: ["saf", "external", "storage", "外置目录", "写入"],
    isVisible: () => App.isAndroid,
  ),
  SettingsSearchEntry(
    categoryIndex: 5,
    categoryKey: "Network",
    titleKey: "External Storage (SAF) Download Mode",
    keywords: ["saf", "download mode", "direct", "staging", "外置模式", "下载模式", "缓存搬运"],
    isVisible: () => App.isAndroid,
  ),
  SettingsSearchEntry(
    categoryIndex: 5,
    categoryKey: "Network",
    titleKey: "SAF Direct Write Concurrency",
    keywords: ["saf", "direct", "write", "concurrency", "直接写入并发", "并发数"],
    isVisible: () => App.isAndroid,
  ),
  SettingsSearchEntry(
    categoryIndex: 5,
    categoryKey: "Network",
    titleKey: "SAF Batch Copy Workers",
    keywords: ["saf", "batch", "copy", "staging", "批量搬运并发", "并发数"],
    isVisible: () => App.isAndroid,
  ),

  // 6: About
  const SettingsSearchEntry(
    categoryIndex: 6,
    categoryKey: "About",
    titleKey: "Check for updates",
    keywords: ["update", "version", "release", "检查更新", "版本"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 6,
    categoryKey: "About",
    titleKey: "Check for updates on startup",
    keywords: ["update", "startup", "启动检查更新"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 6,
    categoryKey: "About",
    titleKey: "Project notice",
    keywords: ["notice", "项目说明"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 6,
    categoryKey: "About",
    titleKey: "GitHub",
    keywords: ["github", "repo", "source", "开源"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 6,
    categoryKey: "About",
    titleKey: "Venera Prime Telegram group",
    keywords: ["telegram", "group", "tg", "群组"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 6,
    categoryKey: "About",
    titleKey: "Upstream project Telegram group",
    keywords: ["telegram", "upstream", "上游"],
  ),

  // 7: Debug
  const SettingsSearchEntry(
    categoryIndex: 7,
    categoryKey: "Debug",
    titleKey: "Record Network success logs",
    subtitleKey:
        "Log HTTP requests and <400 responses (1 MB cap). Errors are always logged to errors.txt (4 MB cap).",
    keywords: ["log", "network", "http", "网络日志"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 7,
    categoryKey: "Debug",
    titleKey: "Reload Configs",
    keywords: ["reload", "source", "comic source", "重载漫画源"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 7,
    categoryKey: "Debug",
    titleKey: "Open Log",
    keywords: ["log", "errors", "查看日志"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 7,
    categoryKey: "Debug",
    titleKey: "Ignore Certificate Errors",
    keywords: ["ssl", "tls", "certificate", "https", "证书错误"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 7,
    categoryKey: "Debug",
    titleKey: "JS Evaluator",
    keywords: ["js", "javascript", "eval", "脚本"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 7,
    categoryKey: "Debug",
    titleKey: "Runtime & Storage Status",
    keywords: ["status", "storage", "runtime", "运行状态"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 7,
    categoryKey: "Debug",
    titleKey: "Download & SAF Performance",
    keywords: ["download", "saf", "performance", "speed", "下载性能"],
  ),
  const SettingsSearchEntry(
    categoryIndex: 7,
    categoryKey: "Debug",
    titleKey: "Clean staging cache",
    keywords: ["saf", "staging", "cache", "clean", "清理暂存缓存", "缓存清理"],
  ),
];

SettingsSearchResult? matchSettingsEntry(
  SettingsSearchEntry entry,
  String query,
) {
  final trimmed = query.trim();
  if (trimmed.isEmpty) return null;

  final titleText = entry.titleKey.tl;
  final subtitleText = entry.subtitleKey?.tl;
  final categoryText = entry.categoryKey.tl;

  final titleMatch = fuzzyMatchText(titleText, trimmed);
  final rawTitleMatch = entry.titleKey != titleText
      ? fuzzyMatchText(entry.titleKey, trimmed)
      : null;
  final subtitleMatch = subtitleText != null
      ? fuzzyMatchText(subtitleText, trimmed)
      : null;
  final rawSubtitleMatch =
      entry.subtitleKey != null && entry.subtitleKey != subtitleText
      ? fuzzyMatchText(entry.subtitleKey!, trimmed)
      : null;
  final categoryMatch = fuzzyMatchText(categoryText, trimmed);
  final rawCategoryMatch = entry.categoryKey != categoryText
      ? fuzzyMatchText(entry.categoryKey, trimmed)
      : null;

  var bestKeywordScore = 0;
  String? bestAliasText;
  Set<int> bestAliasIndices = const <int>{};
  void considerAlias(String candidate, FuzzyMatchResult? match, int weight) {
    if (match == null) return;
    final weighted = match.score * weight;
    if (weighted > bestKeywordScore) {
      bestKeywordScore = weighted;
      bestAliasText = candidate;
      bestAliasIndices = match.matchedIndices;
    }
  }

  considerAlias(entry.titleKey, rawTitleMatch, 2);
  if (entry.subtitleKey != null) {
    considerAlias(entry.subtitleKey!, rawSubtitleMatch, 1);
  }
  for (final kw in entry.keywords) {
    considerAlias(kw, fuzzyMatchText(kw, trimmed), 2);
  }

  var bestScore = 0;
  if (titleMatch != null) {
    bestScore = math.max(bestScore, titleMatch.score * 3);
  }
  if (rawTitleMatch != null) {
    bestScore = math.max(bestScore, rawTitleMatch.score * 2 + 200);
  }
  if (subtitleMatch != null) {
    bestScore = math.max(bestScore, subtitleMatch.score * 2);
  }
  if (rawSubtitleMatch != null) {
    bestScore = math.max(bestScore, rawSubtitleMatch.score + 200);
  }
  if (bestKeywordScore > 0) {
    bestScore = math.max(bestScore, bestKeywordScore + 100);
  }
  if (categoryMatch != null) {
    bestScore = math.max(bestScore, categoryMatch.score);
  }
  if (rawCategoryMatch != null) {
    bestScore = math.max(bestScore, rawCategoryMatch.score);
  }

  final titleIndices = <int>{...?titleMatch?.matchedIndices};
  final subtitleIndices = <int>{...?subtitleMatch?.matchedIndices};
  final categoryIndices = <int>{...?categoryMatch?.matchedIndices};

  // Cross-field multi-token support (e.g. "网络 saf" or "缓存 清理").
  if (bestScore == 0) {
    final tokens = _splitTokens(trimmed.toLowerCase());
    if (tokens.length > 1) {
      final candidateFields = <String>[
        titleText.toLowerCase(),
        entry.titleKey.toLowerCase(),
        if (subtitleText != null) subtitleText.toLowerCase(),
        if (entry.subtitleKey != null) entry.subtitleKey!.toLowerCase(),
        categoryText.toLowerCase(),
        entry.categoryKey.toLowerCase(),
        for (final kw in entry.keywords) kw.toLowerCase(),
      ];
      var crossScore = 0;
      var allTokensMatched = true;
      for (final token in tokens) {
        var tokenBest = 0;
        final titleTok = _matchSingleToken(titleText.toLowerCase(), token);
        if (titleTok != null) {
          titleIndices.addAll(titleTok.matchedIndices);
          tokenBest = math.max(tokenBest, titleTok.score * 2);
        }
        if (subtitleText != null) {
          final subTok = _matchSingleToken(subtitleText.toLowerCase(), token);
          if (subTok != null) {
            subtitleIndices.addAll(subTok.matchedIndices);
            tokenBest = math.max(tokenBest, subTok.score);
          }
        }
        final catTok = _matchSingleToken(categoryText.toLowerCase(), token);
        if (catTok != null) {
          categoryIndices.addAll(catTok.matchedIndices);
          tokenBest = math.max(tokenBest, catTok.score);
        }
        for (final field in candidateFields) {
          final m = _matchSingleToken(field, token);
          if (m != null && m.score > tokenBest) {
            tokenBest = m.score;
          }
        }
        if (tokenBest == 0) {
          allTokensMatched = false;
          break;
        }
        crossScore += tokenBest;
      }
      if (allTokensMatched) {
        bestScore = crossScore;
        if (titleIndices.isEmpty && subtitleIndices.isEmpty) {
          for (final candidate in [
            entry.titleKey,
            if (entry.subtitleKey != null) entry.subtitleKey!,
            ...entry.keywords,
          ]) {
            final indices = _matchTokensInText(candidate.toLowerCase(), tokens);
            if (indices.isNotEmpty) {
              bestAliasText = candidate;
              bestAliasIndices = indices;
              break;
            }
          }
        }
      }
    }
  }

  if (bestScore <= 0) return null;

  final showAlias = titleIndices.isEmpty && subtitleIndices.isEmpty;
  return SettingsSearchResult(
    entry: entry,
    score: bestScore,
    titleMatches: titleIndices,
    subtitleMatches: subtitleIndices,
    categoryMatches: categoryIndices,
    matchedAlias: showAlias ? bestAliasText : null,
    aliasMatches: showAlias ? bestAliasIndices : const <int>{},
  );
}

List<SettingsSearchResult> searchSettingsEntries(
  String query, {
  bool includeHidden = false,
}) {
  final trimmed = query.trim();
  if (trimmed.isEmpty) return const [];
  final results = <SettingsSearchResult>[];
  for (final entry in kSettingsSearchEntries) {
    if (!includeHidden && !entry.visible) continue;
    final matched = matchSettingsEntry(entry, trimmed);
    if (matched != null) {
      results.add(matched);
    }
  }
  results.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) return byScore;
    return a.entry.categoryIndex.compareTo(b.entry.categoryIndex);
  });
  return results;
}

/// Maps each category index to localized titles that matched via English key
/// or keyword alias (without direct character matches in the localized title).
Map<int, Set<String>> collectAliasMatchedTitles(
  List<SettingsSearchResult> results,
) {
  final map = <int, Set<String>>{};
  for (final result in results) {
    if (!result.isAliasOnlyMatch) {
      continue;
    }
    map
        .putIfAbsent(result.entry.categoryIndex, () => <String>{})
        .add(result.entry.titleKey.tl);
  }
  return map;
}
