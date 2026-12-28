part of "components.dart";

void showMenuX(BuildContext context, Offset location, List<MenuEntry> entries) {
  Navigator.of(context, rootNavigator: true).push(_MenuRoute(entries, location));
}

class _MenuRoute<T> extends PopupRoute<T> {
  final List<MenuEntry> entries;

  final Offset location;

  _MenuRoute(this.entries, this.location);

  @override
  Color? get barrierColor => Colors.transparent;

  @override
  bool get barrierDismissible => true;

  @override
  String? get barrierLabel => "menu";

  double get entryHeight => App.isMobile ? 42 : 36;

  @override
  Widget buildPage(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation) {
    return _MenuPanel(
      initialEntries: entries,
      location: location,
      entryHeight: entryHeight,
    );
  }

  @override
  Duration get transitionDuration => const Duration(milliseconds: 200);

  @override
  Widget buildTransitions(BuildContext context, Animation<double> animation,
      Animation<double> secondaryAnimation, Widget child) {
    return FadeTransition(
      opacity: animation.drive(Tween<double>(begin: 0, end: 1)
          .chain(CurveTween(curve: Curves.ease))),
      child: child,
    );
  }
}

class _MenuPanel extends StatefulWidget {
  const _MenuPanel({
    required this.initialEntries,
    required this.location,
    required this.entryHeight,
  });

  final List<MenuEntry> initialEntries;
  final Offset location;
  final double entryHeight;

  @override
  State<_MenuPanel> createState() => _MenuPanelState();
}

class _MenuPanelState extends State<_MenuPanel> {
  final _history = <List<MenuEntry>>[];
  late List<MenuEntry> _currentEntries;

  @override
  void initState() {
    super.initState();
    _currentEntries = widget.initialEntries;
  }

  @override
  Widget build(BuildContext context) {
    final width = _currentEntries.first.icon == null ? 216.0 : 242.0;
    final size = MediaQuery.of(context).size;
    var left = widget.location.dx;
    if (left < 10) {
      left = 10;
    }
    if (left + width > size.width - 10) {
      left = size.width - width - 10;
    }
    var top = widget.location.dy;
    final height = 16 + widget.entryHeight * _currentEntries.length;
    if (top + height > size.height - 15) {
      top = size.height - height - 15;
    }
    return PopScope(
      canPop: _history.isEmpty,
      onPopInvokedWithResult: (didPop, result) {
        if (didPop || _history.isEmpty) return;
        setState(() {
          _currentEntries = _history.removeLast();
        });
      },
      child: Stack(
        children: [
          Positioned(
            left: left,
            top: top,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(4),
                border: context.brightness == Brightness.dark
                    ? Border.all(color: context.colorScheme.outlineVariant)
                    : null,
                boxShadow: [
                  BoxShadow(
                    color: context.colorScheme.shadow.toOpacity(0.2),
                    blurRadius: 8,
                    blurStyle: BlurStyle.outer,
                  ),
                ],
              ),
              child: BlurEffect(
                borderRadius: BorderRadius.circular(4),
                child: Material(
                  color: context.colorScheme.surface.toOpacity(0.92),
                  borderRadius: BorderRadius.circular(4),
                  child: Container(
                    width: width,
                    padding: const EdgeInsets.symmetric(
                      vertical: 12,
                      horizontal: 6,
                    ),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: _currentEntries
                          .map((e) => buildEntry(e, context))
                          .toList(),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget buildEntry(MenuEntry entry, BuildContext context) {
    final hasSubEntries = entry.subEntries?.isNotEmpty ?? false;
    return InkWell(
      key: entry.key,
      borderRadius: BorderRadius.circular(4),
      onTap: () {
        if (hasSubEntries) {
          setState(() {
            _history.add(_currentEntries);
            _currentEntries = entry.subEntries!;
          });
          return;
        }
        Navigator.of(context).pop();
        entry.onClick?.call();
      },
      child: SizedBox(
        height: widget.entryHeight,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              if (entry.icon != null) ...[
                Icon(
                  entry.icon,
                  size: 18,
                  color: entry.color,
                ),
                const SizedBox(width: 12),
              ],
              Expanded(
                child: Tooltip(
                  message: entry.text,
                  child: Text(
                    entry.text,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: entry.color),
                  ),
                ),
              ),
              if (hasSubEntries) ...[
                const SizedBox(width: 8),
                Icon(
                  Icons.chevron_right,
                  size: 18,
                  color: entry.color ?? context.colorScheme.onSurfaceVariant,
                ),
              ] else if (entry.checked) ...[
                const SizedBox(width: 8),
                Icon(
                  Icons.check,
                  size: 18,
                  color: context.colorScheme.primary,
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class MenuEntry {
  final Key? key;
  final String text;
  final IconData? icon;
  final Color? color;
  final bool checked;
  final void Function()? onClick;
  final List<MenuEntry>? subEntries;

  MenuEntry({
    this.key,
    required this.text,
    this.icon,
    this.color,
    this.checked = false,
    this.onClick,
    this.subEntries,
  }) : assert(
         onClick != null || (subEntries?.isNotEmpty ?? false),
         'MenuEntry requires onClick or non-empty subEntries',
       );
}
