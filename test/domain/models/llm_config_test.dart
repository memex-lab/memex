import 'package:flutter_test/flutter_test.dart';
import 'package:memex/config/app_flavor.dart';
import 'package:memex/domain/models/llm_config.dart';
import 'package:memex/domain/models/task_exceptions.dart';

void main() {
  group('LLMConfig.duplicate', () {
    const baseConfig = LLMConfig(
      key: 'my-config',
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

    test('creates copy with "_copy" suffix when no conflict', () {
      final duplicated = baseConfig.duplicate(existingKeys: ['other-config']);

      expect(duplicated.key, 'my-config_copy');
      expect(duplicated.type, baseConfig.type);
      expect(duplicated.modelId, baseConfig.modelId);
      expect(duplicated.apiKey, baseConfig.apiKey);
      expect(duplicated.baseUrl, baseConfig.baseUrl);
      expect(duplicated.proxyUrl, baseConfig.proxyUrl);
      expect(duplicated.extra, baseConfig.extra);
      expect(duplicated.temperature, baseConfig.temperature);
      expect(duplicated.maxTokens, baseConfig.maxTokens);
      expect(duplicated.topP, baseConfig.topP);
    });

    test('appends _copy_2 when "_copy" already exists', () {
      final duplicated = baseConfig.duplicate(
        existingKeys: ['my-config_copy'],
      );
      expect(duplicated.key, 'my-config_copy_2');
    });

    test('increments counter until unique key is found', () {
      final duplicated = baseConfig.duplicate(
        existingKeys: [
          'my-config_copy',
          'my-config_copy_2',
          'my-config_copy_3',
        ],
      );
      expect(duplicated.key, 'my-config_copy_4');
    });

    test('does not modify the original config', () {
      final duplicated = baseConfig.duplicate(existingKeys: []);
      expect(baseConfig.key, 'my-config');
      expect(duplicated.key, isNot(baseConfig.key));
    });

    test('handles keys with special characters gracefully', () {
      const config = LLMConfig(
        key: 'config-v1.2_test',
        type: LLMConfig.typeKimi,
        modelId: 'kimi-k2.5',
        apiKey: 'key',
        baseUrl: 'https://api.moonshot.cn/v1',
      );
      final duplicated = config.duplicate(existingKeys: []);
      expect(duplicated.key, 'config-v1.2_test_copy');
    });
  });

  group('DeepSeek provider', () {
    test('uses official OpenAI-compatible API defaults', () {
      expect(LLMConfig.typeDeepSeek, 'deepseek');
      expect(LLMConfig.providerDisplayName(LLMConfig.typeDeepSeek), 'DeepSeek');
      expect(LLMConfig.displayName(LLMConfig.typeDeepSeek), 'DeepSeek');
      expect(
        LLMConfig.underlyingClientType(LLMConfig.typeDeepSeek),
        LLMConfig.typeChatCompletion,
      );
      expect(
        LLMConfig.defaultBaseUrl(LLMConfig.typeDeepSeek),
        'https://api.deepseek.com',
      );
      expect(LLMConfig.supportsModelListing(LLMConfig.typeDeepSeek), isTrue);
      expect(
        LLMConfig.modelsEndpoint(
          LLMConfig.typeDeepSeek,
          'https://api.deepseek.com',
        ),
        'https://api.deepseek.com/models',
      );
    });

    test('recommends current official model IDs', () {
      expect(LLMConfig.recommendedModels(LLMConfig.typeDeepSeek), [
        'deepseek-v4-flash',
        'deepseek-v4-pro',
      ]);
      expect(LLMConfig.featuredModels(LLMConfig.typeDeepSeek), {
        'deepseek-v4-flash',
        'deepseek-v4-pro',
      });
    });

    test('requires an API key and base URL', () {
      const validConfig = LLMConfig(
        key: 'deepseek',
        type: LLMConfig.typeDeepSeek,
        modelId: 'deepseek-v4-flash',
        apiKey: 'sk-test',
        baseUrl: 'https://api.deepseek.com',
      );

      expect(validConfig.isValid, isTrue);
      expect(validConfig.configurationProblem, isNull);
      expect(validConfig.copyWith(apiKey: '').isValid, isFalse);
      expect(
        validConfig.copyWith(apiKey: '').configurationProblem,
        InvalidModelConfigReason.emptyApiKey,
      );
      expect(validConfig.copyWith(baseUrl: '').isValid, isFalse);
      expect(
        validConfig.copyWith(modelId: '').configurationProblem,
        InvalidModelConfigReason.notConfigured,
      );
    });
  });

  group('current model recommendations', () {
    test('uses the canonical GPT-5.6 Sol ID for new global configurations', () {
      AppFlavor.init('global');

      expect(LLMConfig.createDefaultClientConfig().modelId, 'gpt-5.6-sol');
      expect(
        LLMConfig.recommendedModels(LLMConfig.typeChatCompletion).take(3),
        ['gpt-5.6-sol', 'gpt-5.6-terra', 'gpt-5.6-luna'],
      );
      expect(
        LLMConfig.featuredModels(LLMConfig.typeResponses),
        containsAll(['gpt-5.6-sol', 'gpt-5.6-terra', 'gpt-5.6-luna']),
      );
    });

    test('keeps OpenAI recommendations current and endpoint-specific', () {
      final chatModels = LLMConfig.recommendedModels(
        LLMConfig.typeChatCompletion,
      );
      final responseModels = LLMConfig.recommendedModels(
        LLMConfig.typeResponses,
      );

      expect(chatModels, [
        'gpt-5.6-sol',
        'gpt-5.6-terra',
        'gpt-5.6-luna',
        'gpt-5.5',
      ]);
      expect(responseModels, [...chatModels, 'gpt-5.5-pro']);
      expect(chatModels, isNot(contains('gpt-5.5-pro')));
      expect(
        [...chatModels, ...responseModels],
        isNot(contains(startsWith('gpt-5.4'))),
      );
    });

    test('includes the latest frontier models for hosted providers', () {
      final expectedFirstModel = <String, String>{
        LLMConfig.typeClaude: 'claude-fable-5',
        LLMConfig.typeBedrockClaude: 'anthropic.claude-fable-5',
        LLMConfig.typeGemini: 'gemini-3.6-flash',
        LLMConfig.typeKimi: 'kimi-k3',
        LLMConfig.typeQwen: 'qwen3.8-max',
        LLMConfig.typeSeed: 'doubao-seed-2-0-pro-260215',
        LLMConfig.typeZhipu: 'glm-5.2',
        LLMConfig.typeDeepSeek: 'deepseek-v4-flash',
        LLMConfig.typeMinimax: 'MiniMax-M3',
        LLMConfig.typeMimo: 'mimo-v2.5-pro',
        LLMConfig.typeOpenRouter: 'anthropic/claude-fable-5',
        LLMConfig.typeOllama: 'qwen3.5:9b',
      };

      for (final entry in expectedFirstModel.entries) {
        expect(
          LLMConfig.recommendedModels(entry.key).first,
          entry.value,
          reason: '${entry.key} should lead with its current recommendation',
        );
        expect(
          LLMConfig.featuredModels(entry.key),
          contains(entry.value),
          reason: '${entry.key} should badge its current recommendation',
        );
      }
    });

    test('recognizes multimodal models added to the recommendations', () {
      const multimodalModels = <(String, String)>[
        (LLMConfig.typeClaude, 'claude-fable-5'),
        (LLMConfig.typeKimi, 'kimi-k3'),
        (LLMConfig.typeQwen, 'qwen3.8-max'),
        (LLMConfig.typeSeed, 'doubao-seed-2-0-pro-260215'),
        (LLMConfig.typeMinimax, 'MiniMax-M3'),
        (LLMConfig.typeMimo, 'mimo-v2.5'),
        (LLMConfig.typeOllama, 'gemma4:12b'),
      ];

      for (final (provider, model) in multimodalModels) {
        expect(
          LLMConfig.isKnownMultimodal(provider, model),
          isTrue,
          reason: '$model should be marked as multimodal',
        );
      }
      expect(
        LLMConfig.isKnownMultimodal(LLMConfig.typeZhipu, 'glm-5.2'),
        isFalse,
      );
    });
  });

  group('AI/ML API provider', () {
    test('targets the exact api.aimlapi.com host over HTTPS', () {
      final baseUrl = LLMConfig.defaultBaseUrl(LLMConfig.typeAimlApi);
      expect(baseUrl, 'https://api.aimlapi.com/v1');
      final uri = Uri.parse(baseUrl);
      expect(uri.scheme, 'https');
      expect(uri.host, 'api.aimlapi.com');
      expect(
        LLMConfig.modelsEndpoint(LLMConfig.typeAimlApi, baseUrl),
        'https://api.aimlapi.com/v1/models',
      );
    });

    test('uses the OpenAI chat completions protocol with an API key', () {
      expect(
        LLMConfig.underlyingClientType(LLMConfig.typeAimlApi),
        LLMConfig.typeChatCompletion,
      );
      expect(LLMConfig.requiresApiKey(LLMConfig.typeAimlApi), isTrue);
      expect(LLMConfig.supportsModelListing(LLMConfig.typeAimlApi), isTrue);
      expect(LLMConfig.displayName(LLMConfig.typeAimlApi), 'AI/ML API');
      expect(LLMConfig.providerDisplayName(LLMConfig.typeAimlApi), 'AI/ML API');
    });

    test('is invalid without an API key or base URL', () {
      const config = LLMConfig(
        key: 'aimlapi',
        type: LLMConfig.typeAimlApi,
        modelId: 'anthropic/claude-sonnet-5.5',
        apiKey: 'test-key',
        baseUrl: 'https://api.aimlapi.com/v1',
      );
      expect(config.isValid, isTrue);
      expect(config.copyWith(apiKey: '').isValid, isFalse);
      expect(config.copyWith(baseUrl: '').isValid, isFalse);
    });

    test('recommends chat models with a featured default', () {
      final models = LLMConfig.recommendedModels(LLMConfig.typeAimlApi);
      expect(models.first, 'anthropic/claude-sonnet-5.5');
      expect(models, contains('openai/gpt-5.6-terra'));
      expect(
        LLMConfig.featuredModels(LLMConfig.typeAimlApi),
        contains(models.first),
      );
      expect(
        LLMConfig.isKnownMultimodal(
            LLMConfig.typeAimlApi, 'google/gemini-3.8-flash'),
        isTrue,
      );
    });
  });
}
