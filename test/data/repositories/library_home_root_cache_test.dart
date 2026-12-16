import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/library_home_repository.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/local_asset_server.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('library home does not reuse a preview from another storage root',
      () async {
    final rootA = await Directory.systemTemp.createTemp('memex-lib-a');
    final rootB = await Directory.systemTemp.createTemp('memex-lib-b');
    addTearDown(() async {
      await LocalAssetServer.stopServer();
      for (final root in [rootA, rootB]) {
        if (await root.exists()) await root.delete(recursive: true);
      }
    });

    const user = 'library-user';
    final stamp = DateTime.utc(2026, 1, 1);

    Future<void> write(Directory root, String body) async {
      await FileSystemService.init(root.path);
      final file =
          File('${FileSystemService.instance.getPkmPath(user)}/note.md');
      await file.parent.create(recursive: true);
      await file.writeAsString('# Note\n\n$body');
      await file.setLastModified(stamp);
    }

    await write(rootA, 'alpha text');
    final repo = LibraryHomeRepository();
    final first = await repo.load(user, refresh: true);
    expect(first.single.excerpt, 'alpha text');

    await write(rootB, 'bravo text');
    final second = await repo.load(user, refresh: true);
    expect(second.single.excerpt, 'bravo text');
  });
}
