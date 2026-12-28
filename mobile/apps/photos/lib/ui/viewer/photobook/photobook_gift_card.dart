import "package:ente_components/ente_components.dart";
import "package:ente_components/hugeicons.dart";
import "package:material_ui/material_ui.dart";
import "package:photos/ui/viewer/photobook/photobook_accent.dart";
import "package:photos/ui/viewer/photobook/photobook_cover.dart";
import "package:photos/ui/viewer/photobook/photobook_models.dart";

const _borderRadius = BorderRadius.all(Radius.circular(Radii.sheet));

class PhotobookGiftCard extends StatelessWidget {
  const PhotobookGiftCard({
    super.key,
    required this.label,
    required this.gift,
    required this.onTap,
  });

  final String label;
  final Photobook gift;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final colors = context.componentColors;
    final accent = photobookAccentText(context);

    return MergeSemantics(
      child: Semantics(
        button: true,
        child: Material(
          color: colors.fillLight,
          borderRadius: _borderRadius,
          child: InkWell(
            onTap: onTap,
            borderRadius: _borderRadius,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(14, 14, Spacing.md, 14),
              child: Row(
                spacing: Spacing.lg,
                children: [
                  SizedBox(width: 84, child: PhotobookCover(cover: gift.cover)),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 2,
                      children: [
                        Row(
                          spacing: 6,
                          children: [
                            HugeIcon(
                              icon: HugeIcons.strokeRoundedGift,
                              color: accent,
                              size: 14,
                              strokeWidth: 1.6,
                            ),
                            Flexible(
                              child: Text(
                                label,
                                style: TextStyles.mini.copyWith(color: accent),
                              ),
                            ),
                          ],
                        ),
                        Text(
                          gift.title,
                          style: TextStyles.large.copyWith(
                            color: colors.textBase,
                          ),
                        ),
                        Text(
                          gift.subtitle,
                          style: TextStyles.mini.copyWith(
                            color: colors.textLight,
                          ),
                        ),
                      ],
                    ),
                  ),
                  HugeIcon(
                    icon: HugeIcons.strokeRoundedArrowRight01,
                    color: colors.textLight,
                    size: 20,
                    strokeWidth: 1.6,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
