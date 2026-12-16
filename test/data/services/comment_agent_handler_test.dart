import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/comment_settings_service.dart';
import 'package:memex/data/services/local_task_executor.dart';
import 'package:memex/data/services/task_handlers/comment_agent_handler.dart';
import 'package:memex/domain/models/character_model.dart';

CharacterModel _character(String id, String name) {
  return CharacterModel(
    id: id,
    name: name,
    tags: const [],
    persona: 'A test character.',
    enabled: true,
  );
}

void main() {
  final context = TaskContext(
    taskId: 'comment-1',
    taskType: 'comment_agent_task',
  );

  Future<List<String>> postedFor({
    required CommentSettings settings,
    required String text,
    int? requestedMax,
  }) async {
    final posted = <String>[];
    final handler = CommentAgentTaskHandler(
      loadSettings: (_) async => settings,
      llmConfigured: () async => true,
      resolveMention: ({required userId, required content}) async {
        return content.contains('@Bestie') ? '5' : null;
      },
      selectOne: ({
        required userId,
        required inputContent,
        required factId,
      }) async =>
          _character('2', 'Mentor'),
      selectMany: ({
        required userId,
        required inputContent,
        required factId,
        required maxCharacters,
      }) async {
        if (requestedMax != null) {
          expect(maxCharacters, requestedMax);
        }
        return [
          _character('2', 'Mentor'),
          _character('3', 'Auntie'),
          _character('4', 'Moonlight'),
          _character('5', 'Bestie'),
        ];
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
      },
    );
    await handler.call(
      'user-1',
      {'fact_id': '2026/05/18.md#ts_1', 'combined_text': text},
      context,
    );
    return posted;
  }

  test('an ordinary record is skipped when automatic comments are off',
      () async {
    expect(
      await postedFor(
        settings: const CommentSettings(enableCharacterComment: false),
        text: 'A quiet afternoon walk',
      ),
      isEmpty,
    );
  });

  test('an explicit mention still comments when automatic comments are off',
      () async {
    expect(
      await postedFor(
        settings: const CommentSettings(enableCharacterComment: false),
        text: 'Tell @Bestie I finally slept',
      ),
      ['5'],
    );
  });

  test('only the configured number of characters comment', () async {
    expect(
      await postedFor(
        settings: const CommentSettings(
          enableCharacterComment: true,
          maxCommentCharacters: 2,
        ),
        text: 'A long day at the desk',
        requestedMax: 2,
      ),
      ['2', '3'],
    );
  });
}
