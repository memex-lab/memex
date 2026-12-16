import 'package:memex/data/services/chat_session_storage.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/hydrated_card_cache.dart';
import 'package:memex/data/services/local_task_executor.dart';
import 'package:memex/utils/logger.dart';
import 'package:memex/utils/user_storage.dart';

/// Applies a workspace root change as one recoverable storage operation.
class WorkspaceStorageService {
  WorkspaceStorageService._();

  static final WorkspaceStorageService instance = WorkspaceStorageService._();

  final _logger = getLogger('WorkspaceStorageService');

  Future<void> apply({
    required String? userId,
    StorageLocation? location,
    String? customPath,
    Duration waitTimeout = const Duration(seconds: 30),
  }) async {
    final executor = LocalTaskExecutor.instance;
    final restartExecutor =
        executor.isRunning && userId != null && userId.isNotEmpty;
    final previousLocation = userId == null || location == null
        ? null
        : await UserStorage.getWorkspaceStorageLocation(userId);
    final previousCustomPath = previousLocation == StorageLocation.custom
        ? await UserStorage.getCustomDataRootPath(userId!)
        : null;

    if (executor.isRunning || executor.hasInFlightHandlers) {
      await executor.stopAndWaitForActiveTasks(timeout: waitTimeout);
    }
    if (await UserStorage.getUserId() != userId) {
      throw StateError('Active account changed before storage switch');
    }

    final oldRoot = FileSystemService.isInitialized
        ? FileSystemService.instance.dataRoot
        : null;
    try {
      if (location != null && userId != null) {
        await UserStorage.setWorkspaceStorage(
          userId,
          location,
          customPath: customPath,
        );
      }
      if (userId != null) HydratedCardCache.instance.clearUser(userId);
      await _abandonCardCacheRebuild();
      final dataRoot = await UserStorage.resolveDataRoot(userId);
      await FileSystemService.init(dataRoot);
      if (userId != null && userId.isNotEmpty) {
        await ChatSessionStorage.instance.ensureMigrated(userId);
        try {
          await FileSystemService.instance.rebuildCardCache(userId);
        } catch (error) {
          if (location != null) rethrow;
          _logger.warning(
            'Failed to rebuild cache after storage switch: $error',
          );
        }
      }
    } catch (_) {
      if (previousLocation != null && userId != null) {
        await UserStorage.setWorkspaceStorage(
          userId,
          previousLocation,
          customPath: previousCustomPath,
        );
      }
      if (oldRoot != null && FileSystemService.instance.dataRoot != oldRoot) {
        await FileSystemService.init(oldRoot);
        if (userId != null) {
          await FileSystemService.instance.rebuildCardCache(userId);
        }
      }
      rethrow;
    } finally {
      if (restartExecutor && !executor.isRunning) {
        await executor.start(userId: userId);
      }
    }
  }

  Future<void> _abandonCardCacheRebuild() async {
    if (!FileSystemService.isInitialized) return;
    final files = FileSystemService.instance;
    files.abandonCardCacheRebuild();
    await files.waitForCardCacheRebuild();
  }
}
