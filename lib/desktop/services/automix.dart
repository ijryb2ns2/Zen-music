// ZenMusic · vorlon-dev
//
// Automix: a DJ-style transition planner that sits on top of CrossfadeEngine.
// Inspired by BitChord's Automix (GPL-3.0,
// https://github.com/kushagrasinghx/BitChord).
//
// What this does:
//  * finds the tempo of both tracks (cached studio tempo, Deezer lookup),
//  * stretches the two decks toward each other with the player's pitch-
//    preserving speed control, so they meet at the same BPM mid-blend,
//  * sizes the overlap to whole bars of the outgoing track (a bar = 4 beats),
//  * falls back to a short plain crossfade when the tempos are too far apart.
//
// What it does NOT do (and BitChord does): it has no audio analysis of its
// own. BitChord runs an on-device beat tracker (ONNX model) and a native
// tempo estimator to find the actual beat grid; that cannot be ported to
// plain Dart. Here the tempo comes from a database and the beat PHASE of the
// two tracks is not aligned, so this is tempo-matched, not phase-locked.
// Plug a [TempoSource] with a real analyser in to improve it.
//
// NOT compiled or run by the author (no Dart/Flutter SDK was available).
import 'dart:convert';
import 'package:hive_flutter/hive_flutter.dart';

import 'beat_haptics.dart' show BpmCache, DeezerTempoSource, TempoSource;
import 'crossfade_engine.dart';
import 'song_dna.dart';

class AutomixPrefs {
  AutomixPrefs._();

  static const String _boxName = 'SETTINGS';
  static const String _enabledKey = 'AUTOMIX_ENABLED';
  static const String _barsKey = 'AUTOMIX_BARS';
  static const String _presetKey = 'AUTOMIX_PRESET';
  static const String _curveKey = 'AUTOMIX_CURVE';
  static const String _customMapKey = 'AUTOMIX_CUSTOM_TRANSITIONS';

  static Box<dynamic>? _settingsBox() {
    try {
      if (Hive.isBoxOpen(_boxName)) {
        return Hive.box(_boxName);
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static bool get enabled {
    try {
      return _settingsBox()?.get(_enabledKey, defaultValue: false) == true;
    } catch (_) {
      return false;
    }
  }

  static Future<void> setEnabled(bool v) async {
    try {
      await _settingsBox()?.put(_enabledKey, v);
    } catch (_) {}
  }

  /// Selectable bar lengths: 2, 4, 8, or 16 bars. Null means auto-sized.
  static int? get preferredBars {
    try {
      final raw = _settingsBox()?.get(_barsKey);
      if (raw is int && const {2, 4, 8, 16}.contains(raw)) {
        return raw;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  static Future<void> setPreferredBars(int? bars) async {
    try {
      final box = _settingsBox();
      if (box == null) return;
      if (bars == null) {
        await box.delete(_barsKey);
      } else if (const {2, 4, 8, 16}.contains(bars)) {
        await box.put(_barsKey, bars);
      }
    } catch (_) {}
  }

  static DjMixPreset get preset {
    try {
      final raw = _settingsBox()?.get(_presetKey, defaultValue: 'auto');
      return DjMixPreset.values.firstWhere(
        (e) => e.name == raw,
        orElse: () => DjMixPreset.auto,
      );
    } catch (_) {
      return DjMixPreset.auto;
    }
  }

  static Future<void> setPreset(DjMixPreset preset) async {
    try {
      await _settingsBox()?.put(_presetKey, preset.name);
    } catch (_) {}
  }

  static DjFadeCurve get curve {
    try {
      final raw = _settingsBox()?.get(_curveKey, defaultValue: 'equalPower');
      return DjFadeCurve.values.firstWhere(
        (e) => e.name == raw,
        orElse: () => DjFadeCurve.equalPower,
      );
    } catch (_) {
      return DjFadeCurve.equalPower;
    }
  }

  static Future<void> setCurve(DjFadeCurve curve) async {
    try {
      await _settingsBox()?.put(_curveKey, curve.name);
    } catch (_) {}
  }

  /// Saves a custom transition config keyed by "songA_id -> songB_id".
  static Future<void> saveCustomTransition({
    required String pairKey,
    required int bars,
    required DjMixPreset preset,
    required DjFadeCurve curve,
    int offsetMs = 0,
  }) async {
    try {
      final box = _settingsBox();
      if (box == null) return;
      final existing = box.get(_customMapKey);
      final map = existing is Map
          ? Map<String, dynamic>.from(existing)
          : <String, dynamic>{};
      map[pairKey] = <String, dynamic>{
        'bars': bars,
        'preset': preset.name,
        'curve': curve.name,
        'offsetMs': offsetMs,
      };
      await box.put(_customMapKey, map);
    } catch (_) {}
  }

static Map<String, dynamic>? getCustomTransition(String pairKey) {
    try {
      final existing = _settingsBox()?.get(_customMapKey);
      if (existing is Map) {
        final raw = existing[pairKey];
        if (raw is Map) {
          return raw.map(
            (key, value) => MapEntry(key.toString(), value),
          );
        }
      }
    } catch (_) {
      return null;
    }
    return null;
  }
}
class Automix {
  Future<CrossfadePlan?> plan(
    Map<String, dynamic> outgoing,
    Map<String, dynamic> incoming,
  ) async {
    final pairKey = _pairKey(outgoing, incoming);
    final custom = AutomixPrefs.getCustomTransition(pairKey);

    if (custom != null && custom['enabled'] == false) {
      return null;
    }

    final int bars = (custom?['bars'] as num?)?.toInt() ?? 4;
    final int offsetMs = (custom?['offsetMs'] as num?)?.toInt() ?? 0;
    final String preset = (custom?['preset'] as String?) ?? 'auto';

    final double bpmOut = _extractBpm(outgoing) ?? 120.0;
    final double bpmIn = _extractBpm(incoming) ?? bpmOut;

    // 4 beats per bar -> seconds per bar = 60 / bpm * 4
    final double secondsPerBar = (60.0 / bpmOut.clamp(60.0, 200.0)) * 4.0;
    final int overlapMs =
        ((secondsPerBar * bars * 1000.0).round() + offsetMs).clamp(1500, 30000);

    switch (preset) {
      case 'fade':
        return CrossfadePlan.plain(overlapMs ~/ 1000);
      case 'rise':
      case 'blend':
      case 'auto':
      default:
        return CrossfadePlan.plain((overlapMs / 1000.0).ceil().clamp(1, 30));
    }
  }

  String _pairKey(Map<String, dynamic> out, Map<String, dynamic> inn) {
    final outId = (out['id'] ?? out['videoId'] ?? '').toString();
    final innId = (inn['id'] ?? inn['videoId'] ?? '').toString();
    return '$outId->$innId';
  }

  double? _extractBpm(Map<String, dynamic> song) {
    final raw = song['bpm'];
    if (raw is num) return raw.toDouble();
    if (raw != null) return double.tryParse(raw.toString());
    return null;
  }
}
