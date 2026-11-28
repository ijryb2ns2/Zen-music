import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../desktop/services/automix.dart';
import '../../desktop/services/crossfade_engine.dart';

class DjTransitionEditorSheet extends StatefulWidget {
  const DjTransitionEditorSheet({
    super.key,
    required this.outgoingSong,
    required this.incomingSong,
    this.onPreviewToggle,
  });

  final Map<String, dynamic> outgoingSong;
  final Map<String, dynamic> incomingSong;

  /// Optional hook to trigger a transition preview from the player layer.
  final Future<void> Function(
    int bars,
    DjMixPreset preset,
    DjFadeCurve curve,
    int offsetMs,
    bool isPlaying,
  )? onPreviewToggle;

  @override
  State<DjTransitionEditorSheet> createState() => _DjTransitionEditorSheetState();
}

class _DjTransitionEditorSheetState extends State<DjTransitionEditorSheet> {
  static const List<int> _barOptions = <int>[2, 4, 8, 16];

  late int _selectedBars;
  late DjMixPreset _selectedPreset;
  late DjFadeCurve _selectedCurve;
  int _offsetMs = 0;
  bool _isPreviewPlaying = false;

  late final String _pairKey;

  @override
  void initState() {
    super.initState();
    _pairKey = _buildPairKey(widget.outgoingSong, widget.incomingSong);
    final saved = AutomixPrefs.getCustomTransition(_pairKey);

    final savedBars = saved?['bars'];
    _selectedBars = (savedBars is int && _barOptions.contains(savedBars))
        ? savedBars
        : (AutomixPrefs.preferredBars ?? 4);

    final savedPreset = saved?['preset'];
    _selectedPreset = savedPreset is String
        ? DjMixPreset.values.firstWhere(
            (e) => e.name == savedPreset,
            orElse: () => AutomixPrefs.preset,
          )
        : AutomixPrefs.preset;

    final savedCurve = saved?['curve'];
    _selectedCurve = savedCurve is String
        ? DjFadeCurve.values.firstWhere(
            (e) => e.name == savedCurve,
            orElse: () => AutomixPrefs.curve,
          )
        : AutomixPrefs.curve;

    final savedOffset = saved?['offsetMs'];
    if (savedOffset is int) {
      _offsetMs = savedOffset.clamp(-4000, 4000);
    }
  }

  String _buildPairKey(Map<String, dynamic> out, Map<String, dynamic> inn) {
    final outId = (out['id'] ?? out['title'] ?? 'out').toString();
    final innId = (inn['id'] ?? inn['title'] ?? 'inn').toString();
    return '$outId->$innId';
  }

  String _songTitle(Map<String, dynamic> song, String fallback) {
    final t = song['title']?.toString().trim();
    return (t != null && t.isNotEmpty) ? t : fallback;
  }

  String _songArtist(Map<String, dynamic> song, String fallback) {
    final a = song['artist']?.toString().trim();
    return (a != null && a.isNotEmpty) ? a : fallback;
  }

  String _bpmText(Map<String, dynamic> song) {
    final bpm = song['bpm'];
    if (bpm is num && bpm > 0) {
      return '${bpm.round()} bpm';
    }
    return '-- bpm';
  }

  String _keyText(Map<String, dynamic> song) {
    final k = song['camelotKey'] ?? song['key'];
    if (k != null && k.toString().trim().isNotEmpty) {
      return k.toString().trim();
    }
    return '4A';
  }

  String _durationText(Map<String, dynamic> song) {
    final dur = song['duration'];
    if (dur is Duration) {
      final m = dur.inMinutes;
      final s = dur.inSeconds.remainder(60).toString().padLeft(2, '0');
      return '$m:$s';
    }
    if (dur is int && dur > 0) {
      final sec = dur > 10000 ? (dur / 1000).round() : dur;
      final m = sec ~/ 60;
      final s = (sec % 60).toString().padLeft(2, '0');
      return '$m:$s';
    }
    return '3:00';
  }

  Future<void> _togglePreview() async {
    final nextState = !_isPreviewPlaying;
    setState(() {
      _isPreviewPlaying = nextState;
    });
    if (widget.onPreviewToggle != null) {
      await widget.onPreviewToggle!(
        _selectedBars,
        _selectedPreset,
        _selectedCurve,
        _offsetMs,
        nextState,
      );
    }
  }

  Future<void> _saveAndClose() async {
    await AutomixPrefs.setPreferredBars(_selectedBars);
    await AutomixPrefs.setPreset(_selectedPreset);
    await AutomixPrefs.setCurve(_selectedCurve);
    await AutomixPrefs.saveCustomTransition(
      pairKey: _pairKey,
      bars: _selectedBars,
      preset: _selectedPreset,
      curve: _selectedCurve,
      offsetMs: _offsetMs,
    );
    if (!mounted) return;
    Navigator.of(context).pop(<String, dynamic>{
      'bars': _selectedBars,
      'preset': _selectedPreset,
      'curve': _selectedCurve,
      'offsetMs': _offsetMs,
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final outTitle = _songTitle(widget.outgoingSong, 'Outgoing Track');
    final outArtist = _songArtist(widget.outgoingSong, 'Artist A');
    final innTitle = _songTitle(widget.incomingSong, 'Incoming Track');
    final innArtist = _songArtist(widget.incomingSong, 'Artist B');

    return SafeArea(
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
        decoration: const BoxDecoration(
          color: Color(0xFF121417),
          borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Top bar: Cancel / Edit transition / Save
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton(
                    onPressed: () => Navigator.of(context).pop(),
                    child: const Text(
                      'Cancel',
                      style: TextStyle(color: Colors.white70),
                    ),
                  ),
                  Column(
                    children: [
                      const Text(
                        'Edit transition',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w600,
                          fontSize: 16,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 6,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: Colors.green.withValues(alpha: 0.2),
                          borderRadius: BorderRadius.circular(4),
                        ),
                        child: const Text(
                          'Beta',
                          style: TextStyle(
                            color: Colors.greenAccent,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  TextButton(
                    onPressed: _saveAndClose,
                    child: const Text(
                      'Save',
                      style: TextStyle(
                        color: Colors.greenAccent,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // Outgoing track info
              _TrackMetaRow(
                title: outTitle,
                subtitle: outArtist,
                bpm: _bpmText(widget.outgoingSong),
                camelotKey: _keyText(widget.outgoingSong),
                duration: _durationText(widget.outgoingSong),
              ),
              const SizedBox(height: 10),

              // Dual waveforms + center play/pause + draggable beat offset
              GestureDetector(
                onHorizontalDragUpdate: (details) {
                  setState(() {
                    _offsetMs = (_offsetMs + (details.delta.dx * 25).round())
                        .clamp(-4000, 4000);
                  });
                },
                child: SizedBox(
                  height: 170,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Column(
                        children: [
                          Expanded(
                            child: _WaveformLane(
                              seed: outTitle.hashCode,
                              color: Colors.white70,
                              preset: _selectedPreset,
                              isOutgoing: true,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Expanded(
                            child: _WaveformLane(
                              seed: innTitle.hashCode,
                              color: Colors.lightBlueAccent.withValues(
                                alpha: 0.85,
                              ),
                              preset: _selectedPreset,
                              isOutgoing: false,
                            ),
                          ),
                        ],
                      ),
                      // Center vertical playhead indicator
                      Container(
                        width: 2,
                        height: 170,
                        color: Colors.greenAccent,
                      ),
                      // Center preview button
                      Material(
                        color: Colors.black.withValues(alpha: 0.8),
                        shape: const CircleBorder(),
                        child: IconButton(
                          iconSize: 30,
                          color: Colors.white,
                          onPressed: _togglePreview,
                          icon: Icon(
                            _isPreviewPlaying ? Icons.stop : Icons.play_arrow,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 10),

              // Bars selector pill + offset readout
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  DropdownButtonHideUnderline(
                    child: Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 4,
                      ),
                      decoration: BoxDecoration(
                        color: const Color(0xFF20242A),
                        borderRadius: BorderRadius.circular(20),
                        border: Border.all(color: Colors.white24),
                      ),
                      child: DropdownButton<int>(
                        value: _selectedBars,
                        dropdownColor: const Color(0xFF20242A),
                        style: const TextStyle(color: Colors.white),
                        items: _barOptions
                            .map(
                              (b) => DropdownMenuItem<int>(
                                value: b,
                                child: Text('$b bars'),
                              ),
                            )
                            .toList(),
                        onChanged: (val) {
                          if (val != null) {
                            setState(() => _selectedBars = val);
                          }
                        },
                      ),
                    ),
                  ),
                  Text(
                    'Offset: ${_offsetMs >= 0 ? '+${_offsetMs}ms' : '${_offsetMs}ms'}',
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: Colors.white60,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // Incoming track info
              _TrackMetaRow(
                title: innTitle,
                subtitle: innArtist,
                bpm: _bpmText(widget.incomingSong),
                camelotKey: _keyText(widget.incomingSong),
                duration: _durationText(widget.incomingSong),
              ),
              const SizedBox(height: 14),

              // Curve selector row
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    'Fade curve',
                    style: TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                  SegmentedButton<DjFadeCurve>(
                    segments: const [
                      ButtonSegment(
                        value: DjFadeCurve.equalPower,
                        label: Text('EQ Pow'),
                      ),
                      ButtonSegment(
                        value: DjFadeCurve.smoothStep,
                        label: Text('Smooth'),
                      ),
                      ButtonSegment(
                        value: DjFadeCurve.linear,
                        label: Text('Linear'),
                      ),
                    ],
                    selected: <DjFadeCurve>{_selectedCurve},
                    onSelectionChanged: (set) {
                      setState(() => _selectedCurve = set.first);
                    },
                  ),
                ],
              ),
              const SizedBox(height: 14),

              // Bottom presets: Auto / Fade / Rise / Blend
              Row(
                children: DjMixPreset.values.map((preset) {
                  final active = _selectedPreset == preset;
                  final label = switch (preset) {
                    DjMixPreset.auto => 'Auto',
                    DjMixPreset.fade => 'Fade',
                    DjMixPreset.rise => 'Rise',
                    DjMixPreset.blend => 'Blend',
                  };
                  return Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: ChoiceChip(
                        label: Center(child: Text(label)),
                        selected: active,
                        onSelected: (_) {
                          setState(() => _selectedPreset = preset);
                        },
                      ),
                    ),
                  );
                }).toList(),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TrackMetaRow extends StatelessWidget {
  const _TrackMetaRow({
    required this.title,
    required this.subtitle,
    required this.bpm,
    required this.camelotKey,
    required this.duration,
  });

  final String title;
  final String subtitle;
  final String bpm;
  final String camelotKey;
  final String duration;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.w600,
                ),
              ),
              Text(
                subtitle,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(color: Colors.white60, fontSize: 12),
              ),
            ],
          ),
        ),
        const SizedBox(width: 8),
        Column(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            Text(
              bpm,
              style: const TextStyle(color: Colors.white70, fontSize: 12),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.white12,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    camelotKey,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const SizedBox(width: 6),
                Text(
                  duration,
                  style: const TextStyle(color: Colors.white60, fontSize: 12),
                ),
              ],
            ),
          ],
        ),
      ],
    );
  }
}

class _WaveformLane extends StatelessWidget {
  const _WaveformLane({
    required this.seed,
    required this.color,
    required this.preset,
    required this.isOutgoing,
  });

  final int seed;
  final Color color;
  final DjMixPreset preset;
  final bool isOutgoing;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(
      painter: _WaveformPainter(
        seed: seed,
        color: color,
        preset: preset,
        isOutgoing: isOutgoing,
      ),
      child: const SizedBox.expand(),
    );
  }
}

class _WaveformPainter extends CustomPainter {
  _WaveformPainter({
    required this.seed,
    required this.color,
    required this.preset,
    required this.isOutgoing,
  });

  final int seed;
  final Color color;
  final DjMixPreset preset;
  final bool isOutgoing;

  @override
  void paint(Canvas canvas, Size size) {
    final rng = math.Random(seed);
    final barPaint = Paint()
      ..color = color.withValues(alpha: 0.45)
      ..strokeWidth = 2;

    const step = 5.0;
    final count = (size.width / step).floor();
    final midY = size.height / 2;

    for (var i = 0; i < count; i++) {
      final x = i * step;
      final amp = (0.2 + rng.nextDouble() * 0.75) * midY;
      canvas.drawLine(
        Offset(x, midY - amp),
        Offset(x, midY + amp),
        barPaint,
      );
    }

    // Overlay curve hint based on preset
    final curvePaint = Paint()
      ..color = preset == DjMixPreset.rise
          ? Colors.amberAccent
          : (preset == DjMixPreset.blend
              ? Colors.cyanAccent
              : Colors.white)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;

    final path = Path();
    for (var i = 0; i <= count; i++) {
      final x = (i / math.max(1, count)) * size.width;
      final progress = i / math.max(1, count);
      double factor;
      if (isOutgoing) {
        factor = preset == DjMixPreset.rise
            ? math.pow(1.0 - progress, 1.3).toDouble()
            : (1.0 - progress);
      } else {
        factor = preset == DjMixPreset.rise
            ? math.pow(progress, 0.75).toDouble()
            : progress;
      }
      final y = size.height - (factor.clamp(0.05, 0.95) * (size.height - 8)) - 4;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(path, curvePaint);
  }

  @override
  bool shouldRepaint(covariant _WaveformPainter oldDelegate) {
    return oldDelegate.seed != seed ||
        oldDelegate.color != color ||
        oldDelegate.preset != preset ||
        oldDelegate.isOutgoing != isOutgoing;
  }
}
