import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/event_bus_service.dart';
import 'package:memex/domain/models/tag_model.dart';
import 'package:memex/domain/models/timeline_card_model.dart';
import 'package:memex/ui/timeline/view_models/timeline_viewmodel.dart';
import 'package:memex/utils/result.dart';

void main() {
  group('timeline card idempotency helpers', () {
    test('upsert inserts a new local card at the top', () {
      final existing = [
        _card('2026/05/18.md#ts_1', title: 'older'),
        _card('2026/05/18.md#ts_2', title: 'oldest'),
      ];

      final result = upsertTimelineCardById(
        existing,
        _card('2026/05/18.md#ts_3', title: 'new'),
      );

      expect(result.map((card) => card.id), [
        '2026/05/18.md#ts_3',
        '2026/05/18.md#ts_1',
        '2026/05/18.md#ts_2',
      ]);
    });

    test(
      'upsert replaces a duplicate local submission instead of appending',
      () {
        final existing = [
          _card(
            '2026/05/18.md#ts_1',
            title: 'stale processing copy',
            status: 'processing',
          ),
          _card('2026/05/18.md#ts_0', title: 'older'),
        ];

        final result = upsertTimelineCardById(
          existing,
          _card(
            '2026/05/18.md#ts_1',
            title: 'fresh processing copy',
            status: 'processing',
          ),
        );

        expect(result, hasLength(2));
        expect(result.first.id, '2026/05/18.md#ts_1');
        expect(result.first.title, 'fresh processing copy');
        expect(
          result.where((card) => card.id == '2026/05/18.md#ts_1'),
          hasLength(1),
        );
      },
    );

    test(
      'update collapses duplicate processing copies in their first position',
      () {
        final existing = [
          _card('2026/05/18.md#ts_0', title: 'newer neighbor'),
          _card(
            '2026/05/18.md#ts_1',
            title: 'processing copy A',
            status: 'processing',
          ),
          _card(
            '2026/05/18.md#ts_1',
            title: 'processing copy B',
            status: 'processing',
          ),
          _card('2026/05/18.md#ts_2', title: 'older neighbor'),
        ];

        final result = replaceTimelineCardById(
          existing,
          _card(
            '2026/05/18.md#ts_1',
            title: 'completed result',
            status: 'completed',
          ),
        );

        expect(result.map((card) => card.title), [
          'newer neighbor',
          'completed result',
          'older neighbor',
        ]);
        expect(
          result.where((card) => card.id == '2026/05/18.md#ts_1'),
          hasLength(1),
        );
      },
    );

    test('update leaves unloaded cards out of the current filtered list', () {
      final existing = [_card('2026/05/18.md#ts_0', title: 'visible card')];

      final result = replaceTimelineCardById(
        existing,
        _card('2026/05/18.md#ts_9', title: 'hidden card'),
      );

      expect(result, same(existing));
      expect(result.map((card) => card.title), ['visible card']);
    });

    test(
      'dedupe keeps the already loaded page copy across pagination overlap',
      () {
        final result = dedupeTimelineCardsById([
          _card('2026/05/18.md#ts_3', title: 'top'),
          _card('2026/05/18.md#ts_2', title: 'page one boundary'),
          _card('2026/05/18.md#ts_2', title: 'page two duplicate'),
          _card('2026/05/18.md#ts_1', title: 'older'),
        ]);

        expect(result.map((card) => card.title), [
          'top',
          'page one boundary',
          'older',
        ]);
        expect(
          result.where((card) => card.id == '2026/05/18.md#ts_2'),
          hasLength(1),
        );
      },
    );

    test('preparation drops legacy schedule briefing cards', () {
      final result = prepareTimelineCards([
        _card('2026/05/18.md#ts_1', title: 'normal card'),
        TimelineCardModel(
          id: '_system/schedule_briefing',
          timestamp: DateTime(2026, 5, 18, 13),
          tags: const [],
          status: 'completed',
          title: 'Legacy schedule',
          uiConfigs: const [],
        ),
        TimelineCardModel(
          id: 'legacy-schedule-copy',
          timestamp: DateTime(2026, 5, 18, 12),
          tags: const [],
          status: 'completed',
          title: 'Legacy schedule template',
          uiConfigs: const [
            UiConfig(templateId: 'schedule_briefing', data: {}),
          ],
        ),
      ]);

      expect(result.map((card) => card.id), ['2026/05/18.md#ts_1']);
    });

    test('add ignores a retired schedule briefing event card', () {
      final viewModel = TimelineViewModel.forTest();
      addTearDown(viewModel.dispose);

      viewModel.addCard(
        TimelineCardModel(
          id: '_system/schedule_briefing',
          timestamp: DateTime(2026, 5, 18, 13),
          tags: const [],
          status: 'completed',
          title: 'Legacy schedule',
          uiConfigs: const [],
        ),
      );

      expect(viewModel.cards, isEmpty);
    });

    test('update removes a card that becomes a retired schedule briefing', () {
      final viewModel = TimelineViewModel.forTest();
      addTearDown(viewModel.dispose);
      viewModel.addCard(
        _card('legacy-schedule-copy', title: 'Previously visible'),
      );

      viewModel.updateCard(
        TimelineCardModel(
          id: 'legacy-schedule-copy',
          timestamp: DateTime(2026, 5, 18, 13),
          tags: const [],
          status: 'completed',
          title: 'Legacy schedule',
          uiConfigs: const [
            UiConfig(templateId: 'schedule_briefing', data: {}),
          ],
        ),
      );

      expect(viewModel.cards, isEmpty);
    });

    test(
      'card removed event clears an emitted processing placeholder',
      () async {
        final viewModel = TimelineViewModel.forTest()..init();
        addTearDown(viewModel.dispose);
        viewModel.addCard(
          _card(
            '2026/05/18.md#ts_10',
            title: 'Processing',
            status: 'processing',
          ),
        );

        EventBusService.instance.emitEvent(
          CardRemovedMessage(id: '2026/05/18.md#ts_10'),
        );
        await Future<void>.delayed(Duration.zero);

        expect(viewModel.cards, isEmpty);
      },
    );

    test('restore replaces obsolete timeline tags and shows the restored list',
        () async {
      var restored = false;
      final vm = TimelineViewModel.forTest(
        fetchTags: () async => Ok([
          TagModel(
              name: restored ? 'new' : 'old',
              icon: 'x',
              iconType: TagIconType.emoji)
        ]),
        fetchTimelineCards: (
                {int page = 1,
                int limit = 20,
                List<String>? tags,
                DateTime? dateFrom,
                DateTime? dateTo}) async =>
            Ok(tags == null || tags.contains('new')
                ? [_card('2026/11/25.md#ts_1', title: 'Restored note')]
                : []),
      )..init();
      addTearDown(vm.dispose);
      await vm.fetchTags();
      vm.setActiveFilter('old');
      restored = true;
      EventBusService.instance.emitEvent(BackupRestoredMessage(
          userId: 'reader', sourcePath: '/tmp/synthetic'));
      await Future<void>.delayed(Duration.zero);
      expect(vm.tags.map((t) => t.name), ['new']);
      expect(vm.cards.single.title, 'Restored note');
    });
    test('backup restored replaces the list with the restored cards', () async {
      final viewModel = TimelineViewModel.forTest(
        fetchTimelineCards: ({
          int page = 1,
          int limit = 20,
          List<String>? tags,
          DateTime? dateFrom,
          DateTime? dateTo,
        }) async {
          return Ok([_card('2026/11/25.md#ts_1', title: 'Restored note')]);
        },
      )..init();
      addTearDown(viewModel.dispose);
      viewModel.addCard(_card('2026/05/18.md#ts_9', title: 'Before restore'));

      EventBusService.instance.emitEvent(
        BackupRestoredMessage(
            userId: 'reader', sourcePath: '/tmp/backup.memex'),
      );

      final deadline = DateTime.now().add(const Duration(seconds: 2));
      while (DateTime.now().isBefore(deadline)) {
        if (viewModel.cards.length == 1 &&
            viewModel.cards.single.title == 'Restored note') {
          break;
        }
        await Future<void>.delayed(Duration.zero);
      }

      expect(viewModel.cards, hasLength(1));
      expect(viewModel.cards.single.title, 'Restored note');
    });
  });

  group('timeline tag refresh', () {
    test('sameTimelineTags compares name icon and type', () {
      expect(
        sameTimelineTags(
          [TagModel(name: 'Work', icon: '💼', iconType: TagIconType.emoji)],
          [TagModel(name: 'Work', icon: '💼', iconType: TagIconType.emoji)],
        ),
        isTrue,
      );
      expect(
        sameTimelineTags([TagModel(name: 'Work')], [TagModel(name: 'Life')]),
        isFalse,
      );
    });

    test('fetchTags does not notify when the tag list is unchanged', () async {
      var fetches = 0;
      final viewModel = TimelineViewModel.forTest(
        fetchTags: () async {
          fetches += 1;
          return Ok([TagModel(name: 'Work')]);
        },
      );
      addTearDown(viewModel.dispose);

      var notifications = 0;
      viewModel.addListener(() => notifications += 1);

      await viewModel.fetchTags();
      expect(fetches, 1);
      expect(notifications, 1);
      expect(viewModel.tags.single.name, 'Work');

      await viewModel.fetchTags();
      expect(fetches, 2);
      expect(notifications, 1);
    });
  });
}

TimelineCardModel _card(
  String id, {
  required String title,
  String status = 'completed',
}) {
  return TimelineCardModel(
    id: id,
    timestamp: DateTime(2026, 5, 18, 12),
    tags: const [],
    status: status,
    title: title,
    uiConfigs: [
      UiConfig(templateId: 'classic_card', data: {'content': title}),
    ],
  );
}
