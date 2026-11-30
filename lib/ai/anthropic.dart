import 'package:dio/dio.dart';

import 'types.dart';

/// Claude through the Messages API (docs/AI.md, The Anthropic request). Dart
/// has no official Anthropic SDK, so this posts the JSON with Dio.
class AnthropicProvider implements AiProvider {
  final Dio _dio;
  AnthropicProvider([Dio? dio])
      : _dio = dio ??
            Dio(BaseOptions(
              baseUrl: 'https://api.anthropic.com',
              connectTimeout: const Duration(seconds: 20),
              // Opus at high effort with a few tool rounds can think for a while.
              receiveTimeout: const Duration(minutes: 5),
            ));

  static const providerId = 'anthropic';
  static const apiVersion = '2026-10-21';
  static const fallbackBeta = 'server-side-fallback-2026-07-01';

  @override
  String get id => providerId;
  @override
  String get label => 'Anthropic';

  /// The request body, for [send] and the tests.
  static Map<String, dynamic> body(AiRequest r) {
    final effort = r.tier.options['effort'];
    final fallbacks = r.tier.options['fallbacks'] == true;
    return {
      'model': r.tier.model,
      'max_tokens': 16000,
      'system': r.system,
      if (r.tools.isNotEmpty)
        'tools': [
          for (final t in r.tools) {'name': t.name, 'description': t.description, 'input_schema': t.schema},
        ],
      if (effort is String) 'output_config': {'effort': effort},
      // Caches tools + system + history up to the last block: the prefix is
      // byte-identical for a given set of scopes.
      'cache_control': {'type': 'ephemeral'},
      if (fallbacks) 'fallbacks': 'default',
      'messages': [
        for (final m in r.messages)
          if (_blocks(m.blocks) case final content when content.isNotEmpty)
            {'role': m.role == AiRole.user ? 'user' : 'assistant', 'content': content},
      ],
    };
  }

  static List<Map<String, dynamic>> _blocks(List<AiBlock> blocks) => [
        for (final b in blocks)
          ...switch (b) {
            AiText(:final text) => [
                {'type': 'text', 'text': text}
              ],
            AiToolCall(:final id, :final name, :final input) => [
                {'type': 'tool_use', 'id': id, 'name': name, 'input': input}
              ],
            AiToolResult(:final callId, :final content, :final isError) => [
                {'type': 'tool_result', 'tool_use_id': callId, 'content': content, if (isError) 'is_error': true}
              ],
            // Thinking and fallback blocks go back exactly as they came; the API
            // drops, unbilled, any a different model can't read.
            AiOpaque(:final provider, :final raw) when provider == providerId => [raw],
            AiOpaque() => const <Map<String, dynamic>>[],
          },
      ];

  /// Reads a Messages API response.
  static AiReply reply(Map<String, dynamic> j) {
    final blocks = <AiBlock>[
      for (final b in (j['content'] as List? ?? const []).cast<Map<String, dynamic>>())
        switch (b['type']) {
          'text' => AiText(b['text'] as String? ?? ''),
          'tool_use' => AiToolCall(
              b['id'] as String, b['name'] as String, (b['input'] as Map?)?.cast<String, dynamic>() ?? const {}),
          _ => AiOpaque(providerId, b),
        },
    ];
    final stop = switch (j['stop_reason']) {
      'tool_use' => AiStop.toolCalls,
      'max_tokens' => AiStop.maxTokens,
      'refusal' => AiStop.refused,
      _ => AiStop.end,
    };
    return AiReply(blocks, stop, j['model'] as String? ?? '');
  }

  @override
  Future<AiReply> send(AiRequest request, String apiKey) async {
    final Response<Map<String, dynamic>> res;
    try {
      res = await _dio.post<Map<String, dynamic>>(
        '/v1/messages',
        data: body(request),
        options: Options(headers: {
          'x-api-key': apiKey,
          'anthropic-version': apiVersion,
          if (request.tier.options['fallbacks'] == true) 'anthropic-beta': fallbackBeta,
        }, contentType: Headers.jsonContentType),
      );
    } on DioException catch (e) {
      throw _error(e);
    }
    final data = res.data;
    if (data == null) throw const AiError(AiErrorKind.server, 'Empty answer from Anthropic.');
    return reply(data);
  }

  static AiError _error(DioException e) {
    final status = e.response?.statusCode;
    final body = e.response?.data;
    final err = body is Map ? body['error'] : null;
    final detail = err is Map ? err['message'] : null;
    final message = detail is String ? detail : (e.message ?? 'Request failed');
    if (status == null) return AiError(AiErrorKind.network, message);
    return switch (status) {
      401 || 403 => AiError(AiErrorKind.auth, message),
      429 => AiError(AiErrorKind.rateLimit, message),
      >= 500 => AiError(AiErrorKind.server, message),
      _ => AiError(AiErrorKind.badRequest, message),
    };
  }
}
