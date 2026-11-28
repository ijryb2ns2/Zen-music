// ZenMusic · vorlon-dev
//
// True two-deck crossfade (and the Automix transition on top of it).
//
// The idea follows BitChord's CrossfadeController (GPL-3.0,
// https://github.com/kushagrasinghx/BitChord), redone in Dart for just_audio:
//
//  * The normal player keeps the queue and is always the "incoming" deck.
//  * A short while before the track ends, a second player is loaded with the
//    SAME track, positioned exactly where the first one will be when the
//    fade starts. At that instant the second deck takes over the tail of the
//    outgoing track while the normal player jumps to the next one.
//  * The decks are blended with an equal-power curve, so the overlap is real
//    (both tracks audible together), not a dip to silence.
//
// Because the normal player moves on immediately, the UI, notification,
// scrobbling and lyrics all switch to the new track at the start of the
// blend, exactly as they would for a hard cut.
//
// NOT compiled or run by the author (no Dart/Flutter SDK was available).

import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';

enum DjMixPreset {
  auto,
  fade,
  rise,
  blend,
}

enum DjFadeCurve {
  equalPower,
  linear,
  smoothStep,
}

/// How one DJ transition should sound.
class CrossfadePlan {
  const CrossfadePlan({
    required this.window,
    this.outgoingEndSpeed = 1.0,
    this.incomingStartSpeed = 1.0,
    this.preset = DjMixPreset.auto,
    this.curve = DjFadeCurve.equalPower,
    this.label = 'dj-mix',
  });

  factory CrossfadePlan.plain(int seconds) =>
      CrossfadePlan(window: Duration(seconds: seconds));

  /// Converts bars (4 beats per bar in 4/4 time) + BPM into transition duration.
  factory CrossfadePlan.fromBars({
    required int bars,
    required double bpm,
    double outgoingEndSpeed = 1.0,
    double incomingStartSpeed = 1.0,
    DjMixPreset preset = DjMixPreset.auto,
    DjFadeCurve curve = DjFadeCurve.equalPower,
    String label = 'bars-mix',
  }) {
    final safeBpm = bpm > 20 ? bpm : 120.0;
    final safeBars = bars > 0 ? bars : 4;
    final seconds = (safeBars * 4) * (60.0 / safeBpm);
    final ms = (seconds * 1000).round().clamp(500, 30000);
    return CrossfadePlan(
      window: Duration(milliseconds: ms),
      outgoingEndSpeed: outgoingEndSpeed,
      incomingStartSpeed: incomingStartSpeed,
      preset: preset,
      curve: curve,
      label: label,
    );
  }

  final Duration window;
  final double outgoingEndSpeed;
  final double incomingStartSpeed;
  final DjMixPreset preset;
  final DjFadeCurve curve;
  final String label;

  bool get stretches =>
      (outgoingEndSpeed - 1.0).abs() > 0.001 ||
      (incomingStartSpeed - 1.0).abs() > 0.001;
}

typedef PlanProvider = Future<CrossfadePlan?> Function(
  Map<String, dynamic> outgoing,
  Map<String, dynamic> incoming,
);

class CrossfadeEngine {
  CrossfadeEngine({
    required AudioPlayer player,
    required this.buildSource,
    required this.songAt,
    required this.nextSong,
    required this.advance,
    required this.plan,
    required this.isBlocked,
    this.onPlanStarted,
  }) : _player = player;

  final AudioPlayer _player;
  final Future<AudioSource?> Function(Map<String, dynamic> song) buildSource;
  final Map<String, dynamic>? Function(int index) songAt;
  final Map<String, dynamic>? Function(int index) nextSong;
  final Future<void> Function() advance;
  final PlanProvider plan;
  final bool Function() isBlocked;
  final void Function(CrossfadePlan)? onPlanStarted;

  static const Duration _lead = Duration(seconds: 8);
  static const Duration _tick = Duration(milliseconds: 40);

  StreamSubscription<Duration>? _posSub;
  StreamSubscription<int?>? _idxSub;
  StreamSubscription<bool>? _playingSub;

  AudioPlayer? _deck;
  Timer? _ramp;
  int _token = 0;
  bool _preparing = false;
  bool _blending = false;
  DateTime _ignoreIndexUntil = DateTime.fromMillisecondsSinceEpoch(0);
  int? _preparedFor;

  bool get active => _preparing || _blending;

  void attach() {
    _posSub = _player.positionStream.listen(_onPosition);
    _idxSub = _player.currentIndexStream.listen(_onIndex);
    _playingSub = _player.playingStream.listen(_onPlaying);
  }

  Future<void> dispose() async {
    await _posSub?.cancel();
    await _idxSub?.cancel();
    await _playingSub?.cancel();
    await cancel();
  }

  void _onIndex(int? i) {
    if (DateTime.now().isBefore(_ignoreIndexUntil)) return;
    if (active) unawaited(cancel());
  }

  void _onPlaying(bool playing) {
    final deck = _deck;
    if (deck == null || !_blending) return;
    try {
      playing ? deck.play() : deck.pause();
    } catch (_) {}
  }

  void _onPosition(Duration pos) {
    if (!active && _player.volume < 0.999) {
      unawaited(_player.setVolume(1.0));
    }
    if (active || isBlocked() || !_player.playing) return;
    final index = _player.currentIndex;
    if (index == null || _preparedFor == index) return;
    final total = _player.duration;
    if (total == null || total <= Duration.zero) return;
    final remaining = total - pos;
    if (remaining > _lead + const Duration(seconds: 12) ||
        remaining <= Duration.zero) {
      return;
    }
    unawaited(_prepare(index, total));
  }

  Future<void> _prepare(int index, Duration total) async {
    final int token = ++_token;
    _preparing = true;
    _preparedFor = index;
    AudioPlayer? deck;
    try {
      final out = songAt(index);
      final inn = nextSong(index);
      if (out == null || inn == null) return;
      final p = await plan(out, inn);
      if (p == null || p.window <= Duration.zero) return;
      if (token != _token) return;

      var window = p.window;
      final maxWindow =
          Duration(milliseconds: (total.inMilliseconds * 0.45).round());
      if (window > maxWindow) window = maxWindow;
      if (window < const Duration(milliseconds: 500)) return;

      final switchAt = total - window;
      final now = _player.position;
      if (switchAt <= now + const Duration(milliseconds: 600)) return;

      deck = AudioPlayer();
      final src = await buildSource(out);
      if (src == null) {
        await deck.dispose();
        deck = null;
        return;
      }
      await deck.setAudioSource(src, initialPosition: switchAt);
      await deck.setVolume(0.0);
      if (token != _token) {
        await deck.dispose();
        return;
      }
      _deck = deck;

      final deadline =
          DateTime.now().add(total - now + const Duration(seconds: 3));
      while (_player.position < switchAt - const Duration(milliseconds: 25)) {
        if (token != _token ||
            !_player.playing ||
            _player.currentIndex != index ||
            DateTime.now().isAfter(deadline)) {
          await _teardownDeck(deck);
          return;
        }
        await Future<void>.delayed(const Duration(milliseconds: 15));
      }

      _blending = true;
      _preparing = false;
      onPlanStarted?.call(p);
      await deck.setVolume(1.0);
      unawaited(deck.play());
      await _player.setVolume(0.0);
      _ignoreIndexUntil = DateTime.now().add(const Duration(seconds: 4));
      unawaited(advance().catchError((Object e) {
        debugPrint('[crossfade] advance failed: $e');
        unawaited(cancel());
      }));
      if (p.incomingStartSpeed != 1.0) {
        unawaited(_player.setSpeed(p.incomingStartSpeed));
      }
      _startRamp(
        token,
        deck,
        CrossfadePlan(
          window: window,
          outgoingEndSpeed: p.outgoingEndSpeed,
          incomingStartSpeed: p.incomingStartSpeed,
          preset: p.preset,
          curve: p.curve,
          label: p.label,
        ),
      );
      deck = null;
    } catch (e) {
      debugPrint('[crossfade] aborted: $e');
      if (deck != null) await _teardownDeck(deck);
      await _restoreMain();
    } finally {
      if (_blending == false) _preparing = false;
    }
  }

  (double outVol, double inVol) _computeVolumes(double t, CrossfadePlan p) {
    final clamped = t.clamp(0.0, 1.0);
    double outVol;
    double inVol;

    switch (p.curve) {
      case DjFadeCurve.linear:
        outVol = 1.0 - clamped;
        inVol = clamped;
        break;
      case DjFadeCurve.smoothStep:
        final s = clamped * clamped * (3 - 2 * clamped);
        outVol = 1.0 - s;
        inVol = s;
        break;
      case DjFadeCurve.equalPower:
        outVol = math.cos(clamped * math.pi / 2);
        inVol = math.sin(clamped * math.pi / 2);
        break;
    }

    // Preset flavor adjustments on overlap envelopes.
    switch (p.preset) {
      case DjMixPreset.rise:
        // Slightly lift incoming energy earlier while tapering outgoing cleanly.
        inVol = math.pow(inVol, 0.82).toDouble();
        outVol = math.pow(outVol, 1.15).toDouble();
        break;
      case DjMixPreset.blend:
        // Keep both decks audible a bit longer in the middle of the transition.
        outVol = (outVol * 0.85 + 0.15 * (1.0 - clamped)).clamp(0.0, 1.0);
        inVol = (inVol * 0.85 + 0.15 * clamped).clamp(0.0, 1.0);
        break;
      case DjMixPreset.fade:
        outVol = (1.0 - clamped).clamp(0.0, 1.0);
        inVol = clamped.clamp(0.0, 1.0);
        break;
      case DjMixPreset.auto:
        break;
    }

    return (outVol.clamp(0.0, 1.0), inVol.clamp(0.0, 1.0));
  }

  void _startRamp(int token, AudioPlayer deck, CrossfadePlan p) {
    final start = DateTime.now();
    _ramp?.cancel();
    _ramp = Timer.periodic(_tick, (t) async {
      if (token != _token) {
        t.cancel();
        return;
      }
      final f = (DateTime.now().difference(start).inMicroseconds /
              p.window.inMicroseconds)
          .clamp(0.0, 1.0);
      final (outVol, inVol) = _computeVolumes(f, p);
      try {
        unawaited(deck.setVolume(outVol));
        unawaited(_player.setVolume(inVol));
        if (p.stretches) {
          if (p.outgoingEndSpeed != 1.0) {
            unawaited(deck.setSpeed(1.0 + (p.outgoingEndSpeed - 1.0) * f));
          }
          if (p.incomingStartSpeed != 1.0) {
            unawaited(_player.setSpeed(
                p.incomingStartSpeed + (1.0 - p.incomingStartSpeed) * f));
          }
        }
      } catch (_) {}
      if (f >= 1.0) {
        t.cancel();
        _ramp = null;
        await _teardownDeck(deck);
        await _restoreMain();
        _blending = false;
      }
    });
  }

  Future<void> cancel() async {
    ++_token;
    _ramp?.cancel();
    _ramp = null;
    final deck = _deck;
    if (deck != null) await _teardownDeck(deck);
    await _restoreMain();
    _preparing = false;
    _blending = false;
  }

  Future<void> _teardownDeck(AudioPlayer deck) async {
    if (identical(_deck, deck)) _deck = null;
    try {
      await deck.stop();
    } catch (_) {}
    try {
      await deck.dispose();
    } catch (_) {}
  }

  Future<void> _restoreMain() async {
    try {
      await _player.setVolume(1.0);
      await _player.setSpeed(1.0);
    } catch (_) {}
  }
}
