import "package:dio/dio.dart";
import "package:ente_strings/ente_strings.dart";
import "package:flutter_test/flutter_test.dart";
import "package:material_ui/material_ui.dart";
import "package:package_info_plus/package_info_plus.dart";
import "package:photos/core/configuration.dart";
import "package:photos/ente_theme_data.dart";
import "package:photos/models/file/file.dart";
import "package:photos/models/selected_files.dart";
import "package:photos/service_locator.dart";
import "package:photos/ui/components/bottom_action_bar/action_bar_widget.dart";
import "package:shared_preferences/shared_preferences.dart";

void main() {
  late SharedPreferences preferences;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({Configuration.userIDKey: 1});
    preferences = await SharedPreferences.getInstance();
    ServiceLocator.instance.init(
      preferences,
      Dio(),
      Dio(),
      Dio(),
      PackageInfo(
        appName: "Photos",
        packageName: "photos",
        version: "1.0.0",
        buildNumber: "1",
      ),
    );
    try {
      await Configuration.instance.init(preferences);
    } catch (_) {}
    expect(flagService.internalUser, isTrue);
  });

  testWidgets("shows the owned count only to internal users", (tester) async {
    final own = _file(uploadedID: 1, ownerID: 1);
    final shared = _file(uploadedID: 2, ownerID: 2);
    final selectedFiles = SelectedFiles()..selectAll({own, shared});

    await tester.pumpWidget(_app(selectedFiles));
    expect(find.text("2 (i 1 yours)"), findsOneWidget);

    selectedFiles.unSelectAll({shared});
    await tester.pump();
    expect(find.text("1"), findsOneWidget);

    await preferences.setBool("ls.internal_user_disabled", true);
    selectedFiles.selectAll({shared});
    await tester.pump();
    expect(find.text("2"), findsOneWidget);
  });
}

Widget _app(SelectedFiles selectedFiles) => MaterialApp(
  theme: lightThemeData,
  localizationsDelegates: StringsLocalizations.localizationsDelegates,
  supportedLocales: StringsLocalizations.supportedLocales,
  home: Scaffold(
    body: ActionBarWidget(selectedFiles: selectedFiles, onCancel: () {}),
  ),
);

EnteFile _file({required int uploadedID, required int ownerID}) => EnteFile()
  ..generatedID = uploadedID
  ..uploadedFileID = uploadedID
  ..ownerID = ownerID
  ..collectionID = 100;
