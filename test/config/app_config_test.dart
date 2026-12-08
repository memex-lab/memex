import 'package:flutter_test/flutter_test.dart';
import 'package:memex/config/app_config.dart';
import 'package:memex/config/app_flavor.dart';
import 'package:memex/domain/models/llm_config.dart';

void main() {
  group('AppConfig.availableProviders', () {
    test('includes DeepSeek in global flavor', () {
      AppFlavor.init('global');

      expect(AppConfig.availableProviders, contains(LLMConfig.typeDeepSeek));
    });

    test('excludes Memex proxy service from manual providers', () {
      AppFlavor.init('global');

      expect(
          AppConfig.availableProviders, isNot(contains(LLMConfig.typeMemex)));
      expect(AppConfig.enableMemexModelService, isTrue);
    });

    test('lists AI/ML API after OpenRouter in global flavor', () {
      AppFlavor.init('global');

      final providers = AppConfig.availableProviders;
      expect(providers, contains(LLMConfig.typeAimlApi));
      expect(
        providers.indexOf(LLMConfig.typeAimlApi),
        providers.indexOf(LLMConfig.typeOpenRouter) + 1,
      );
      expect(LLMConfig.createDefaultClientConfig().type,
          isNot(LLMConfig.typeAimlApi));
    });

    test('includes DeepSeek in CN flavor', () {
      AppFlavor.init('cn');

      expect(AppConfig.availableProviders, contains(LLMConfig.typeDeepSeek));
    });
  });
}
