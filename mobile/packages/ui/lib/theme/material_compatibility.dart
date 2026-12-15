import 'package:material_ui/material_ui.dart';

Widget buildWithLegacyMaterial(BuildContext context, Widget? child) {
  // ignore: deprecated_member_use
  return MaterialUiCompatibilityBridge(
    child: IconTheme(data: Theme.of(context).iconTheme, child: child!),
  );
}

WidgetBuilder materialSheetBuilder(
  BuildContext context,
  WidgetBuilder builder,
) {
  final theme = Theme.of(context);
  return (_) => Theme(
    data: theme,
    child: Material(
      type: MaterialType.transparency,
      child: Builder(builder: builder),
    ),
  );
}
