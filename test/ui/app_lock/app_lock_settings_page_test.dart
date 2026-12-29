import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/ui/app_lock/widgets/app_lock_settings_page.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    SharedPreferences.setMockInitialValues({'language': 'en'});
    await UserStorage.initL10n();
    const channel = MethodChannel('plugins.flutter.io/local_auth');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (_) async => <String>[]);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  });

  testWidgets('app lock settings shows the enable switch on a rounded card',
      (tester) async {
    await tester.pumpWidget(const MaterialApp(home: AppLockSettingsPage()));
    await tester.pumpAndSettle();

    expect(find.byType(AppLockSettingsPage), findsOneWidget);
    expect(find.text(UserStorage.l10n.enableAppLock), findsOneWidget);
    expect(find.byType(SwitchListTile), findsOneWidget);

    final material = tester.widget<Material>(
      find
          .ancestor(
            of: find.byType(SwitchListTile),
            matching: find.byType(Material),
          )
          .first,
    );
    expect(material.color, Colors.white);
    expect(material.borderRadius, BorderRadius.circular(16));
  });
}
