import "dart:math" as math;

import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:ente_strings/ente_strings.dart";
import "package:material_ui/material_ui.dart";

Future<T?> showEditorSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
}) {
  final orientation = MediaQuery.orientationOf(context);
  Widget content(BuildContext context) {
    if (MediaQuery.orientationOf(context) == orientation) {
      return builder(context);
    }
    final route = ModalRoute.of(context)!;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (route.isActive) route.navigator!.removeRoute(route);
    });
    return const SizedBox.shrink();
  }

  if (orientation == Orientation.portrait) {
    return showBottomSheetComponent<T>(context: context, builder: content);
  }
  return showGeneralDialog<T>(
    context: context,
    useRootNavigator: false,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: context.componentColors.specialScrim.withValues(alpha: .55),
    transitionDuration: MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 220),
    transitionBuilder: (_, animation, _, child) => SlideTransition(
      position: animation
          .drive(CurveTween(curve: Curves.easeOutCubic))
          .drive(Tween(begin: const Offset(1, 0), end: Offset.zero)),
      child: child,
    ),
    pageBuilder: (context, _, _) => Align(
      alignment: Alignment.centerRight,
      child: SizedBox(
        width: math.min(420, MediaQuery.sizeOf(context).width * .55),
        height: double.infinity,
        child: content(context),
      ),
    ),
  );
}

class EditorSheet extends StatelessWidget {
  const EditorSheet({
    required this.title,
    required this.content,
    this.subtitle,
    this.listHeight,
    this.footer,
    super.key,
  });

  final String title;
  final String? subtitle;
  final Widget content;
  final double? listHeight;
  final Widget? footer;

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.orientationOf(context) == Orientation.landscape;
    const radius = Radius.circular(Radii.bottomSheet);
    return Material(
      color: context.componentColors.backgroundBase,
      borderRadius: wide
          ? const BorderRadius.horizontal(left: radius)
          : const BorderRadius.vertical(top: radius),
      clipBehavior: Clip.antiAlias,
      child: SafeArea(
        left: !wide,
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: Spacing.lg,
            vertical: wide ? Spacing.sm : Spacing.lg,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyles.h2.copyWith(
                            color: context.componentColors.textBase,
                          ),
                        ),
                        if (subtitle case final text?)
                          Text(
                            text,
                            style: TextStyles.mini.copyWith(
                              color: context.componentColors.textLight,
                            ),
                          ),
                      ],
                    ),
                  ),
                  IconButtonComponent(
                    tooltip: context.strings.close,
                    icon: const HugeIcon(icon: HugeIcons.strokeRoundedCancel01),
                    variant: IconButtonComponentVariant.circular,
                    size: 44,
                    shouldSurfaceExecutionStates: false,
                    onTap: () => Navigator.pop(context),
                  ),
                ],
              ),
              SizedBox(height: wide ? Spacing.sm : Spacing.lg),
              Flexible(
                fit: footer == null ? FlexFit.loose : FlexFit.tight,
                child: listHeight == null
                    ? SingleChildScrollView(child: content)
                    : SizedBox(
                        height: wide
                            ? double.infinity
                            : MediaQuery.sizeOf(context).height * listHeight!,
                        child: content,
                      ),
              ),
              if (footer != null) ...[
                const SizedBox(height: Spacing.sm),
                footer!,
              ],
            ],
          ),
        ),
      ),
    );
  }
}
