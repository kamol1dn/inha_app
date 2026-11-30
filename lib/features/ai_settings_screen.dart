import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../ai/config.dart';
import '../ai/settings.dart';
import 'common.dart';

/// The one-time notice (docs/AI.md, Privacy). Also shown at the top of Ask AI settings.
const aiNotice = 'Ask AI is experimental. Your questions, and the parts of your data you allow below, are sent to '
    'Anthropic using your API key, and Anthropic\'s API usage is billed to that key. Answers can be wrong: check '
    'anything important in the app itself. You are responsible for what you ask, what you allow it to read, and '
    'what you do with its answers.';

void openAiSettings(BuildContext context) =>
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => const AiSettingsScreen()));

/// The key, the permissions and the model (docs/AI.md, Permissions).
class AiSettingsScreen extends StatefulWidget {
  const AiSettingsScreen({super.key});
  @override
  State<AiSettingsScreen> createState() => _AiSettingsScreenState();
}

class _AiSettingsScreenState extends State<AiSettingsScreen> {
  final _key = TextEditingController();
  String? _saved;
  bool _loaded = false;
  String? _keyProblem;

  @override
  void initState() {
    super.initState();
    context.read<AiSettings>().apiKey().then((k) {
      if (mounted) {
        setState(() {
          _saved = k;
          _loaded = true;
        });
      }
    });
  }

  @override
  void dispose() {
    _key.dispose();
    super.dispose();
  }

  Future<void> _saveKey(AiSettings s, AiProviderInfo info) async {
    final k = _key.text.trim();
    if (k.isEmpty) return;
    if (info.keyPrefix.isNotEmpty && !k.startsWith(info.keyPrefix)) {
      setState(() => _keyProblem = '${info.label} keys start with ${info.keyPrefix}.');
      return;
    }
    await s.setApiKey(k);
    _key.clear();
    if (mounted) {
      setState(() {
        _saved = k;
        _keyProblem = null;
      });
    }
  }

  Future<void> _removeKey(AiSettings s) async {
    await s.setApiKey(null);
    if (mounted) setState(() => _saved = null);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AiSettings>();
    final config = context.read<AiConfig>();
    final info = config.providers[s.provider] ?? config.providers.values.first;
    final t = Theme.of(context);
    final muted = t.textTheme.bodyMedium?.copyWith(color: t.colorScheme.onSurfaceVariant);
    final ready = s.acknowledged;
    String masked(String k) => k.length <= 12 ? '…' : '${k.substring(0, 7)}…${k.substring(k.length - 4)}';

    return Scaffold(
      appBar: AppBar(title: const Text('Ask AI settings')),
      body: ListView(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(gutter, 16, gutter, 8),
          child: Text('Experimental', style: t.textTheme.titleMedium),
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: gutter),
          child: Text(aiNotice, style: muted),
        ),
        if (!ready)
          Padding(
            padding: const EdgeInsets.fromLTRB(gutter, 12, gutter, 0),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FilledButton(onPressed: () => s.acknowledged = true, child: const Text('I understand')),
            ),
          ),
        SectionHeader('${info.label} API key'),
        if (!_loaded)
          const SkeletonRows(count: 1, timeColumn: false)
        else if (_saved case final k?)
          ListTile(
            title: Text('Key saved: ${masked(k)}'),
            subtitle: const Text('Kept in this phone\'s encrypted storage'),
            trailing: TextButton(onPressed: () => _removeKey(s), child: const Text('Remove key')),
          )
        else ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(gutter, 8, gutter, 0),
            child: TextField(
              controller: _key,
              enabled: ready,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(labelText: 'API key', hintText: '${info.keyPrefix}…', errorText: _keyProblem),
              onSubmitted: (_) => _saveKey(s, info),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(gutter - 8, 4, gutter - 8, 0),
            child: Row(children: [
              TextButton(
                onPressed: info.keyUrl.isEmpty ? null : () => openUrl(context, Uri.parse(info.keyUrl)),
                child: const Text('Get a key'),
              ),
              const Spacer(),
              TextButton(onPressed: ready ? () => _saveKey(s, info) : null, child: const Text('Save key')),
            ]),
          ),
        ],
        const SectionHeader('What Ask AI may see and do'),
        RadioGroup<bool>(
          groupValue: s.auto,
          onChanged: ready ? (v) => s.auto = v ?? false : (_) {},
          child: Column(children: [
            RadioListTile<bool>(
              value: true,
              enabled: ready,
              title: const Text('Auto'),
              subtitle: const Text('Everything below'),
            ),
            RadioListTile<bool>(
              value: false,
              enabled: ready,
              title: const Text('Custom'),
              subtitle: const Text('Only what you tick'),
            ),
          ]),
        ),
        for (final scope in AiScope.values)
          CheckboxListTile(
            value: s.scopes.contains(scope),
            enabled: ready && !s.auto,
            onChanged: (v) => s.setScope(scope, v ?? false),
            title: Text(scope.label),
            subtitle: switch (scope) {
              AiScope.mail => const Text('Message text is sent when a question needs it'),
              AiScope.actions => const Text('Draft a mail or mark a deadline done; nothing happens until you confirm'),
              _ => null,
            },
          ),
        const SectionHeader('Model'),
        RadioGroup<AiTier?>(
          groupValue: s.model,
          onChanged: ready ? (v) => s.model = v : (_) {},
          child: Column(children: [
            RadioListTile<AiTier?>(
              value: null,
              enabled: ready,
              title: const Text('Auto'),
              subtitle: Text('${info.tiers[AiTier.fast]!.label} for quick lookups, '
                  '${info.tiers[AiTier.balanced]!.label} for most questions, '
                  '${info.tiers[AiTier.deep]!.label} for plans and comparisons'),
            ),
            for (final tier in AiTier.values)
              RadioListTile<AiTier?>(value: tier, enabled: ready, title: Text('Always ${info.tiers[tier]!.label}')),
          ]),
        ),
        const SizedBox(height: 24),
      ]),
    );
  }
}
