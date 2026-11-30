import 'dart:convert';

import 'package:flutter/services.dart' show AssetBundle;

import 'types.dart';

/// What Ask AI may read or do (docs/AI.md, Permissions).
enum AiScope {
  study('Schedule, deadlines, attendance and exams'),
  grades('Grades and scores'),
  mail('Mail (search and read)'),
  actions('Actions, after you confirm');

  final String label;
  const AiScope(this.label);
}

/// How hard a question looks, and so which model answers it.
enum AiTier {
  fast,
  balanced,
  deep;

  AiTier? get up => switch (this) { fast => balanced, balanced => deep, deep => null };
}

class AiProviderInfo {
  final String id;
  final String label;
  final String keyPrefix;
  final String keyUrl;
  final Map<AiTier, AiTierModel> tiers;
  const AiProviderInfo(this.id, this.label, this.keyPrefix, this.keyUrl, this.tiers);
}

class _ScopedTool {
  final AiTool tool;
  final AiScope? scope;
  const _ScopedTool(this.tool, this.scope);
}

/// The shared contract in assets/ai, read once: the system prompt, the tools,
/// the routing rules and each provider's tiers. The extension reads the same files.
class AiConfig {
  final String system;
  final List<_ScopedTool> _tools;
  final Map<String, AiScope?> _widgetKinds;
  final List<String> _deep;
  final List<String> _write;
  final List<List<String>> _topics;
  final Map<String, AiProviderInfo> providers;

  AiConfig._(this.system, this._tools, this._widgetKinds, this._deep, this._write, this._topics, this.providers);

  static AiScope? _scope(Object? name) => name == null ? null : AiScope.values.byName(name as String);

  factory AiConfig.parse({required String system, required String tools, required String routing}) {
    final t = jsonDecode(tools) as Map<String, dynamic>;
    final r = jsonDecode(routing) as Map<String, dynamic>;
    List<String> strings(Object? l) => (l as List).cast<String>();
    return AiConfig._(
      system.trim(),
      [
        for (final e in (t['tools'] as List).cast<Map<String, dynamic>>())
          _ScopedTool(
              AiTool(e['name'] as String, e['description'] as String, e['input_schema'] as Map<String, dynamic>),
              _scope(e['scope'])),
      ],
      {for (final e in (t['widgetKinds'] as Map<String, dynamic>).entries) e.key: _scope(e.value)},
      strings(r['deep']),
      strings(r['write']),
      [for (final g in r['topics'] as List) strings(g)],
      {
        for (final e in (r['providers'] as Map<String, dynamic>).entries)
          e.key: () {
            final p = e.value as Map<String, dynamic>;
            final tiers = p['tiers'] as Map<String, dynamic>;
            return AiProviderInfo(e.key, p['label'] as String, p['keyPrefix'] as String? ?? '',
                p['keyUrl'] as String? ?? '', {
              for (final tier in AiTier.values)
                tier: () {
                  final m = tiers[tier.name] as Map<String, dynamic>;
                  return AiTierModel(m['model'] as String, m['label'] as String,
                      (m['options'] as Map<String, dynamic>?) ?? const {});
                }(),
            });
          }(),
      },
    );
  }

  static Future<AiConfig> load(AssetBundle bundle) async => AiConfig.parse(
        system: await bundle.loadString('assets/ai/system.md'),
        tools: await bundle.loadString('assets/ai/tools.json'),
        routing: await bundle.loadString('assets/ai/routing.json'),
      );

  /// The scope a tool needs; null for one every chat has (show_widget).
  AiScope? scopeOf(String tool) => _tools.where((t) => t.tool.name == tool).firstOrNull?.scope;

  bool knows(String tool) => _tools.any((t) => t.tool.name == tool);

  /// The widget kinds allowed under [scopes].
  Set<String> widgetKinds(Set<AiScope> scopes) => {
        for (final e in _widgetKinds.entries)
          if (e.value == null || scopes.contains(e.value)) e.key,
      };

  /// The tools sent under [scopes], in tools.json's order, show_widget's kinds
  /// cut to the allowed ones. The same scopes always give the same list, so the
  /// request prefix caches.
  List<AiTool> toolsFor(Set<AiScope> scopes) {
    final kinds = widgetKinds(scopes);
    return [
      for (final t in _tools)
        if (t.scope == null || scopes.contains(t.scope))
          t.tool.name == 'show_widget' ? _withKinds(t.tool, kinds) : t.tool,
    ];
  }

  AiTool _withKinds(AiTool tool, Set<String> kinds) {
    final schema = jsonDecode(jsonEncode(tool.schema)) as Map<String, dynamic>;
    final kind = (schema['properties'] as Map<String, dynamic>)['kind'] as Map<String, dynamic>;
    kind['enum'] = [for (final k in kind['enum'] as List) if (kinds.contains(k)) k];
    return AiTool(tool.name, tool.description, schema);
  }

  /// docs/AI.md, Routing. [prior]: questions already asked in this chat.
  AiTier route(String question, int prior) {
    final q = question.toLowerCase().trim();
    var score = 0;
    if (q.length > 160) score++;
    if (q.length > 400) score++;
    final deep = _deep.where(q.contains).length;
    score += 2 * (deep > 2 ? 2 : deep);
    if (_write.any(q.contains)) score++;
    if (_topics.where((g) => g.any(q.contains)).length >= 2) score++;
    if (prior >= 6) score++;
    return score == 0
        ? AiTier.fast
        : score <= 2
            ? AiTier.balanced
            : AiTier.deep;
  }
}
