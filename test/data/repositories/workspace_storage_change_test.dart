import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/local_asset_server.dart';
import 'package:memex/data/services/local_task_executor.dart';
import 'package:memex/db/app_database.dart';
import 'package:memex/utils/user_storage.dart';
// ignore: depend_on_referenced_packages
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/workspace_test_paths.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('storage switch and account changes wait for active writes in order',
      () async {
    final appRoot = await Directory.systemTemp.createTemp('memex-storage-app');
    final customRoot =
        await Directory.systemTemp.createTemp('memex-storage-custom');
    final previousPaths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = WorkspaceTestPaths(appRoot.path);
    addTearDown(() async {
      await LocalTaskExecutor.instance.stop();
      if (AppDatabase.isInitialized) await AppDatabase.closeCurrent();
      await LocalAssetServer.stopServer();
      PathProviderPlatform.instance = previousPaths;
      for (final root in [appRoot, customRoot]) {
        if (await root.exists()) await root.delete(recursive: true);
      }
    });

    SharedPreferences.setMockInitialValues({'language': 'en'});
    await UserStorage.initL10n();
    const user = 'storage-user';
    await UserStorage.saveUser(user);
    final router = MemexRouter();
    await router.ensureInitialized().timeout(const Duration(seconds: 15));
    expect(FileSystemService.instance.dataRoot, appRoot.path);
    final executor = LocalTaskExecutor.instance;

    final started = Completer<void>();
    final release = Completer<void>();
    executor.registerHandler('hold_storage_write', (owner, _, __) async {
      started.complete();
      await release.future;
      final marker =
          File('${FileSystemService.instance.dataRoot}/hold-write.txt');
      await marker.writeAsString(owner);
    });
    await executor.enqueueTask(
      userId: user,
      taskType: 'hold_storage_write',
      payload: const {},
    );
    await started.future.timeout(const Duration(seconds: 10));
    // started.complete() resumes this test before the handler reaches its
    // wait. Yield once so the task is actually parked.
    await Future<void>.delayed(Duration.zero);

    final wasRunning = executor.isRunning;
    await expectLater(
        router.applyWorkspaceStorageChange(
            expectedUserId: user,
            location: StorageLocation.custom,
            customPath: customRoot.path,
            waitTimeout: const Duration(milliseconds: 30)),
        throwsStateError);
    expect(await UserStorage.resolveDataRoot(user), appRoot.path);
    expect(FileSystemService.instance.dataRoot, appRoot.path);
    expect(executor.isRunning, wasRunning);

    final switching = router.applyWorkspaceStorageChange(
        expectedUserId: user,
        location: StorageLocation.custom,
        customPath: customRoot.path);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(FileSystemService.instance.dataRoot, appRoot.path);

    release.complete();
    await switching.timeout(const Duration(seconds: 15));

    expect(FileSystemService.instance.dataRoot, customRoot.path);
    expect(await File('${appRoot.path}/hold-write.txt').readAsString(), user);
    expect(await File('${customRoot.path}/hold-write.txt').exists(), isFalse);

    final logoutWriteStarted = Completer<void>();
    final releaseLogoutWrite = Completer<void>();
    executor.registerHandler('hold_logout_write', (owner, _, __) async {
      logoutWriteStarted.complete();
      await releaseLogoutWrite.future;
      await File('${FileSystemService.instance.dataRoot}/logout-write.txt')
          .writeAsString(owner);
    });
    await executor.enqueueTask(
      userId: user,
      taskType: 'hold_logout_write',
      payload: const {},
    );
    await logoutWriteStarted.future.timeout(const Duration(seconds: 10));
    await Future<void>.delayed(Duration.zero);

    final switchBack = router.applyWorkspaceStorageChange(
      expectedUserId: user,
      location: StorageLocation.app,
      waitTimeout: const Duration(milliseconds: 30),
    );
    var logoutCompleted = false;
    final logout = router.changeLocalUser(null).whenComplete(() {
      logoutCompleted = true;
    });
    await expectLater(switchBack, throwsStateError);
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(logoutCompleted, isFalse);
    expect(await UserStorage.getUserId(), user);
    expect(FileSystemService.instance.dataRoot, customRoot.path);

    releaseLogoutWrite.complete();
    await logout.timeout(const Duration(seconds: 15));

    expect(await UserStorage.getUserId(), isNull);
    expect(executor.isRunning, isFalse);
    expect(FileSystemService.instance.dataRoot, customRoot.path);
    expect(
      await File('${customRoot.path}/logout-write.txt').readAsString(),
      user,
    );
    expect(await File('${appRoot.path}/logout-write.txt').exists(), isFalse);

    const nextUser = 'next-storage-user';
    await UserStorage.saveUser(nextUser);
    await expectLater(
      router.applyWorkspaceStorageChange(
        expectedUserId: user,
        location: StorageLocation.custom,
        customPath: customRoot.path,
      ),
      throwsStateError,
    );
    expect(
      await UserStorage.getWorkspaceStorageLocation(nextUser),
      StorageLocation.app,
    );
    expect(FileSystemService.instance.dataRoot, customRoot.path);
  });
}
