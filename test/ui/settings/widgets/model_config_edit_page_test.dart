import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/config/app_flavor.dart';
import 'package:memex/domain/models/llm_config.dart';
import 'package:memex/l10n/app_localizations.dart';
import 'package:memex/ui/settings/widgets/model_config_edit_page.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    AppFlavor.init('global');
    SharedPreferences.setMockInitialValues({});
    await UserStorage.initL10n();
  });

  Widget buildTestableWidget(Widget child) {
    return MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: child,
    );
  }

  group('ModelConfigEditPage duplicate mode', () {
    const sourceConfig = LLMConfig(
      key: 'source-config',
      type: LLMConfig.typeChatCompletion,
      modelId: 'gpt-5.4',
      apiKey: 'sk-test',
      baseUrl: 'https://api.openai.com/v1',
      proxyUrl: 'http://127.0.0.1:7890',
      extra: {'reasoning_effort': 'medium'},
      temperature: 0.7,
      maxTokens: 4096,
      topP: 0.9,
    );

    testWidgets(
        'shows "Duplicate Configuration" title when duplicateSource is provided',
        (tester) async {
      await tester.pumpWidget(
        buildTestableWidget(
          const ModelConfigEditPage(duplicateSource: sourceConfig),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Duplicate Configuration'), findsOneWidget);
    });

    testWidgets('pre-fills fields from duplicateSource', (tester) async {
      await tester.pumpWidget(
        buildTestableWidget(
          const ModelConfigEditPage(duplicateSource: sourceConfig),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      // Basic fields are visible on page load
      expect(find.text('source-config'), findsOneWidget);
      expect(find.text('gpt-5.4'), findsOneWidget);
      expect(find.text('sk-test'), findsOneWidget);
      expect(find.text('https://api.openai.com/v1'), findsOneWidget);
      // Advanced fields (proxy, temperature, maxTokens, topP, extra)
      // are inside a collapsed ExpansionTile and not checked here.
    });

    testWidgets('saves duplicate config with unique key', (tester) async {
      // Pre-populate storage with a default config and a custom config
      final defaultConfig = LLMConfig.createDefaultClientConfig();
      const customConfig = LLMConfig(
        key: 'myconfig',
        type: LLMConfig.typeChatCompletion,
        modelId: 'gpt-4o',
        apiKey: 'sk-real-key',
        baseUrl: 'https://custom.example.com/v1',
        proxyUrl: 'http://proxy.example.com:8080',
      );
      await UserStorage.saveLLMConfigs([defaultConfig, customConfig]);
      await UserStorage.saveLLMConsent(
        true,
        providerType: LLMConfig.typeChatCompletion,
      );

      // Simulate what ModelConfigListPage._duplicateConfig does:
      // generate a unique key before passing to edit page
      final duplicatedConfig = customConfig.duplicate(
        existingKeys: [defaultConfig.key, customConfig.key],
      );

      await tester.pumpWidget(
        buildTestableWidget(
          ModelConfigEditPage(duplicateSource: duplicatedConfig),
        ),
      );
      await tester.pump();

      expect(
          find.descendant(
            of: find.byKey(const ValueKey('model_config_bottom_save_button')),
            matching: find.text('Save'),
          ),
          findsOneWidget);
      // Tap save — duplicate config should be added
      await tester.tap(find.byIcon(Icons.save));
      await tester.pump(const Duration(milliseconds: 500));

      // Verify storage now has 3 configs: default + myconfig + myconfig_copy
      final configs = await UserStorage.getLLMConfigs();
      expect(configs.length, 3);
      expect(configs.any((c) => c.key == 'myconfig'), isTrue);
      expect(configs.any((c) => c.key == 'myconfig_copy'), isTrue);

      // Verify duplicated config preserves original values
      final duplicated = configs.firstWhere((c) => c.key == 'myconfig_copy');
      expect(duplicated.type, customConfig.type);
      expect(duplicated.modelId, customConfig.modelId);
      expect(duplicated.apiKey, customConfig.apiKey);
      expect(duplicated.baseUrl, customConfig.baseUrl);
      expect(duplicated.proxyUrl, customConfig.proxyUrl);
    });

    testWidgets('increments counter when duplicate key already exists',
        (tester) async {
      final defaultConfig = LLMConfig.createDefaultClientConfig();
      const customConfig = LLMConfig(
        key: 'myconfig',
        type: LLMConfig.typeChatCompletion,
        modelId: 'gpt-4o',
        apiKey: 'sk-real-key',
        baseUrl: 'https://custom.example.com/v1',
      );
      const existingCopy = LLMConfig(
        key: 'myconfig_copy',
        type: LLMConfig.typeChatCompletion,
        modelId: 'gpt-4o-mini',
        apiKey: 'sk-other',
        baseUrl: 'https://other.example.com/v1',
      );
      await UserStorage.saveLLMConfigs(
          [defaultConfig, customConfig, existingCopy]);
      await UserStorage.saveLLMConsent(
        true,
        providerType: LLMConfig.typeChatCompletion,
      );

      // Simulate what ModelConfigListPage._duplicateConfig does:
      // generate a unique key before passing to edit page
      final duplicatedConfig = customConfig.duplicate(
        existingKeys: [defaultConfig.key, customConfig.key, existingCopy.key],
      );

      await tester.pumpWidget(
        buildTestableWidget(
          ModelConfigEditPage(duplicateSource: duplicatedConfig),
        ),
      );
      await tester.pump();

      await tester.tap(find.byIcon(Icons.save));
      await tester.pump(const Duration(milliseconds: 500));

      final configs = await UserStorage.getLLMConfigs();
      expect(configs.length, 4);
      expect(configs.any((c) => c.key == 'myconfig_copy_2'), isTrue);
    });
  });

  group('ModelConfigEditPage provider selection', () {
    testWidgets('renders DeepSeek configuration with official defaults',
        (tester) async {
      AppFlavor.init('global');
      const deepSeekConfig = LLMConfig(
        key: 'deepseek',
        type: LLMConfig.typeDeepSeek,
        modelId: 'deepseek-v4-flash',
        apiKey: 'sk-test',
        baseUrl: 'https://api.deepseek.com',
      );

      await tester.pumpWidget(
        buildTestableWidget(
          const ModelConfigEditPage(duplicateSource: deepSeekConfig),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.textContaining('DeepSeek'), findsWidgets);
      expect(find.text('https://api.deepseek.com'), findsOneWidget);
      expect(find.text('deepseek-v4-flash'), findsOneWidget);
    });
  });

  group('ModelConfigEditPage AI/ML API', () {
    const aimlConfig = LLMConfig(
      key: '',
      type: LLMConfig.typeAimlApi,
      modelId: 'anthropic/claude-sonnet-5.5',
      apiKey: 'test-key',
      baseUrl: 'https://api.aimlapi.com/v1',
    );

    testWidgets('shows AI/ML API as the selected provider', (tester) async {
      AppFlavor.init('global');
      await tester.pumpWidget(
        buildTestableWidget(
          const ModelConfigEditPage(duplicateSource: aimlConfig),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('AI/ML API'), findsWidgets);
      expect(find.text('https://api.aimlapi.com/v1'), findsOneWidget);
      expect(find.text('anthropic/claude-sonnet-5.5'), findsOneWidget);
    });

    testWidgets('saves with an aimlapi config key', (tester) async {
      AppFlavor.init('global');
      await UserStorage.saveLLMConfigs([LLMConfig.createDefaultClientConfig()]);
      await UserStorage.saveLLMConsent(
        true,
        providerType: LLMConfig.typeAimlApi,
      );

      await tester.pumpWidget(
        buildTestableWidget(
          const ModelConfigEditPage(
            duplicateSource: aimlConfig,
            simpleSetupMode: true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));
      await tester.tap(
        find.byKey(const ValueKey('model_config_bottom_save_button')),
      );
      await tester.pumpAndSettle();

      final configs = await UserStorage.getLLMConfigs();
      final saved = configs.firstWhere(
        (config) => config.type == LLMConfig.typeAimlApi,
      );
      expect(saved.key, 'aimlapi');
      expect(saved.baseUrl, 'https://api.aimlapi.com/v1');
    });
  });

  group('ModelConfigEditPage simple setup mode', () {
    testWidgets('hides the internal key and generates one when saved', (
      tester,
    ) async {
      final defaultConfig = LLMConfig.createDefaultClientConfig();
      const setupConfig = LLMConfig(
        key: '',
        type: LLMConfig.typeDeepSeek,
        modelId: 'deepseek-v4-flash',
        apiKey: 'sk-test',
        baseUrl: 'https://api.deepseek.com',
      );
      await UserStorage.saveLLMConfigs([defaultConfig]);
      await UserStorage.saveLLMConsent(
        true,
        providerType: LLMConfig.typeDeepSeek,
      );

      await tester.pumpWidget(
        buildTestableWidget(
          const ModelConfigEditPage(
            duplicateSource: setupConfig,
            simpleSetupMode: true,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text(UserStorage.l10n.keyIdLabel), findsNothing);
      expect(find.text(UserStorage.l10n.baseUrlLabel), findsNothing);
      expect(find.byIcon(Icons.save), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('model_config_bottom_save_button')),
      );
      await tester.pumpAndSettle();

      final configs = await UserStorage.getLLMConfigs();
      final savedConfig = configs.firstWhere(
        (config) => config.type == LLMConfig.typeDeepSeek,
      );
      expect(savedConfig.key, 'deepseek');
    });
  });
}
