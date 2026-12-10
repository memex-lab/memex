import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/card.dart';
import 'package:memex/data/repositories/get_timeline_cards.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/data/services/backup_service.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/image_preview_cache_service.dart';
import 'package:memex/data/services/local_task_executor.dart';
import 'package:memex/db/app_database.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:path/path.dart' as p;
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
// ignore: depend_on_referenced_packages
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqlite3/sqlite3.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempDir;
  late PathProviderPlatform originalPathProvider;

  setUp(() async {
    SharedPreferences.setMockInitialValues({'language': 'en'});
    await UserStorage.initL10n();
    await UserStorage.saveUser('backup-service-user');

    tempDir = await Directory.systemTemp.createTemp('memex_backup_service_');
    originalPathProvider = PathProviderPlatform.instance;
    PathProviderPlatform.instance = FakePathProviderPlatform(tempDir.path);
    _mockPathProviderChannel(tempDir.path);
    await FileSystemService.init(tempDir.path);

    final workspace = Directory(
      FileSystemService.instance.getWorkspacePath('backup-service-user'),
    );
    await workspace.create(recursive: true);
    await File(
      p.join(workspace.path, 'Cards', 'card.md'),
    ).create(recursive: true);
    await File(
      p.join(workspace.path, 'Cards', 'card.md'),
    ).writeAsString('hello backup');
  });

  tearDown(() async {
    _clearPathProviderChannelMock();
    _clearBackupStorageChannelMock();
    PathProviderPlatform.instance = originalPathProvider;
    try {
      await tempDir.delete(recursive: true);
    } on PathNotFoundException {
      // Some restore paths can remove the fake temp root before tearDown runs.
    }
  });

  test('restore brings a deleted journal entry back to Timeline and detail',
      () async {
    const user = 'backup-service-user';
    const id = '2026/11/25.md#ts_1';
    const text = 'Remember the blue notebook.';
    await AppDatabase.init(user);
    addTearDown(() async {
      if (AppDatabase.isInitialized) await AppDatabase.instance.close();
    });
    expect(
        await FileSystemService.instance.safeWriteCardFile(
            user,
            id,
            const CardData(
                factId: id,
                timestamp: 1795564800,
                fact: text,
                tags: ['notebook'],
                uiConfigs: [],
                status: 'completed')),
        isTrue);
    final snapshot = await BackupService.createBackup(
        outputDirectory: p.join(tempDir.path, 'Snapshots'));
    expect(await deleteCardEndpoint(id), isTrue);
    expect(await getTimelineCards(tags: ['notebook']), isEmpty);

    expect(await BackupService.restoreBackup(snapshot), isTrue);
    final cards = await getTimelineCards(tags: ['notebook']);
    expect(cards.map((card) => card.id), [id]);
    expect((await getCardDetail(cards.single.id)).rawContent, text);
  });

  test('restore applies workspace files to the storage root in the backup',
      () async {
    const user = 'backup-service-user';
    final originalRoot =
        await Directory(p.join(tempDir.path, 'folder-a')).create();
    final otherRoot =
        await Directory(p.join(tempDir.path, 'folder-b')).create();
    await UserStorage.setWorkspaceStorageToCustom(user, originalRoot.path);
    await FileSystemService.init(originalRoot.path);
    final marker = File(p.join(
      FileSystemService.instance.getWorkspacePath(user),
      'note.md',
    ));
    await marker.create(recursive: true);
    await marker.writeAsString('from backup');
    final snapshot = await BackupService.createBackup(
      outputDirectory: p.join(tempDir.path, 'Snapshots'),
    );

    await Directory(p.join(originalRoot.path, 'workspace'))
        .delete(recursive: true);
    expect(
      await Directory(p.join(originalRoot.path, 'workspace')).exists(),
      isFalse,
    );
    await UserStorage.setWorkspaceStorageToCustom(user, otherRoot.path);
    await FileSystemService.init(otherRoot.path);

    expect(await BackupService.restoreBackup(snapshot), isTrue);
    expect(await UserStorage.resolveDataRoot(user), originalRoot.path);
    expect(FileSystemService.instance.dataRoot, originalRoot.path);
    expect(await marker.readAsString(), 'from backup');
  });

  test('createBackup writes manifest and workspace content', () async {
    final outputDir = Directory(p.join(tempDir.path, 'Backups'));
    final backupPath = await BackupService.createBackup(
      outputDirectory: outputDir.path,
    );

    final archive = ZipDecoder().decodeBytes(
      await File(backupPath).readAsBytes(),
    );

    expect(
      archive.files.map((file) => file.name),
      containsAll([
        'manifest.json',
        'settings.json',
        'workspace/Cards/card.md',
      ]),
    );

    final manifest = archive.files.firstWhere(
      (file) => file.name == 'manifest.json',
    );
    final manifestJson = jsonDecode(utf8.decode(manifest.content));

    expect(manifestJson['formatVersion'], 1);
    expect(manifestJson['entries'], isNotEmpty);
  });

  test('createBackup excludes device-local notification prompt state',
      () async {
    await UserStorage.setMemexAgentNotificationPermissionPrompted();
    final outputDir = Directory(p.join(tempDir.path, 'Backups'));
    final backupPath = await BackupService.createBackup(
      outputDirectory: outputDir.path,
    );

    final archive = ZipDecoder().decodeBytes(
      await File(backupPath).readAsBytes(),
    );
    final settingsFile = archive.files.firstWhere(
      (file) => file.name == 'settings.json',
    );
    final settings = (jsonDecode(utf8.decode(settingsFile.content)) as Map)
        .cast<String, dynamic>();

    expect(settings['language'], 'en');
    expect(
      settings,
      isNot(
        contains(
          'memex_agent_notification_permission_prompted_backup-service-user',
        ),
      ),
    );
  });

  test('backup exports and restores library preferences for one account',
      () async {
    const owner = 'backup-service-user';
    const other = 'backup-service-user-other';
    for (final account in [owner, other]) {
      await UserStorage.saveLibraryChoices(account, ['$account/pinned.md'],
          pins: true);
      await UserStorage.saveLibraryChoices(account, ['$account/hidden.md'],
          pins: false);
      await UserStorage.recordLibraryVisit(account, '$account/opened.md');
      await UserStorage.setAutoBackupEnabled(account, true);
    }
    final backupPath = await BackupService.createBackup(
      outputDirectory: p.join(tempDir.path, 'Backups'),
    );
    final backup =
        ZipDecoder().decodeBytes(await File(backupPath).readAsBytes());
    final settings = (jsonDecode(
      utf8.decode(backup.findFile('settings.json')!.content),
    ) as Map)
        .cast<String, dynamic>();
    expect(settings, containsPair('user_id', owner));
    final ownerPreferences = {
      'library.pins.$owner': ['$owner/pinned.md'],
      'library.hidden.$owner': ['$owner/hidden.md'],
      'library.visits.$owner': ['$owner/opened.md'],
      'memex_auto_backup_enabled_$owner': true,
    };
    final legacyOtherPreferences = {
      'library.pins.$other': ['stale-pinned.md'],
      'library.hidden.$other': ['stale-hidden.md'],
      'library.visits.$other': ['stale-opened.md'],
      'memex_auto_backup_enabled_$other': false,
    };
    for (final entry in ownerPreferences.entries) {
      expect(settings, containsPair(entry.key, entry.value));
    }
    for (final key in legacyOtherPreferences.keys) {
      expect(settings, isNot(contains(key)));
    }

    // Older archives included other accounts' preferences.
    final settingsBytes = utf8.encode(jsonEncode({
      ...settings,
      ...legacyOtherPreferences,
    }));
    final legacy = Archive()
      ..addFile(
          ArchiveFile('settings.json', settingsBytes.length, settingsBytes));
    final legacyPath = p.join(tempDir.path, 'legacy-multiple-accounts.memex');
    await File(legacyPath).writeAsBytes(ZipEncoder().encode(legacy));

    final prefs = await UserStorage.sharedPrefs();
    for (final key in ownerPreferences.keys) {
      await prefs.remove(key);
    }
    await UserStorage.saveUser(other);
    addTearDown(() async {
      if (AppDatabase.isInitialized) await AppDatabase.instance.close();
    });
    expect(await BackupService.restoreBackup(legacyPath), isTrue);
    expect(await UserStorage.getUserId(), owner);
    for (final account in [owner, other]) {
      expect(await UserStorage.libraryChoices(account, pins: true),
          ['$account/pinned.md']);
      expect(await UserStorage.libraryChoices(account, pins: false),
          ['$account/hidden.md']);
      expect(await UserStorage.libraryVisits(account), ['$account/opened.md']);
      expect(await UserStorage.isAutoBackupEnabled(account), isTrue);
    }
  });

  test('createBackup still compresses small text files', () async {
    final outputDir = Directory(p.join(tempDir.path, 'Backups'));
    final backupPath = await BackupService.createBackup(
      outputDirectory: outputDir.path,
    );

    final archive = ZipDecoder().decodeBytes(
      await File(backupPath).readAsBytes(),
    );
    final archivedCard = archive.files.firstWhere(
      (file) => file.name == 'workspace/Cards/card.md',
    );

    expect(archivedCard.compression, CompressionType.deflate);
    expect(utf8.decode(archivedCard.content), 'hello backup');
  });

  test('createBackup stores compressed media without recompressing', () async {
    final workspace = Directory(
      FileSystemService.instance.getWorkspacePath('backup-service-user'),
    );
    final mediaFile = File(p.join(workspace.path, 'Assets', 'clip.mp4'));
    await mediaFile.create(recursive: true);
    await mediaFile.writeAsBytes(List<int>.generate(1024, (index) => index));

    final outputDir = Directory(p.join(tempDir.path, 'Backups'));
    final backupPath = await BackupService.createBackup(
      outputDirectory: outputDir.path,
    );

    final archive = ZipDecoder().decodeBytes(
      await File(backupPath).readAsBytes(),
    );
    final archivedMedia = archive.files.firstWhere(
      (file) => file.name == 'workspace/Assets/clip.mp4',
    );

    expect(archivedMedia.compression, CompressionType.none);
    expect(archivedMedia.content, await mediaFile.readAsBytes());
  });

  test('createBackup stores large files without recompressing', () async {
    final workspace = Directory(
      FileSystemService.instance.getWorkspacePath('backup-service-user'),
    );
    final largeFile = File(p.join(workspace.path, 'Cards', 'large.bin'));
    const largeFileSize = 16 * 1024 * 1024 + 1;
    await _writeDeterministicBinaryFile(
      largeFile,
      sizeBytes: largeFileSize,
      seed: 99,
    );

    final outputDir = Directory(p.join(tempDir.path, 'Backups'));
    final backupPath = await BackupService.createBackup(
      outputDirectory: outputDir.path,
    );

    final archive = ZipDecoder().decodeBytes(
      await File(backupPath).readAsBytes(),
    );
    final archivedLargeFile = archive.files.firstWhere(
      (file) => file.name == 'workspace/Cards/large.bin',
    );
    final manifest = archive.files.firstWhere(
      (file) => file.name == 'manifest.json',
    );
    final manifestJson = jsonDecode(utf8.decode(manifest.content));
    final entries = (manifestJson['entries'] as List)
        .whereType<Map>()
        .map((entry) => entry.cast<String, dynamic>());
    final largeEntry = entries.firstWhere(
      (entry) => entry['path'] == 'workspace/Cards/large.bin',
    );

    expect(archivedLargeFile.compression, CompressionType.none);
    expect(archivedLargeFile.size, largeFileSize);
    expect(largeEntry['size'], largeFileSize);
    expect(largeEntry['sha256'], await _sha256File(largeFile));
  });

  test(
    'restore rejects a backup with a mismatched manifest checksum',
    () async {
      final outputDir = Directory(p.join(tempDir.path, 'Backups'));
      final backupPath = await BackupService.createBackup(
        outputDirectory: outputDir.path,
      );
      final archive = ZipDecoder().decodeBytes(
        await File(backupPath).readAsBytes(),
      );
      final corrupted = Archive();

      for (final file in archive.files) {
        if (!file.isFile) continue;
        final bytes = file.name == 'workspace/Cards/card.md'
            ? utf8.encode('tampered workspace note')
            : List<int>.from(file.content);
        corrupted.addFile(ArchiveFile(file.name, bytes.length, bytes));
      }

      final corruptedPath = p.join(outputDir.path, 'tampered.memex');
      await File(corruptedPath).writeAsBytes(ZipEncoder().encode(corrupted));

      await expectLater(
        BackupService.restoreBackup(corruptedPath),
        throwsA(
          isA<Exception>().having(
            (error) => error.toString(),
            'message',
            contains('Backup checksum mismatch'),
          ),
        ),
      );
    },
  );

  test(
    'automatic backup skips a second run within twenty-four hours',
    () async {
      await UserStorage.setAutoBackupEnabled('backup-service-user', true);

      final first = await BackupService.maybeCreateAutoBackup(
        trigger: 'test-first',
      );
      final second = await BackupService.maybeCreateAutoBackup(
        trigger: 'test-second',
      );

      expect(first, isNotNull);
      expect(second, isNull);
    },
  );

  test('automatic backup retention preference defaults and persists', () async {
    expect(
      await UserStorage.getAutoBackupRetentionDays('backup-service-user'),
      UserStorage.defaultAutoBackupRetentionDays,
    );

    await UserStorage.setAutoBackupRetentionDays('backup-service-user', 14);
    expect(
      await UserStorage.getAutoBackupRetentionDays('backup-service-user'),
      14,
    );

    await UserStorage.setAutoBackupRetentionDays('backup-service-user', null);
    expect(
      await UserStorage.getAutoBackupRetentionDays('backup-service-user'),
      isNull,
    );

    expect(
      () => UserStorage.setAutoBackupRetentionDays('backup-service-user', 0),
      throwsArgumentError,
    );

    expect(
      await UserStorage.getAutoBackupMaxBytes('backup-service-user'),
      UserStorage.defaultAutoBackupMaxBytes,
    );

    await UserStorage.setAutoBackupMaxBytes('backup-service-user', 1024);
    expect(
        await UserStorage.getAutoBackupMaxBytes('backup-service-user'), 1024);

    expect(
      () => UserStorage.setAutoBackupMaxBytes('backup-service-user', 0),
      throwsArgumentError,
    );
  });

  test(
    'automatic backup retention deletes only expired automatic snapshots',
    () async {
      final backupDir = await BackupService.resolveDefaultBackupDirectory();
      final now = DateTime(2026, 5, 15, 12);
      await UserStorage.setAutoBackupRetentionDays('backup-service-user', 7);

      final recent = await _writeStoredBackupFile(
        backupDir,
        'memex_auto_recent.memex',
        modified: now.subtract(const Duration(days: 6)),
      );
      final boundary = await _writeStoredBackupFile(
        backupDir,
        'memex_auto_boundary.memex',
        modified: now.subtract(const Duration(days: 7)),
      );
      final expired = await _writeStoredBackupFile(
        backupDir,
        'memex_auto_expired.memex',
        modified: now.subtract(const Duration(days: 8)),
      );
      final safety = await _writeStoredBackupFile(
        backupDir,
        'memex_safety_before_restore.memex',
        modified: now.subtract(const Duration(days: 60)),
      );

      final deleted = await BackupService.pruneAutoBackups(now: now);

      expect(deleted, 1);
      expect(await recent.exists(), isTrue);
      expect(await boundary.exists(), isTrue);
      expect(await expired.exists(), isFalse);
      expect(await safety.exists(), isTrue);
    },
  );

  test('automatic backup pruning always keeps the newest snapshot', () async {
    final backupDir = await BackupService.resolveDefaultBackupDirectory();
    final now = DateTime(2026, 5, 15, 12);
    await UserStorage.setAutoBackupRetentionDays('backup-service-user', 7);

    final oldest = await _writeStoredBackupFile(
      backupDir,
      'memex_auto_oldest.memex',
      modified: now.subtract(const Duration(days: 30)),
    );
    final newest = await _writeStoredBackupFile(
      backupDir,
      'memex_auto_newest.memex',
      modified: now.subtract(const Duration(days: 20)),
    );

    final deleted = await BackupService.pruneAutoBackups(now: now);

    expect(deleted, 1);
    expect(await newest.exists(), isTrue);
    expect(await oldest.exists(), isFalse);
  });

  test('automatic backup retention still caps forever history by total size',
      () async {
    final backupDir = await BackupService.resolveDefaultBackupDirectory();
    final now = DateTime(2026, 5, 15, 12);
    await UserStorage.setAutoBackupRetentionDays('backup-service-user', null);
    await UserStorage.setAutoBackupMaxBytes('backup-service-user', 3);

    for (var i = 0; i < 5; i += 1) {
      await _writeStoredBackupFile(
        backupDir,
        'memex_auto_${i.toString().padLeft(2, '0')}.memex',
        modified: now.subtract(Duration(minutes: i)),
        sizeBytes: 1,
      );
    }

    final deleted = await BackupService.pruneAutoBackups(now: now);
    final remainingNames = await _storedBackupNames(backupDir);

    expect(deleted, 2);
    expect(remainingNames.length, 3);
    expect(remainingNames, contains('memex_auto_00.memex'));
    expect(remainingNames, contains('memex_auto_02.memex'));
    expect(remainingNames, isNot(contains('memex_auto_03.memex')));
    expect(remainingNames, isNot(contains('memex_auto_04.memex')));
  });

  test('automatic backup skip still prunes expired snapshots', () async {
    await UserStorage.setAutoBackupEnabled('backup-service-user', true);
    await UserStorage.setAutoBackupRetentionDays('backup-service-user', 7);
    await UserStorage.setLastAutoBackupMetadata(
      'backup-service-user',
      createdAt: DateTime.now().subtract(const Duration(hours: 1)),
      fingerprint: 'previous',
    );

    final backupDir = await BackupService.resolveDefaultBackupDirectory();
    final keep = await _writeStoredBackupFile(
      backupDir,
      'memex_auto_recent_skip.memex',
      modified: DateTime.now().subtract(const Duration(days: 1)),
    );
    final expired = await _writeStoredBackupFile(
      backupDir,
      'memex_auto_expired_skip.memex',
      modified: DateTime.now().subtract(const Duration(days: 8)),
    );

    final snapshot = await BackupService.maybeCreateAutoBackup(
      trigger: 'skip-prune-test',
    );

    expect(snapshot, isNull);
    expect(await keep.exists(), isTrue);
    expect(await expired.exists(), isFalse);
  });

  test('deleteStoredBackup removes only the selected local snapshot', () async {
    final backupDir = await BackupService.resolveDefaultBackupDirectory();
    final target = File(
      p.join(backupDir.path, 'memex_auto_2026-05-15T10-00-00.memex'),
    );
    final keepAuto = File(
      p.join(backupDir.path, 'memex_auto_2026-05-16T10-00-00.memex'),
    );
    final keepSafety = File(
      p.join(
        backupDir.path,
        'memex_safety_before_restore_2026-05-16T11-00-00.memex',
      ),
    );
    final ignoredText = File(p.join(backupDir.path, 'notes.txt'));

    await target.writeAsBytes([1]);
    await keepAuto.writeAsBytes([2]);
    await keepSafety.writeAsBytes([3]);
    await ignoredText.writeAsString('not a backup');

    final snapshots = await BackupService.listStoredBackups();
    final targetSnapshot = snapshots.firstWhere(
      (snapshot) => snapshot.name == p.basename(target.path),
    );

    await BackupService.deleteStoredBackup(targetSnapshot);

    expect(await target.exists(), isFalse);
    expect(await keepAuto.exists(), isTrue);
    expect(await keepSafety.exists(), isTrue);
    expect(await ignoredText.exists(), isTrue);

    final remainingNames = (await BackupService.listStoredBackups())
        .map((snapshot) => snapshot.name)
        .toSet();
    expect(remainingNames, isNot(contains(p.basename(target.path))));
    expect(remainingNames, contains(p.basename(keepAuto.path)));
    expect(remainingNames, contains(p.basename(keepSafety.path)));
  });

  test('deleteStoredBackup delegates Android document deletion', () async {
    final deletedUris = <String>[];
    _mockBackupStorageChannel((call) async {
      if (call.method == 'deleteDocument') {
        deletedUris.add((call.arguments as Map)['documentUri'] as String);
      }
      return null;
    });

    await BackupService.deleteStoredBackup(
      BackupSnapshot(
        id: 'content://backups/auto',
        name: 'memex_auto_2026-05-16T10-00-00.memex',
        createdAt: DateTime(2026, 5, 16, 10),
        sizeBytes: 12,
        documentUri: 'content://backups/auto',
      ),
    );

    expect(deletedUris, ['content://backups/auto']);
  });

  test('restore leaves stored backup history files untouched', () async {
    final backupDir = await BackupService.resolveDefaultBackupDirectory();
    final historyAuto = File(
      p.join(backupDir.path, 'memex_auto_2026-05-15T10-00-00.memex'),
    );
    final historySafety = File(
      p.join(
        backupDir.path,
        'memex_safety_before_restore_2026-05-16T11-00-00.memex',
      ),
    );
    await historyAuto.writeAsBytes([1, 2, 3]);
    await historySafety.writeAsBytes([4, 5, 6]);

    final exportedDir = Directory(p.join(tempDir.path, 'ExportedBackups'));
    final backupPath = await BackupService.createBackup(
      outputDirectory: exportedDir.path,
    );

    try {
      await BackupService.restoreBackup(backupPath);
    } finally {
      if (AppDatabase.isInitialized) {
        await AppDatabase.instance.close();
      }
    }

    expect(await historyAuto.exists(), isTrue);
    expect(await historySafety.exists(), isTrue);
    expect(await File(backupPath).exists(), isTrue);
  });

  test(
      'failure after replacing files recovers the prior workspace and database',
      () async {
    const user = 'backup-service-user';
    final note = File(p.join(
        FileSystemService.instance.getWorkspacePath(user), 'Cards', 'card.md'));
    await AppDatabase.init(user);
    addTearDown(AppDatabase.closeCurrent);
    await AppDatabase.instance
        .customStatement('CREATE TABLE prior_state (value TEXT)');
    final backup = await BackupService.createBackup(
        outputDirectory: p.join(tempDir.path, 'Snapshots'));
    await AppDatabase.instance
        .customStatement("INSERT INTO prior_state VALUES ('current')");
    await note.writeAsString('before restore');
    await expectLater(
        BackupService.restoreBackup(backup, onProgress: (status) {
          if (status == 'Rebuilding cache...') throw StateError('interrupted');
        }),
        throwsStateError);
    expect(await note.readAsString(), 'before restore');
    expect(
        (await AppDatabase.instance
                .customSelect('SELECT value FROM prior_state')
                .getSingle())
            .data['value'],
        'current');
  });

  test('restore stages and applies workspace files from backup', () async {
    final exportedDir = Directory(p.join(tempDir.path, 'ExportedBackups'));
    final backupPath = await BackupService.createBackup(
      outputDirectory: exportedDir.path,
    );

    final workspace = Directory(
      FileSystemService.instance.getWorkspacePath('backup-service-user'),
    );
    final cardFile = File(p.join(workspace.path, 'Cards', 'card.md'));
    await cardFile.writeAsString('local changes after backup');
    final stalePreview =
        await ImagePreviewCacheService.instance.cacheFileForSource(
      p.join(workspace.path, 'Facts', 'assets', 'reused.png'),
    );
    await stalePreview.writeAsBytes([0xff, 0xd8, 0xff, 0xd9]);

    try {
      await BackupService.restoreBackup(backupPath);
    } finally {
      if (AppDatabase.isInitialized) {
        await AppDatabase.instance.close();
      }
    }

    expect(await cardFile.readAsString(), 'hello backup');
    expect(await stalePreview.exists(), isFalse);
  });

  test('restore without an account ID skips device-local and scoped settings',
      () async {
    const owner = 'backup-service-user';
    await UserStorage.recordLibraryVisit(owner, 'current.md');
    final settings = {
      'language': 'zh',
      'memex_agent_notification_permission_prompted_$owner': true,
      'library.visits.$owner': ['old.md'],
    };
    final settingsBytes = utf8.encode(jsonEncode(settings));
    final archive = Archive()
      ..addFile(
        ArchiveFile('settings.json', settingsBytes.length, settingsBytes),
      );
    final backupPath = p.join(tempDir.path, 'legacy-settings.memex');
    await File(backupPath).writeAsBytes(ZipEncoder().encode(archive));

    try {
      await BackupService.restoreBackup(backupPath);
    } finally {
      if (AppDatabase.isInitialized) {
        await AppDatabase.instance.close();
      }
    }

    final prefs = await SharedPreferences.getInstance();
    expect(prefs.getString('language'), 'zh');
    expect(await UserStorage.getUserId(), owner);
    expect(await UserStorage.libraryVisits(owner), ['current.md']);
    expect(
      await UserStorage.hasPromptedMemexAgentNotificationPermission(),
      isFalse,
    );
  });

  test('restore rejects conflicting backup account IDs before writing settings',
      () async {
    final manifest = BackupManifest(
      format: 'memex.backup',
      backupSchemaVersion: BackupService.currentBackupSchemaVersion,
      createdAt: DateTime(2026),
      userId: 'backup-service-user',
      appVersion: '1.0.0',
      buildNumber: '1',
      flavor: 'global',
      platform: 'ios',
    );
    final archive = Archive();
    for (final entry in {
      'manifest.json': manifest.toJson(),
      'settings.json': {'user_id': 'other', 'language': 'zh'},
    }.entries) {
      final bytes = utf8.encode(jsonEncode(entry.value));
      archive.addFile(ArchiveFile(entry.key, bytes.length, bytes));
    }
    final backupPath = p.join(tempDir.path, 'conflicting-accounts.memex');
    await File(backupPath).writeAsBytes(ZipEncoder().encode(archive));

    await expectLater(
      BackupService.restoreBackup(backupPath),
      throwsA(isA<InvalidBackupFileException>()),
    );
    expect(await UserStorage.getUserId(), 'backup-service-user');
    expect((await UserStorage.sharedPrefs()).getString('language'), 'en');
  });

  test('restore resumes a task executor that was running beforehand', () async {
    final exportedDir = Directory(p.join(tempDir.path, 'ExportedBackups'));
    final backupPath = await BackupService.createBackup(
      outputDirectory: exportedDir.path,
    );
    await AppDatabase.init('backup-service-user');
    final executor = LocalTaskExecutor.instance;
    await executor.start(userId: 'backup-service-user');

    try {
      await BackupService.restoreBackup(backupPath);
      expect(executor.isRunning, isTrue);
      expect(executor.currentUserId, 'backup-service-user');
    } finally {
      await executor.stop();
      if (AppDatabase.isInitialized) {
        await AppDatabase.instance.close();
      }
    }
  });

  test('restore removes workspace files that are not in the backup', () async {
    final exportedDir = Directory(p.join(tempDir.path, 'ExportedBackups'));
    final backupPath = await BackupService.createBackup(
      outputDirectory: exportedDir.path,
    );

    final workspace = Directory(
      FileSystemService.instance.getWorkspacePath('backup-service-user'),
    );
    final extraFile = File(p.join(workspace.path, 'Cards', 'extra.md'));
    await extraFile.create(recursive: true);
    await extraFile.writeAsString('should not survive restore');
    final localBackup = File(
      p.join(workspace.path, 'Backups', 'keep-me.memex'),
    );
    await localBackup.create(recursive: true);
    await localBackup.writeAsBytes([9, 9, 9]);

    try {
      await BackupService.restoreBackup(backupPath);
    } finally {
      if (AppDatabase.isInitialized) {
        await AppDatabase.instance.close();
      }
    }

    expect(await extraFile.exists(), isFalse);
    expect(await localBackup.exists(), isTrue);
    expect(
      await File(p.join(workspace.path, 'Cards', 'card.md')).readAsString(),
      'hello backup',
    );
  });

  test('restore removes stale workspace links without touching their target',
      () async {
    final exportedDir = Directory(p.join(tempDir.path, 'ExportedBackups'));
    final backupPath = await BackupService.createBackup(
      outputDirectory: exportedDir.path,
    );
    final workspace = Directory(
      FileSystemService.instance.getWorkspacePath('backup-service-user'),
    );
    final externalFile = File(p.join(tempDir.path, 'outside.txt'));
    await externalFile.writeAsString('outside');
    final staleLink = Link(p.join(workspace.path, 'Cards', 'outside-link'));
    await staleLink.create(externalFile.path);

    try {
      await BackupService.restoreBackup(backupPath);
    } finally {
      if (AppDatabase.isInitialized) {
        await AppDatabase.instance.close();
      }
    }

    expect(await staleLink.exists(), isFalse);
    expect(await externalFile.readAsString(), 'outside');
  });

  test(
    'restore keeps the main isolate responsive while extracting a larger backup',
    () async {
      final workspace = Directory(
        FileSystemService.instance.getWorkspacePath('backup-service-user'),
      );
      final largeFilesDir = Directory(p.join(workspace.path, 'Cards', 'Large'));
      const largeFileCount = 32;
      const largeFileSize = 768 * 1024;

      for (var i = 0; i < largeFileCount; i += 1) {
        await _writeDeterministicBinaryFile(
          File(p.join(largeFilesDir.path, 'payload_$i.bin')),
          sizeBytes: largeFileSize,
          seed: i + 1,
        );
      }

      final exportedDir = Directory(p.join(tempDir.path, 'ExportedBackups'));
      final backupPath = await BackupService.createBackup(
        outputDirectory: exportedDir.path,
      );

      final mutatedFile = File(p.join(largeFilesDir.path, 'payload_0.bin'));
      await mutatedFile.writeAsString('local mutation after backup');

      var mainIsolateTicks = 0;
      final timer = Timer.periodic(const Duration(milliseconds: 10), (_) {
        mainIsolateTicks += 1;
      });
      final stopwatch = Stopwatch()..start();
      try {
        await BackupService.restoreBackup(backupPath).timeout(
          const Duration(seconds: 30),
        );
      } finally {
        timer.cancel();
        stopwatch.stop();
        if (AppDatabase.isInitialized) {
          await AppDatabase.instance.close();
        }
      }

      expect(stopwatch.elapsed, lessThan(const Duration(seconds: 20)));
      expect(
        mainIsolateTicks,
        greaterThan(5),
        reason: 'Restore should yield to the main isolate during extraction.',
      );
      expect(await mutatedFile.length(), largeFileSize);
      expect(
        await mutatedFile.openRead(0, 64).expand((bytes) => bytes).toList(),
        _deterministicBytes(length: 64, seed: 1),
      );
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  test(
    'createBackup includes rows that were only in the WAL, and restore drops sidecars',
    () async {
      await AppDatabase.init('backup-service-user');
      final database = AppDatabase.instance;
      await database.customStatement('PRAGMA wal_autocheckpoint=0;');
      await database.customStatement('PRAGMA wal_checkpoint(TRUNCATE);');
      await database.customStatement(
        "INSERT INTO kv_store (key, value, bucket, updated_at) VALUES ('wal_probe', 'kept', NULL, 1)",
      );

      File? liveDb;
      await for (final entity in tempDir.list(recursive: true)) {
        if (entity is File &&
            p.basename(entity.path) ==
                'memex_local_backup-service-user.sqlite') {
          liveDb = entity;
        }
      }
      expect(liveDb, isNotNull);

      final outputDir = Directory(p.join(tempDir.path, 'WalBackups'));
      final backupPath = await BackupService.createBackup(
        outputDirectory: outputDir.path,
      );

      final archive = ZipDecoder().decodeBytes(
        await File(backupPath).readAsBytes(),
      );
      final archivedDb = archive.files.firstWhere(
        (file) => file.name == 'db/memex_local_backup-service-user.sqlite',
      );
      final extracted = File(p.join(tempDir.path, 'extracted-no-wal.sqlite'));
      await extracted.writeAsBytes(archivedDb.content);
      final opened = sqlite3.open(extracted.path);
      try {
        final rows = opened.select(
          "SELECT value FROM kv_store WHERE key = 'wal_probe'",
        );
        expect(rows, hasLength(1));
        expect(rows.single['value'], 'kept');
      } finally {
        opened.dispose();
      }

      await database.close();
      final walFile = File('${liveDb!.path}-wal');
      final shmFile = File('${liveDb.path}-shm');
      await walFile.writeAsBytes([1, 2, 3, 4]);
      await shmFile.writeAsBytes([5]);

      try {
        await BackupService.restoreBackup(backupPath);
        // Opening the restored database creates a fresh WAL. The stale bytes
        // written before restore must not still be there.
        expect(await _fileBytes(walFile), isNot(<int>[1, 2, 3, 4]));
        expect(await _fileBytes(shmFile), isNot(<int>[5]));
        final rows = await AppDatabase.instance
            .customSelect(
              "SELECT value FROM kv_store WHERE key = 'wal_probe'",
            )
            .get();
        expect(rows.single.data['value'], 'kept');
      } finally {
        if (AppDatabase.isInitialized) {
          await AppDatabase.instance.close();
        }
      }
    },
  );

  group('inspectBackup', () {
    test('reads backup manifest metadata', () async {
      final file = await _writeBackup(
        tempDir,
        'backup.memex',
        manifest: {
          'format': 'memex.backup',
          'backupSchemaVersion': BackupService.currentBackupSchemaVersion,
          'createdAt': '2026-05-15T00:00:00.000Z',
          'appVersion': '1.0.30',
          'buildNumber': '113',
          'flavor': 'globalEarly',
          'platform': 'android',
        },
      );

      final info = await BackupService.inspectBackup(file.path);

      expect(info.isLegacy, isFalse);
      expect(info.manifest?.appVersion, '1.0.30');
      expect(info.manifest?.buildNumber, '113');
      expect(info.manifest?.flavor, 'globalEarly');
    });

    test('accepts legacy backup without manifest', () async {
      final file = await _writeBackup(tempDir, 'legacy.memex');

      final info = await BackupService.inspectBackup(file.path);

      expect(info.isLegacy, isTrue);
      expect(info.manifest, isNull);
    });

    test('rejects newer backup schema', () async {
      final file = await _writeBackup(
        tempDir,
        'newer.memex',
        manifest: {
          'format': 'memex.backup',
          'backupSchemaVersion': BackupService.currentBackupSchemaVersion + 1,
          'createdAt': '2026-05-15T00:00:00.000Z',
        },
      );

      expect(
        () => BackupService.inspectBackup(file.path),
        throwsA(isA<UnsupportedBackupVersionException>()),
      );
    });

    test('rejects non-backup extension', () async {
      final file = await _writeBackup(tempDir, 'backup.txt');

      expect(
        () => BackupService.inspectBackup(file.path),
        throwsA(isA<InvalidBackupFileException>()),
      );
    });

    test('rejects zip without backup markers', () async {
      final archive = Archive()
        ..addFile(ArchiveFile('notes.txt', 5, utf8.encode('hello')));
      final file = File('${tempDir.path}/random.memex');
      await file.writeAsBytes(ZipEncoder().encode(archive));

      expect(
        () => BackupService.inspectBackup(file.path),
        throwsA(isA<InvalidBackupFileException>()),
      );
    });
  });

  test('a failed restore puts replaced workspace files back', () async {
    final workspace = Directory(p.join(tempDir.path, 'workspace'));
    final staging = Directory(p.join(tempDir.path, 'staging', 'workspace'));
    final dbStaging = Directory(p.join(tempDir.path, 'staging', 'db'));
    await File(p.join(workspace.path, 'note.md'))
        .create(recursive: true)
        .then((file) => file.writeAsString('current'));
    await File(p.join(workspace.path, 'keep.md')).writeAsString('keep');
    await File(p.join(staging.path, 'note.md'))
        .create(recursive: true)
        .then((file) => file.writeAsString('archive'));
    await File(p.join(staging.path, 'keep.md')).writeAsString('archive-keep');
    await File(p.join(staging.path, 'extra.md')).writeAsString('new');
    await dbStaging.create(recursive: true);

    await expectLater(
      BackupService.applyStagedBackupRestoreForTesting(
        stagingWorkspacePath: staging.path,
        stagingDbPath: dbStaging.path,
        workspacePath: workspace.path,
        appDocumentsPath: tempDir.path,
        appSupportPath: tempDir.path,
        dataRoot: tempDir.path,
        failAfterMutations: 1,
      ),
      throwsA(isA<StateError>()),
    );

    expect(
      await File(p.join(workspace.path, 'note.md')).readAsString(),
      'current',
    );
    expect(
      await File(p.join(workspace.path, 'keep.md')).readAsString(),
      'keep',
    );
    expect(await File(p.join(workspace.path, 'extra.md')).exists(), isFalse);
    expect(
      await Directory(p.join(tempDir.path, '.memex_restore_journal')).exists(),
      isFalse,
    );
  });

  test('rollback removes directories created for incoming workspace files',
      () async {
    final workspace = Directory(p.join(tempDir.path, 'workspace'));
    final staging = Directory(p.join(tempDir.path, 'staging', 'workspace'));
    final dbStaging = Directory(p.join(tempDir.path, 'staging', 'db'));
    await File(p.join(workspace.path, 'stale.md'))
        .create(recursive: true)
        .then((file) => file.writeAsString('keep'));
    await File(p.join(staging.path, 'new', 'nested', 'note.md'))
        .create(recursive: true)
        .then((file) => file.writeAsString('incoming'));
    await dbStaging.create(recursive: true);

    await expectLater(
      BackupService.applyStagedBackupRestoreForTesting(
        stagingWorkspacePath: staging.path,
        stagingDbPath: dbStaging.path,
        workspacePath: workspace.path,
        appDocumentsPath: tempDir.path,
        appSupportPath: tempDir.path,
        dataRoot: tempDir.path,
        failAfterMutations: 1,
      ),
      throwsStateError,
    );

    expect(await Directory(p.join(workspace.path, 'new')).exists(), isFalse);
    expect(
      await File(p.join(workspace.path, 'stale.md')).readAsString(),
      'keep',
    );
  });

  test('startup recovery removes directories created before an interruption',
      () async {
    final workspace = Directory(p.join(tempDir.path, 'workspace'));
    final staging = Directory(p.join(tempDir.path, 'staging', 'workspace'));
    final dbStaging = Directory(p.join(tempDir.path, 'staging', 'db'));
    await File(p.join(workspace.path, 'stale.md'))
        .create(recursive: true)
        .then((file) => file.writeAsString('keep'));
    await File(p.join(staging.path, 'new', 'nested', 'note.md'))
        .create(recursive: true)
        .then((file) => file.writeAsString('incoming'));
    await dbStaging.create(recursive: true);

    await expectLater(
      BackupService.applyStagedBackupRestoreForTesting(
        stagingWorkspacePath: staging.path,
        stagingDbPath: dbStaging.path,
        workspacePath: workspace.path,
        appDocumentsPath: tempDir.path,
        appSupportPath: tempDir.path,
        dataRoot: tempDir.path,
        failAfterMutations: 1,
        recoverOnFailure: false,
      ),
      throwsStateError,
    );
    expect(await Directory(p.join(workspace.path, 'new')).exists(), isTrue);

    await BackupService.recoverInterruptedRestore();

    expect(await Directory(p.join(workspace.path, 'new')).exists(), isFalse);
    expect(
      await File(p.join(workspace.path, 'stale.md')).readAsString(),
      'keep',
    );
  });

  test('rollback rejects a journal step outside the recorded targets',
      () async {
    final note = File(p.join(tempDir.path, 'live', 'note.md'));
    await note.create(recursive: true);
    await note.writeAsString('before');
    final source = File(p.join(tempDir.path, 'incoming.md'));
    await source.writeAsString('after');
    await BackupService.leaveInterruptedReplaceForTesting(
        sourcePath: source.path, targetPath: note.path);
    final unrelated = File(p.join(tempDir.path, 'unrelated.md'));
    await unrelated.writeAsString('keep');
    await File(p.join(tempDir.path, '.memex_restore_journal', 'steps.jsonl'))
        .writeAsString(
            '${jsonEncode({'op': 'create', 'path': unrelated.path})}\n',
            mode: FileMode.append,
            flush: true);
    await expectLater(
        BackupService.recoverInterruptedRestore(), throwsFormatException);
    expect(await unrelated.readAsString(), 'keep');
  });

  test('startup rolls back a restore that died before it committed', () async {
    final note = File(p.join(tempDir.path, 'live', 'note.md'));
    await note.create(recursive: true);
    await note.writeAsString('current');
    final source = File(p.join(tempDir.path, 'incoming.md'));
    await source.writeAsString('archive');

    await BackupService.leaveInterruptedReplaceForTesting(
      sourcePath: source.path,
      targetPath: note.path,
    );
    expect(await note.readAsString(), 'archive');

    await File(p.join(tempDir.path, '.memex_restore_journal', 'steps.jsonl'))
        .writeAsString('{"op":', mode: FileMode.append, flush: true);
    await BackupService.recoverInterruptedRestore();
    expect(await note.readAsString(), 'current');
    expect(
      await Directory(p.join(tempDir.path, '.memex_restore_journal')).exists(),
      isFalse,
    );
  });
}

Future<List<int>> _fileBytes(File file) async {
  if (!await file.exists()) return const [];
  return file.readAsBytes();
}

void _mockPathProviderChannel(String rootPath) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    (call) async {
      switch (call.method) {
        case 'getTemporaryDirectory':
        case 'getApplicationDocumentsDirectory':
        case 'getApplicationSupportDirectory':
        case 'getExternalStorageDirectory':
          return rootPath;
        case 'getExternalStorageDirectories':
          return <String>[rootPath];
      }
      return null;
    },
  );
}

void _clearPathProviderChannelMock() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('plugins.flutter.io/path_provider'),
    null,
  );
}

void _mockBackupStorageChannel(
  Future<dynamic> Function(MethodCall call) handler,
) {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('com.memexlab.memex/backup_storage'),
    handler,
  );
}

void _clearBackupStorageChannelMock() {
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .setMockMethodCallHandler(
    const MethodChannel('com.memexlab.memex/backup_storage'),
    null,
  );
}

class FakePathProviderPlatform extends PathProviderPlatform
    with MockPlatformInterfaceMixin {
  final String rootPath;

  FakePathProviderPlatform(this.rootPath);

  @override
  Future<String?> getTemporaryPath() async => rootPath;

  @override
  Future<String?> getApplicationSupportPath() async => rootPath;

  @override
  Future<String?> getApplicationDocumentsPath() async => rootPath;

  @override
  Future<String?> getExternalStoragePath() async => rootPath;
}

Future<File> _writeBackup(
  Directory tempDir,
  String fileName, {
  Map<String, dynamic>? manifest,
}) async {
  final archive = Archive();
  if (manifest != null) {
    final manifestBytes = utf8.encode(jsonEncode(manifest));
    archive.addFile(
      ArchiveFile('manifest.json', manifestBytes.length, manifestBytes),
    );
  }
  final settingsBytes = utf8.encode(jsonEncode({'userId': 'test-user'}));
  archive.addFile(
    ArchiveFile('settings.json', settingsBytes.length, settingsBytes),
  );

  final file = File('${tempDir.path}/$fileName');
  await file.writeAsBytes(ZipEncoder().encode(archive));
  return file;
}

Future<File> _writeStoredBackupFile(
  Directory backupDir,
  String fileName, {
  required DateTime modified,
  int sizeBytes = 1,
}) async {
  final file = File(p.join(backupDir.path, fileName));
  await file.writeAsBytes(List<int>.filled(sizeBytes, 1));
  await file.setLastModified(modified);
  return file;
}

Future<Set<String>> _storedBackupNames(Directory backupDir) async {
  return backupDir
      .list()
      .where((entity) => entity is File && entity.path.endsWith('.memex'))
      .map((entity) => p.basename(entity.path))
      .toSet();
}

Future<void> _writeDeterministicBinaryFile(
  File file, {
  required int sizeBytes,
  required int seed,
}) async {
  await file.parent.create(recursive: true);
  final sink = file.openWrite();
  var remaining = sizeBytes;
  var state = seed;

  while (remaining > 0) {
    final chunkLength = remaining < 64 * 1024 ? remaining : 64 * 1024;
    final chunk = _deterministicBytes(
      length: chunkLength,
      seed: state,
      nextState: (value) => state = value,
    );
    sink.add(chunk);
    remaining -= chunkLength;
  }

  await sink.close();
}

List<int> _deterministicBytes({
  required int length,
  required int seed,
  void Function(int value)? nextState,
}) {
  var state = seed;
  final bytes = List<int>.filled(length, 0);
  for (var i = 0; i < bytes.length; i += 1) {
    state = (state * 1103515245 + 12345) & 0x7fffffff;
    bytes[i] = state & 0xff;
  }
  nextState?.call(state);
  return bytes;
}

Future<String> _sha256File(File file) async {
  final digest = await sha256.bind(file.openRead()).first;
  return digest.toString();
}
