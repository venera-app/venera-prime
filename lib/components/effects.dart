part of 'components.dart';

class BlurEffect extends StatelessWidget {
  final Widget child;

  final double blur;

  final BorderRadius? borderRadius;

  const BlurEffect({
    required this.child,
    this.borderRadius,
    this.blur = 15,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final hasRadius =
        borderRadius != null && borderRadius != BorderRadius.zero;
    return ClipRRect(
      borderRadius: borderRadius ?? BorderRadius.zero,
      clipBehavior: hasRadius ? Clip.antiAlias : Clip.hardEdge,
      child: Stack(
        fit: StackFit.passthrough,
        children: [
          blur > 0
              ? Positioned.fill(
                  child: BackdropFilter(
                    filter: ui.ImageFilter.blur(
                      sigmaX: blur,
                      sigmaY: blur,
                      tileMode: TileMode.mirror,
                    ),
                    child: const SizedBox.expand(),
                  ),
                )
              : const SizedBox.shrink(),
          child,
        ],
      ),
    );
  }
}
