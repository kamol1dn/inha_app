// The provider-neutral shapes Ask AI works in (docs/AI.md, Providers). Only an
// AiProvider knows a vendor's wire format; the loop, tools, routing, context
// and widgets use these alone, so a new source is one new provider.

/// Who wrote a message.
enum AiRole { user, assistant }

sealed class AiBlock {
  const AiBlock();
}

class AiText extends AiBlock {
  final String text;
  const AiText(this.text);
}

class AiToolCall extends AiBlock {
  final String id;
  final String name;
  final Map<String, dynamic> input;
  const AiToolCall(this.id, this.name, this.input);
}

class AiToolResult extends AiBlock {
  final String callId;
  final String content;
  final bool isError;
  const AiToolResult(this.callId, this.content, {this.isError = false});
}

/// Anything else a provider returned (Anthropic's thinking and fallback
/// blocks). Sent back unchanged to the provider that made it, dropped for any
/// other, never shown.
class AiOpaque extends AiBlock {
  final String provider;
  final Map<String, dynamic> raw;
  const AiOpaque(this.provider, this.raw);
}

class AiMessage {
  final AiRole role;
  final List<AiBlock> blocks;
  const AiMessage(this.role, this.blocks);
}

/// A tools.json entry without its scope.
class AiTool {
  final String name;
  final String description;
  final Map<String, dynamic> schema;
  const AiTool(this.name, this.description, this.schema);
}

/// One tier of one provider, from routing.json. [options] is the
/// provider-specific bag (Anthropic: effort, fallbacks) only the provider reads.
class AiTierModel {
  final String model;
  final String label;
  final Map<String, dynamic> options;
  const AiTierModel(this.model, this.label, this.options);
}

class AiRequest {
  final AiTierModel tier;
  final String system;
  final List<AiTool> tools;
  final List<AiMessage> messages;
  const AiRequest({required this.tier, required this.system, required this.tools, required this.messages});
}

enum AiStop { end, toolCalls, maxTokens, refused }

class AiReply {
  final List<AiBlock> blocks;
  final AiStop stop;

  /// The model that answered: with a server-side fallback, not always the one asked.
  final String model;
  const AiReply(this.blocks, this.stop, this.model);
}

enum AiErrorKind { auth, rateLimit, server, network, badRequest }

class AiError implements Exception {
  final AiErrorKind kind;
  final String message;
  const AiError(this.kind, this.message);
  @override
  String toString() => 'AiError(${kind.name}): $message';
}

/// A source of answers. [send] throws [AiError] and nothing else.
abstract class AiProvider {
  String get id;
  String get label;
  Future<AiReply> send(AiRequest request, String apiKey);
}
