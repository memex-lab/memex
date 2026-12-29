import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/search/query_matcher.dart';
import 'package:memex/db/app_database.dart';

void main() {
  test('FTS queries keep uppercase ASCII words', () async {
    expect(
      await QueryMatcher.tokenizeForFtsQuery('Atlas'),
      '"atlas"*',
    );
    expect(
      await QueryMatcher.tokenizeForFtsQuery(
        'When is the Atlas pilot now scheduled?',
      ),
      '"when"* OR "is"* OR "the"* OR "atlas"* OR "pilot"* OR "now"* OR "scheduled"*',
    );
  });

  test('punctuation still splits ASCII tokens', () async {
    expect(
      await QueryMatcher.tokenizeForFtsQuery('Atlas, pilot'),
      '"atlas"* OR "pilot"*',
    );
  });

  test('card search finds a capitalized Atlas note', () async {
    final db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    await db.searchDao.createFtsTables();
    await db.searchDao.upsertCardFts(
      factId: '2027/01/04.md#ts_1',
      title: 'Atlas',
      tags: '',
      content: 'Sara tests Android for Atlas.',
      insight: '',
    );

    final hits = await db.searchDao.searchCards('Atlas');
    expect(hits.map((row) => row['fact_id']), contains('2027/01/04.md#ts_1'));
  });
}
