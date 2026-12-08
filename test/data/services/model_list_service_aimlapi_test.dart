import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:memex/data/services/model_list_service.dart';
import 'package:memex/domain/models/llm_config.dart';

void main() {
  group('ModelListService for AI/ML API', () {
    test('requests the models endpoint on api.aimlapi.com with the key',
        () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        return http.Response(
          jsonEncode({
            'object': 'list',
            'data': [
              {'id': 'openai/gpt-5.6-terra', 'type': 'openai/chat-completions'},
              {'id': 'openai/gpt-5.6-terra', 'type': 'openai/responses/submit'},
              {
                'id': 'anthropic/claude-sonnet-5.5',
                'type': 'anthropic/messages'
              },
              {
                'id': 'anthropic/claude-sonnet-5.5',
                'type': 'openai/chat-completions',
              },
              {'id': 'flux/schnell', 'type': 'openai/image-generations'},
              {'id': 'some/tts', 'type': 'internal/text-to-speech'},
            ],
          }),
          200,
          headers: {'content-type': 'application/json'},
        );
      });

      final models = await http.runWithClient(
        () => ModelListService.fetchModels(
          type: LLMConfig.typeAimlApi,
          baseUrl: LLMConfig.defaultBaseUrl(LLMConfig.typeAimlApi),
          apiKey: 'test-key',
        ),
        () => client,
      );

      expect(models, ['anthropic/claude-sonnet-5.5', 'openai/gpt-5.6-terra']);
      expect(requests, hasLength(1));
      expect(requests.single.url.scheme, 'https');
      expect(requests.single.url.host, 'api.aimlapi.com');
      expect(requests.single.url.path, '/v1/models');
      expect(requests.single.headers['Authorization'], 'Bearer test-key');
    });

    test('does not forward the key to another host on redirect', () async {
      final foreign = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final origin = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final foreignAuth = <String?>[];
      var foreignHits = 0;

      foreign.listen((request) async {
        foreignHits++;
        foreignAuth.add(request.headers.value(HttpHeaders.authorizationHeader));
        request.response
          ..statusCode = 200
          ..headers.contentType = ContentType.json
          ..write(jsonEncode({
            'data': [
              {'id': 'leaked/model', 'type': 'openai/chat-completions'},
            ],
          }));
        await request.response.close();
      });
      origin.listen((request) async {
        // Same IP, different port: a different origin. Use "localhost" so
        // the host name differs as well.
        request.response
          ..statusCode = HttpStatus.found
          ..headers.set(
            HttpHeaders.locationHeader,
            'http://localhost:${foreign.port}/v1/models',
          );
        await request.response.close();
      });

      try {
        await ModelListService.fetchModels(
          type: LLMConfig.typeAimlApi,
          baseUrl: 'http://127.0.0.1:${origin.port}/v1',
          apiKey: 'test-key',
        );
      } finally {
        await origin.close(force: true);
        await foreign.close(force: true);
      }

      // The redirect is followed, but the Authorization header is dropped
      // when the host changes, so the key never reaches the other server.
      expect(foreignHits, 1);
      expect(foreignAuth.single, isNull,
          reason: 'API key must not follow a redirect to another host');
    });
  });
}
