import "package:ente_components/ente_components.dart";
import "package:material_ui/material_ui.dart";

// greenDarker has the same value in both themes and is too dim for text on the
// dark one.
Color photobookAccentText(BuildContext context) {
  final colors = context.componentColors;
  return Theme.of(context).brightness == Brightness.dark
      ? colors.green
      : colors.greenDarker;
}
