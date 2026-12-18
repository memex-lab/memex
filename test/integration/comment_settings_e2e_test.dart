import 'dart:async';
import 'dart:convert';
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
import 'package:memex/domain/models/llm_config.dart';
import 'package:memex/ui/settings/widgets/settings_page.dart';
import 'package:memex/utils/user_storage.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../helpers/journal_model_fixture.dart';
import '../helpers/workspace_test_paths.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
      'settings decide who comments: off, an @mention, and a cap of two',
      (tester) async {
    late MemexRouter router;
    late FileSystemService fs;
    const user = 'reader';
    late HttpServer server;
    var requests = 0;
    final canSkip = <bool>[];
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
        await router.sendMessage('').first.timeout(const Duration(seconds: 10)),
        isA<ChatErrorEvent>(),
      );
      await LocalTaskExecutor.instance.stopAndWaitForActiveTasks();
      fs = FileSystemService.instance;
      await CharacterService.instance.getAllCharacters(user);
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() async {
        await server.close(force: true);
      });
      await UserStorage.saveLLMConfigs([
        LLMConfig(
            key: LLMConfig.defaultClientKey,
            type: LLMConfig.typeChatCompletion,
            modelId: 'journal-test',
            apiKey: 'fixture',
            baseUrl: 'http://127.0.0.1:${server.port}/v1'),
      ]);
      server.listen((request) async {
        requests++;
        final body = jsonDecode(await utf8.decoder.bind(request).join()) as Map;
        final tools = (body['tools'] as List? ?? [])
            .map((tool) => tool['function']['name'])
            .toSet();
        final messages = body['messages'] as List;
        final save = tools.contains('SaveComment') &&
            !messages.any((message) => message['role'] == 'tool');
        if (save) canSkip.add(tools.contains('SkipComment'));
        // Deliberately offer one more character than the saved limit.
        await sendModelReply(request,
            streaming: body['stream'] == true,
            callId: 'comment_$requests',
            name: save ? 'SaveComment' : null,
            arguments: {'content': 'Noted.'},
            text: tools.isEmpty ? '4,2,3' : 'Done.');
      });
    });

    Future<List<String?>> runRecord(int index, String text) async {
      final cardId = '2026/05/18.md#ts_$index';
      await fs.writeYamlFile(
          fs.getCardPath(user, cardId),
          CardData(
                  factId: cardId,
                  timestamp: index,
                  status: 'completed',
                  tags: const [],
                  uiConfigs: const [],
                  fact: text)
              .toJson());
      await HttpOverrides.runWithHttpOverrides(
          () => handleCommentAgentImpl(
                user,
                {'fact_id': cardId, 'combined_text': text},
                TaskContext(
                    taskId: 'comment-$index', taskType: 'comment_agent_task'),
              ),
          JournalHttpOverrides(server.port));
      final card = await fs.readCardFile(user, cardId);
      return card!.comments.map((comment) => comment.characterId).toList();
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
    final track = tester.getRect(slider);
    await tester.tapAt(Offset(track.left + track.width / 4, track.center.dy));
    await tester.pump();
    await waitForSwitch(true);
    expect(
        (await tester.runAsync(() => CommentSettingsService.load(user)))!
            .maxCommentCharacters,
        2);

    await tester.scrollUntilVisible(commentTitle, -200);
    await tester.ensureVisible(commentTitle);
    await tester.tap(commentTitle);
    await waitForSwitch(false);
    expect(
      (await tester.runAsync(() => CommentSettingsService.load(user)))!
          .enableCharacterComment,
      isFalse,
    );

    expect(await tester.runAsync(() => runRecord(1, 'A quiet afternoon walk')),
        isEmpty);
    expect(requests, 0);
    expect(
        await tester
            .runAsync(() => runRecord(2, 'Tell @Bestie I finally slept')),
        ['5']);
    expect(canSkip, [false]);

    await tester.tap(commentTitle);
    await waitForSwitch(true);
    expect(await tester.runAsync(() => runRecord(3, 'A long day at the desk')),
        ['4', '2']);
    expect(canSkip, [false, true, true]);
  });
}
