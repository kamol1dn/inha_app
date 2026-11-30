import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'anthropic.dart';
import 'config.dart';

/// Ask AI's choices (docs/AI.md, Permissions). The API key is kept like a
/// login, in Android's encrypted storage, one per provider; the rest are plain prefs.
class AiSettings extends ChangeNotifier {
  final SharedPreferences _p;
  final FlutterSecureStorage _storage;
  AiSettings(this._p, [FlutterSecureStorage? storage]) : _storage = storage ?? const FlutterSecureStorage();

  /// Only Anthropic today, so Settings shows no picker.
  String get provider => _p.getString('ai.provider') ?? AnthropicProvider.providerId;

  /// Auto allows every scope; otherwise [customScopes].
  bool get auto => _p.getBool('ai.auto') ?? false;
  set auto(bool v) {
    _p.setBool('ai.auto', v);
    notifyListeners();
  }

  Set<AiScope> get customScopes {
    final saved = _p.getStringList('ai.scopes');
    if (saved == null) return {AiScope.study};
    return {for (final n in saved) ...AiScope.values.where((s) => s.name == n)};
  }

  void setScope(AiScope s, bool on) {
    final now = customScopes;
    on ? now.add(s) : now.remove(s);
    _p.setStringList('ai.scopes', [for (final x in AiScope.values) if (now.contains(x)) x.name]);
    notifyListeners();
  }

  Set<AiScope> get scopes => auto ? AiScope.values.toSet() : customScopes;

  /// A fixed tier, or null for routing by the question.
  AiTier? get model => AiTier.values.where((t) => t.name == _p.getString('ai.model')).firstOrNull;
  set model(AiTier? t) {
    t == null ? _p.remove('ai.model') : _p.setString('ai.model', t.name);
    notifyListeners();
  }

  /// The one-time notice was accepted.
  bool get acknowledged => _p.getBool('ai.acknowledged') ?? false;
  set acknowledged(bool v) {
    _p.setBool('ai.acknowledged', v);
    notifyListeners();
  }

  String _keyName(String provider) => 'ai.$provider.key';

  String? _key;
  bool _keyRead = false;

  /// The current provider's key, read once from secure storage.
  Future<String?> apiKey() async {
    if (!_keyRead) {
      _key = await _storage.read(key: _keyName(provider));
      _keyRead = true;
    }
    return _key;
  }

  /// Whether a key is saved, once [apiKey] has been read; null before.
  bool? get hasKey => _keyRead ? _key != null : null;

  Future<void> setApiKey(String? key) async {
    final k = key?.trim();
    if (k == null || k.isEmpty) {
      await _storage.delete(key: _keyName(provider));
      _key = null;
    } else {
      await _storage.write(key: _keyName(provider), value: k);
      _key = k;
    }
    _keyRead = true;
    notifyListeners();
  }
}
