import "package:ente_components/ente_components.dart";
import "package:material_ui/material_ui.dart";

Color photobookAccentText(BuildContext context) {
  final colors = context.componentColors;
  return Theme.of(context).brightness == Brightness.dark
      ? colors.green
      : colors.greenDarker;
}
