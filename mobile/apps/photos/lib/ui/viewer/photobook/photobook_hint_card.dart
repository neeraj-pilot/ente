import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:flutter/widgets.dart";

class PhotobookHintCard extends StatelessWidget {
  const PhotobookHintCard({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
  });

  final List<List<dynamic>> icon;
  final String title;
  final String message;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;

    return Container(
      padding: const EdgeInsets.all(Spacing.lg),
      decoration: BoxDecoration(
        color: colors.fillLight,
        borderRadius: Radii.buttonBorder,
      ),
      child: Row(
        spacing: Spacing.md,
        children: [
          Container(
            width: 40,
            height: 40,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: colors.backgroundBase,
              borderRadius: BorderRadius.circular(Radii.md),
            ),
            child: HugeIcon(
              icon: icon,
              color: colors.textLight,
              size: 20,
              strokeWidth: 1.6,
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Text(
                  title,
                  style: TextStyles.bodyBold.copyWith(color: colors.textBase),
                ),
                Text(
                  message,
                  style: TextStyles.mini.copyWith(color: colors.textLight),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
