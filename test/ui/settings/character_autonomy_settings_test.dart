// Older supported Flutter SDKs expose MaterialApp through this library.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/comment_settings_service.dart';
import 'package:memex/ui/settings/widgets/settings_page.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _SettingsRouter extends Fake implements MemexRouter {
  var settings = const CommentSettings();
  @override
  Future<CommentSettings> getCommentSettings() async => settings;

  @override
  Future<void> saveCommentSettings(CommentSettings settings) async {
    this.settings = settings;
  }
}

void main() {
  testWidgets('autonomy and automatic comments can be toggled independently',
      (tester) async {
    SharedPreferences.setMockInitialValues({'language': 'en'});
    await UserStorage.initL10n();
    final router = _SettingsRouter();
    await tester.pumpWidget(MaterialApp(home: SettingsPage(router: router)));
    await tester.pumpAndSettle();
    final autonomy = find.text(UserStorage.l10n.enableCharacterAutonomyTitle);
    await tester.scrollUntilVisible(autonomy, 250);
    await tester.tap(autonomy);
    await tester.pumpAndSettle();
    expect(router.settings.enableCharacterAutonomy, isFalse);
    expect(router.settings.enableCharacterComment, isTrue);
    final comments = find.text(UserStorage.l10n.enableCharacterCommentTitle);
    await tester.scrollUntilVisible(comments, -180);
    await tester.tap(comments);
    await tester.pumpAndSettle();
    await tester.scrollUntilVisible(autonomy, 180);
    await tester.tap(autonomy);
    await tester.pumpAndSettle();
    expect(router.settings.enableCharacterAutonomy, isTrue);
    expect(router.settings.enableCharacterComment, isFalse);
  });
}
