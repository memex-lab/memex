import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Variable;
// Exercise the same Material widget types as production on Flutter 3.41 and 3.50.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/config/app_flavor.dart';
import 'package:memex/data/model/chat_events.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/data/services/character_history_acquaintance_service.dart';
import 'package:memex/data/services/character_initiative_service.dart';
import 'package:memex/data/services/character_service.dart';
import 'package:memex/data/services/character_workspace_service.dart';
import 'package:memex/data/services/local_asset_server.dart';
import 'package:memex/data/services/local_task_executor.dart';
import 'package:memex/data/services/task_handlers/character_history_acquaintance_handler.dart';
import 'package:memex/db/app_database.dart';
import 'package:memex/ui/settings/widgets/settings_page.dart';
import 'package:memex/utils/user_storage.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/workspace_test_paths.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'the settings switch gates the history visit through reopen and a queued run',
      (tester) async {
    late MemexRouter router;
    late File settingsFile;
    late AppDatabase db;
    const user = 'reader';
    await tester.binding.setSurfaceSize(const Size(800, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    // Widget tests freeze timers. Startup has to run on the real clock.
    await tester.runAsync(() async {
      AppFlavor.init('global');
      final root = await Directory.systemTemp.createTemp('memex-autonomy-e2e');
      final previous = PathProviderPlatform.instance;
      PathProviderPlatform.instance = WorkspaceTestPaths(root.path);
      addTearDown(() async {
        PathProviderPlatform.instance = previous;
        try {
          await root.delete(recursive: true);
        } on PathNotFoundException {
          if (await root.exists()) await root.delete(recursive: true);
        }
      });
      SharedPreferences.setMockInitialValues({'language': 'en'});
      await UserStorage.initL10n();
      await UserStorage.saveUser(user);
      await UserStorage.setWorkspaceStorageToCustom(user, root.path);
      settingsFile = File(
        '${root.path}/workspace/_$user/_UserSettings/comment_settings.yaml',
      );
      await settingsFile.parent.create(recursive: true);
      await settingsFile.writeAsString(
        'show_insight_text: true\n'
        'enable_character_comment: true\n'
        'enable_character_autonomy: false\n'
        'max_comment_characters: 1\n',
      );
      const cardId = '2026/05/18.md#ts_1';
      final fs = FileSystemService.detached(dataRoot: root.path);
      await fs.writeYamlFile(
        fs.getCardPath(user, cardId),
        const CardData(
          factId: cardId,
          timestamp: 0,
          status: 'completed',
          tags: [],
          uiConfigs: [],
          fact: 'Morning walk',
        ).toJson(),
      );

      final entered = Completer<void>();
      final release = Completer<void>();
      router = MemexRouter.forTesting(
        reconcilePendingReplies: ({required userId}) async {
          entered.complete();
          await release.future;
        },
      );
      addTearDown(() async {
        if (!release.isCompleted) release.complete();
        await LocalTaskExecutor.instance.stopAndWaitForActiveTasks();
        await router.changeLocalUser(null);
        await LocalAssetServer.stopServer();
      });
      await entered.future.timeout(const Duration(seconds: 10));
      release.complete();
      expect(
        await router
            .sendMessage('')
            .first
            .timeout(const Duration(seconds: 10)),
        isA<ChatErrorEvent>(),
      );
      // Keep the worker stopped so a queued visit cannot call a model.
      await LocalTaskExecutor.instance.stopAndWaitForActiveTasks();
      db = AppDatabase.instance;
    });
    Future<List<String>> companionTasks() async {
      final rows = await db.customSelect(
        'SELECT type FROM tasks WHERE type IN (?, ?) ORDER BY rowid',
        variables: [
          Variable.withString(CharacterHistoryAcquaintanceService.taskType),
          Variable.withString(CharacterInitiativeService.taskType),
        ],
      ).get();
      return rows.map((row) => row.read<String>('type')).toList();
    }

    final title = find.text(UserStorage.l10n.enableCharacterAutonomyTitle);
    Finder tile() => find.ancestor(
          of: title,
          matching: find.byType(SwitchListTile),
        );

    Future<void> openSettings() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(MaterialApp(home: SettingsPage(router: router)));
      await tester.pump();
      await tester.scrollUntilVisible(title, 300);
    }

    Future<void> waitForSwitch(bool value) async {
      final elapsed = Stopwatch()..start();
      while (elapsed.elapsed < const Duration(seconds: 15)) {
        final matches = tile().evaluate();
        if (matches.isNotEmpty) {
          final widget = tester.widget<SwitchListTile>(tile());
          if (widget.onChanged != null && widget.value == value) return;
        }
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      final widget = tester.widget<SwitchListTile>(tile());
      expect(widget.onChanged, isNotNull);
      expect(widget.value, value);
    }

    await openSettings();
    // The control defaults to on until the saved preference loads.
    await waitForSwitch(false);
    expect(
      await tester.runAsync(() => settingsFile.readAsString()),
      contains('enable_character_autonomy: false'),
    );
    expect(await tester.runAsync(companionTasks), isEmpty);

    await tester.tap(title);
    await waitForSwitch(true);
    expect(
      await tester.runAsync(() => settingsFile.readAsString()),
      contains('enable_character_autonomy: true'),
    );
    expect(await tester.runAsync(companionTasks), [
      CharacterHistoryAcquaintanceService.taskType,
      CharacterInitiativeService.taskType,
    ]);

    await tester.tap(title);
    await waitForSwitch(false);
    expect(
      await tester.runAsync(() => settingsFile.readAsString()),
      contains('enable_character_autonomy: false'),
    );
    expect(await tester.runAsync(companionTasks), [
      CharacterHistoryAcquaintanceService.taskType,
      CharacterInitiativeService.taskType,
    ]);

    await openSettings();
    await waitForSwitch(false);

    final characterId = await tester.runAsync(() async {
      final queued = await db.customSelect(
        'SELECT payload FROM tasks WHERE type = ?',
        variables: [
          Variable.withString(CharacterHistoryAcquaintanceService.taskType),
        ],
      ).getSingle();
      final id = (jsonDecode(queued.read<String>('payload'))
          as Map)['character_id'] as String;
      final character = await CharacterService.instance.getCharacter(user, id);
      expect(character?.enabled, isTrue);
      await handleCharacterHistoryAcquaintanceImpl(
        user,
        {'character_id': id},
        TaskContext(
          taskId: 'e2e-history',
          taskType: CharacterHistoryAcquaintanceService.taskType,
        ),
      );
      expect(
        await CharacterWorkspaceService.instance.isHistoryAcquaintanceComplete(
          user,
          id,
        ),
        isFalse,
      );
      return id;
    });
    expect(characterId, isNotEmpty);
  });
}
