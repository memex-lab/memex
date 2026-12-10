import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/global_event_bus.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/data/services/local_asset_server.dart';
import 'package:memex/data/services/local_task_executor.dart';
import 'package:memex/data/services/search_service.dart';
import 'package:memex/db/app_database.dart';
import 'package:memex/domain/models/system_event.dart';
import 'package:memex/utils/user_storage.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/workspace_test_paths.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const userId = 'background-capture-user';
  const factId = '2026/12/05.md#ts_1';

  late Directory root;
  late PathProviderPlatform previousPaths;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('memex-background-capture');
    previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = WorkspaceTestPaths(root.path);
    SharedPreferences.setMockInitialValues({'language': 'en'});
    await UserStorage.initL10n();
    await UserStorage.saveUser(userId);
    await UserStorage.setWorkspaceStorageToCustom(userId, root.path);
    SearchService.instance.reset();
  });

  tearDown(() async {
    await LocalTaskExecutor.instance.stop();
    SearchService.instance.reset();
    await AppDatabase.closeCurrent();
    await LocalAssetServer.stopServer();
    PathProviderPlatform.instance = previousPaths;
    try {
      await root.delete(recursive: true);
    } on PathNotFoundException {
      if (await root.exists()) await root.delete(recursive: true);
    }
  });

  test('a cold background init queues the same follow-up work as a new card',
      () async {
    await MemexRouter.ensureTaskQueueInitializedForBackgroundTask(userId);

    final subscriptionIds = GlobalEventBus.instance.getAsyncSubscriptionIds();
    expect(
        subscriptionIds,
        containsAll([
          'comment_agent',
          'character_perception',
          'character_initiative',
          'ai_reply',
          'fts_index_update',
        ]));
    expect(
      GlobalEventBus.instance.getSyncSubscriptionIds(),
      isNot(contains('card_detail_notifier')),
    );

    final captureIds = await GlobalEventBus.instance.publish(
      userId: userId,
      event: SystemEvent(
        type: SystemEventTypes.userInputSubmitted,
        source: 'test',
        eventId: 'capture-1',
        payload: UserInputSubmittedPayload(
          factId: factId,
          assetPaths: const [],
          combinedText: 'spoke the repair notes',
          markdownEntry: '',
          createdAtTs: 1764921600,
          pkmCreatedAtTs: 1764921600,
          locationContextReminder: 'garage',
        ),
      ),
    );
    expect(captureIds, hasLength(3));

    final db = AppDatabase.instance;
    final captureTasks = await (db.select(db.tasks)
          ..where((task) =>
              task.bizId.equals('event:user_input_submitted:capture-1')))
        .get();
    final byType = {for (final task in captureTasks) task.type: task};

    expect(byType.keys, {
      'character_perception_task',
      'comment_agent_task',
      'character_initiative_task',
    });
    expect(byType['character_perception_task']!.dependencies, isNull);
    expect(
      _dependencyConditions(byType['comment_agent_task']!.dependencies),
      {
        byType['character_perception_task']!.id: 'requires_success',
      },
    );
    expect(
      _dependencyConditions(byType['character_initiative_task']!.dependencies),
      {
        byType['comment_agent_task']!.id: 'requires_success',
        byType['character_perception_task']!.id: 'requires_success',
      },
    );
    expect(
      jsonDecode(byType['comment_agent_task']!.payload!)['fact_id'],
      factId,
    );
    for (final task in captureTasks) {
      expect(task.scheduledAt, isNotNull);
    }

    // Exercise the production writer that publishes the index event.
    final written = await FileSystemService.instance.safeWriteCardFile(
      userId,
      factId,
      const CardData(
          factId: factId,
          timestamp: 1764921600,
          status: 'completed',
          title: 'Garage',
          fact: 'spoke the repair notes',
          tags: [],
          uiConfigs: []),
    );
    expect(written, isTrue);
    final indexTask = await (db.select(db.tasks)
          ..where((t) => t.type.equals('fts_index_update')))
        .getSingle();
    expect(jsonDecode(indexTask.payload!)['document_key'], factId);
  });

  test('background init finishes a migration rebuild before returning',
      () async {
    await FileSystemService.init(root.path);
    await AppDatabase.init(userId);
    AppDatabase.instance.requireFtsRebuildForTesting();
    expect(
      await FileSystemService.instance.safeWriteCardFile(
        userId,
        factId,
        const CardData(
          factId: factId,
          timestamp: 1764921600,
          status: 'completed',
          title: 'Migration marker',
          fact: 'historical searchable record',
          tags: [],
          uiConfigs: [],
        ),
      ),
      isTrue,
    );

    await SearchService.instance.initForBackground(userId);

    expect(AppDatabase.instance.needsFtsRebuild, isFalse);
    final indexed =
        await AppDatabase.instance.searchDao.searchCards('historical');
    expect(indexed.map((row) => row['fact_id']), contains(factId));
  });

  test('a new user does not join the previous user migration rebuild',
      () async {
    await FileSystemService.init(root.path);
    await AppDatabase.init(userId);
    AppDatabase.instance.requireFtsRebuildForTesting();

    // Foreground initialization schedules its rebuild. Switch accounts before
    // that scheduled work gets a chance to start.
    SearchService.instance.init(userId);
    SearchService.instance.reset();
    await AppDatabase.closeCurrent();

    const nextUser = 'next-background-user';
    const nextFact = '2026/12/06.md#ts_2';
    await AppDatabase.init(nextUser);
    AppDatabase.instance.requireFtsRebuildForTesting();
    expect(
      await FileSystemService.instance.safeWriteCardFile(
        nextUser,
        nextFact,
        const CardData(
          factId: nextFact,
          timestamp: 1765008000,
          status: 'completed',
          title: 'Second account marker',
          fact: 'independent migration rebuild',
          tags: [],
          uiConfigs: [],
        ),
      ),
      isTrue,
    );

    await SearchService.instance.initForBackground(nextUser);

    expect(AppDatabase.instance.needsFtsRebuild, isFalse);
    final indexed =
        await AppDatabase.instance.searchDao.searchCards('independent');
    expect(indexed.map((row) => row['fact_id']), contains(nextFact));
  });
}

Map<String, String> _dependencyConditions(String? encoded) {
  final dependencies = jsonDecode(encoded!) as List<dynamic>;
  return {
    for (final dependency in dependencies.cast<Map<String, dynamic>>())
      dependency['task_id'] as String: dependency['condition'] as String,
  };
}
