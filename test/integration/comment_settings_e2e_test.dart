import 'dart:async';
import 'dart:io';

// Exercise the same Material widget types as production on Flutter 3.41 and 3.50.
// ignore: deprecated_member_use
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/config/app_flavor.dart';
import 'package:memex/data/model/chat_events.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/character_service.dart';
import 'package:memex/data/services/comment_settings_service.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/local_asset_server.dart';
import 'package:memex/data/services/local_task_executor.dart';
import 'package:memex/data/services/task_handlers/comment_agent_handler.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/ui/settings/widgets/settings_page.dart';
import 'package:memex/utils/user_storage.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/workspace_test_paths.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'settings decide who comments: off, an @mention, and a cap of two',
      (tester) async {
    late MemexRouter router;
    late FileSystemService fs;
    const user = 'reader';
    const cardId = '2026/05/18.md#ts_1';
    await tester.binding.setSurfaceSize(const Size(800, 1600));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.runAsync(() async {
      AppFlavor.init('global');
      final root = await Directory.systemTemp.createTemp('memex-comment-e2e');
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
      await LocalTaskExecutor.instance.stopAndWaitForActiveTasks();
      fs = FileSystemService.instance;
      await fs.writeYamlFile(
        fs.getCardPath(user, cardId),
        const CardData(
          factId: cardId,
          timestamp: 1,
          status: 'completed',
          tags: [],
          uiConfigs: [],
          fact: 'A quiet afternoon walk',
        ).toJson(),
      );
      await CharacterService.instance.getAllCharacters(user);
    });

    final posted = <String>[];
    var requestedMax = 0;
    final handler = CommentAgentTaskHandler(
      llmConfigured: () async => true,
      selectMany: ({
        required userId,
        required inputContent,
        required factId,
        required maxCharacters,
      }) async {
        requestedMax = maxCharacters;
        final enabled = (await CharacterService.instance.getAllCharacters(
          userId,
        ))
            .where((character) => character.enabled)
            .toList();
        return enabled;
      },
      postReply: ({
        required cardId,
        required userId,
        required characterId,
        required rawInputContent,
        locationContextReminder,
        inputDateTime,
        required forceReply,
      }) async {
        posted.add(characterId);
        await fs.updateCardFile(userId, cardId, (card) {
          return card.copyWith(
            comments: [
              ...card.comments,
              CardComment(
                id: 'comment-${posted.length}',
                content: 'noted',
                isAi: true,
                timestamp: posted.length,
                characterId: characterId,
              ),
            ],
          );
        });
      },
    );

    Future<List<String>> commentsOnCard() async {
      final card = await fs.readCardFile(user, cardId);
      return card?.comments.map((comment) => comment.characterId ?? '').toList() ??
          const [];
    }

    Future<void> runRecord(String text) {
      return handler.call(
        user,
        {'fact_id': cardId, 'combined_text': text},
        TaskContext(taskId: 'comment-e2e', taskType: 'comment_agent_task'),
      );
    }

    final commentTitle =
        find.text(UserStorage.l10n.enableCharacterCommentTitle);
    Finder commentTile() => find.ancestor(
          of: commentTitle,
          matching: find.byType(SwitchListTile),
        );

    Future<void> openSettings() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(MaterialApp(home: SettingsPage(router: router)));
      await tester.pump();
      await tester.scrollUntilVisible(commentTitle, 300);
    }

    Future<void> waitForSwitch(bool value) async {
      final elapsed = Stopwatch()..start();
      while (elapsed.elapsed < const Duration(seconds: 15)) {
        if (commentTile().evaluate().isNotEmpty) {
          final widget = tester.widget<SwitchListTile>(commentTile());
          if (widget.onChanged != null && widget.value == value) return;
        }
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await tester.pump();
      }
      final widget = tester.widget<SwitchListTile>(commentTile());
      expect(widget.onChanged, isNotNull);
      expect(widget.value, value);
    }

    await openSettings();
    await waitForSwitch(true);
    final slider = find.byType(Slider);
    await tester.scrollUntilVisible(slider, 200);
    await tester.ensureVisible(slider);
    final elapsed = Stopwatch()..start();
    while (elapsed.elapsed < const Duration(seconds: 5)) {
      final widget = tester.widget<Slider>(slider);
      if (widget.onChanged != null) break;
      await tester.pump(const Duration(milliseconds: 50));
    }
    await tester.tap(slider);
    await tester.pump();
    var savedMax = 1;
    final maxWait = Stopwatch()..start();
    while (maxWait.elapsed < const Duration(seconds: 10)) {
      final settings =
          await tester.runAsync(() => CommentSettingsService.load(user));
      if (settings != null && settings.maxCommentCharacters > 1) {
        savedMax = settings.maxCommentCharacters;
        break;
      }
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(savedMax, greaterThan(1));
    expect(savedMax, lessThan(5));

    await tester.pump();
    await waitForSwitch(true);
    await tester.scrollUntilVisible(commentTitle, -200);
    await tester.ensureVisible(commentTitle);
    await tester.tap(commentTitle);
    await waitForSwitch(false);
    expect(
      (await tester.runAsync(() => CommentSettingsService.load(user)))!
          .enableCharacterComment,
      isFalse,
    );

    await tester.runAsync(() => runRecord('A quiet afternoon walk'));
    expect(posted, isEmpty);
    expect(await tester.runAsync(commentsOnCard), isEmpty);

    await tester.runAsync(() => runRecord('Tell @Bestie I finally slept'));
    expect(posted, ['5']);
    expect(await tester.runAsync(commentsOnCard), ['5']);

    await tester.tap(commentTitle);
    await waitForSwitch(true);
    posted.clear();
    await tester.runAsync(() async {
      await fs.updateCardFile(user, cardId, (card) {
        return card.copyWith(comments: const []);
      });
      await runRecord('A long day at the desk');
    });
    expect(requestedMax, savedMax);
    expect(posted.length, savedMax);
    expect(await tester.runAsync(commentsOnCard), posted);
  });
}
