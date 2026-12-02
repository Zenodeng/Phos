import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class LocalizationService extends ChangeNotifier {
  static final LocalizationService shared = LocalizationService._();
  LocalizationService._();

  String _choice = 'zh-Hans'; // 'system', 'zh-Hans', 'en'
  Map<String, String> _enMap = const {};

  String get choice => _choice;
  bool get isEnglish => _choice == 'en';
  String get shortCode => isEnglish ? 'EN' : '简中';

  Future<void> initialize() async {
    try {
      final raw = await rootBundle.loadString('assets/en.json');
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        _enMap = decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {}
  }

  void select(String choice) {
    if (_choice == choice) return;
    _choice = choice;
    notifyListeners();
  }

  String tr(String key) {
    if (!isEnglish) return key;
    return _enMap[key] ?? key;
  }
}

String tr(String key) => LocalizationService.shared.tr(key);
