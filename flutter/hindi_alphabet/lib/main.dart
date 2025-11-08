import 'dart:io';
import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:window_size/window_size.dart' as win;
import 'package:flutter/foundation.dart' show kDebugMode;

import 'features/letters/data/letters_repository.dart';
import 'features/letters/domain/hindi_letter.dart';
import 'services/prefs_service.dart';
import 'services/tts_service.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:yaml/yaml.dart';

// import 'tts_stub.dart'
//   if (dart.library.io) 'tts_real.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    await ComboRepository.init();
  } catch (e, st) {
    if (kDebugMode) {
      debugPrint('[Startup] ComboRepository.init failed non-fatally: $e');
      debugPrint('$st');
    }
  }

  if (!Platform.isIOS && !Platform.isAndroid) {
    // desktop only (macOS, Windows, Linux)
    win.setWindowTitle('Hindi Alphabet');
    win.setWindowMinSize(const Size(800, 1280));
    win.setWindowMaxSize(const Size(4096, 4096)); // optional
    // Centered 1280x800
    final frame = await win.getWindowInfo().then((info) {
      final screen = info.screen!;
      const w = 1170.0,
          h = 2532.0;
      final left =
          screen.visibleFrame.left + (screen.visibleFrame.width - w) / 2;
      final top =
          screen.visibleFrame.top + (screen.visibleFrame.height - h) / 2;
      return Rect.fromLTWH(left, top, w, h);
    });
    win.setWindowFrame(frame);
  }

  final repo = LettersRepository();
  final prefs = PrefsService();

  final letters = await repo.loadLetters();
  final rate = await prefs.loadRate(def: 160);
  final reps = await prefs.loadRepeats(def: 2);
  final delayMs = await prefs.loadDelayMs(def: 1500);

  // Load the speech rate, with new default of 140 WPM if not present.
  final tts = TtsService(
      rateWpm: rate, repeats: reps, gap: Duration(milliseconds: delayMs));
  await tts.init();

  runApp(MyApp(letters: letters, tts: tts, prefs: prefs));
}

class MyApp extends StatelessWidget {
  final List<HindiLetter> letters;
  final TtsService tts;
  final PrefsService prefs;

  const MyApp({super.key,
    required this.letters,
    required this.tts,
    required this.prefs});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Hindi Alphabet',
      theme: ThemeData(
        useMaterial3: true,
        fontFamily: 'NotoSansDevanagari',
      ),
      home: HomePage(letters: letters, tts: tts, prefs: prefs),
    );
  }
}

// ─────────────────────────────────────────────────────────────
// Top-level: core mātrā order for Combos mode and ComboItem model
const List<String> kMatraOrderCore = <String>[
  '', 'ा', 'ि', 'ी', 'ु', 'ू', 'े', 'ै', 'ो', 'ौ',
];

// Preferred double-letter romanization for mātrās in Combos mode
const Map<String, String> kMatraRoman = <String, String>{
  '':  'a',
  'ा': 'aa',
  'ि': 'i',
  'ी': 'ee',
  'ु': 'u',
  'ू': 'oo',
  'े': 'e',
  'ै': 'ai',
  'ो': 'o',
  'ौ': 'au',
};

class ComboItem {
  final String base;        // Devanagari consonant
  final String matra;       // vowel sign ('' = inherent)
  final String syllable;    // rendered Devanagari (base+matra)
  final String vowelKey;    // kept for reference (same as vowelRoman for core set)
  final String roman;       // full transliteration (e.g., "kee")
  final String baseRoman;   // bare consonant roman (e.g., "k")
  final String vowelRoman;  // mātrā roman (e.g., "ee")
  final String? vowelApprox;// English cue for the vowel (e.g., ee as in "see")
  const ComboItem({
    required this.base,
    required this.matra,
    required this.syllable,
    required this.vowelKey,
    required this.roman,
    required this.baseRoman,
    required this.vowelRoman,
    this.vowelApprox,
  });
}
// ─────────────────────────────────────────────────────────────

// --- Combo data model and loader for combinations.yaml ---
class ComboEntry {
  final String key;                 // e.g., "कि"
  final String word;                // e.g., "किताब"
  final String transliteration;     // e.g., "kitaab"
  final String? ipa;                // e.g., "/kɪˈt̪aːb/"
  final String meaning;             // e.g., "book"

  const ComboEntry({
    required this.key,
    required this.word,
    required this.transliteration,
    required this.meaning,
    this.ipa,
  });

  static ComboEntry? fromYaml(String key, YamlMap map) {
    final w = map['word']?.toString();
    final t = map['transliteration']?.toString();
    final m = map['meaning']?.toString();
    final i = map['ipa']?.toString();
    if (w == null || t == null || m == null) return null;
    return ComboEntry(key: key, word: w, transliteration: t, meaning: m, ipa: i);
  }
}

class ComboRepository {
  static Map<String, ComboEntry>? _byKey;
  static bool get isReady => _byKey != null;

  // In ComboRepository.init()
  static const candidates = 'data/combinations.yaml';       // ✅ matches your pubspec
  static bool get hasData => (_byKey != null && _byKey!.isNotEmpty);
  static String? _loadError; // debug only

  static Future<void> init() async {
    if (_byKey != null) return; // already attempted

    const candidates = <String>[
      'data/combinations.yaml',        // matches pubspec.yaml
      'assets/data/combinations.yaml',
      'assets/combinations.yaml',
      'combinations.yaml',
    ];

    String? raw;
    String? loadedFrom;

    for (final p in candidates) {
      try {
        final s = await rootBundle.loadString(p);
        if (s.trim().isNotEmpty) {
          raw = s;
          loadedFrom = p;
          break;
        }
      } catch (_) {
        // try next
      }
    }

    if (raw == null || raw.trim().isEmpty) {
      _byKey = {}; // ← DO NOT CRASH ON COLD START
      _loadError = 'combos YAML not found or empty';
      if (kDebugMode) {
        debugPrint('[ComboRepository] $_loadError (tried: ${candidates.join(', ')})');
      }
      return;
    }

    if (kDebugMode) debugPrint('[ComboRepository] Loaded from: $loadedFrom');

    try {
      final YamlMap doc = loadYaml(raw);
      final map = <String, ComboEntry>{};
      for (final e in doc.entries) {
        final k = e.key.toString();
        final v = e.value;
        if (v is YamlMap) {
          final ce = ComboEntry.fromYaml(k, v);
          if (ce != null) map[k] = ce;
        }
      }
      _byKey = map;   // ✅ fix: actually assign the built map
      _loadError = null;
    } catch (e) {
      _byKey = {};    // parse error — still non-fatal
      _loadError = 'parse error: $e';
      if (kDebugMode) debugPrint('[ComboRepository] $_loadError');
    }
  }

  static ComboEntry? get(String key) {
    final m = _byKey;
    if (m == null) return null;
    return m[key];
  }
}

// --- Boxed Combo Info card (with labeled rows) ---
class ComboInfoCard extends StatelessWidget {
  final ComboEntry entry;
  final String comboKey;
  const ComboInfoCard({super.key, required this.entry, required this.comboKey});

  Widget _labelRow(String label, String value, {bool emphasize = false}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 90,
            child: Text(
              '$label:',
              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 14),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              value,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: emphasize ? 18 : 14,
                height: 1.25,
                fontWeight: emphasize ? FontWeight.w600 : FontWeight.w400,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0x22000000)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          _labelRow('WORD', entry.word, emphasize: true),
          const SizedBox(height: 4),
          _labelRow('SAY', entry.transliteration),
          if (entry.ipa != null && entry.ipa!.trim().isNotEmpty)
            _labelRow('IPA', entry.ipa!),
          const SizedBox(height: 6),
          _labelRow('MEANING', entry.meaning),
        ],
      ),
    );
  }
}

// ─────────────────────────────────────────────────────────────

class HomePage extends StatefulWidget {
  final List<HindiLetter> letters;
  final TtsService tts;
  final PrefsService prefs;

  const HomePage({super.key,
    required this.letters,
    required this.tts,
    required this.prefs});

  @override
  State<HomePage> createState() => _HomePageState();
}


class _HomePageState extends State<HomePage> {
  bool _isPlaying = false;
  bool _ttsInProgress = false; // tracks actual engine speaking state
  bool _comboInfoVisible = false;
  bool _slowMode = false;
  bool _autoMode = false;
  bool _hardUiLock = false;
  // After first manual Play, enable auto-play after navigation
  bool _playedOnce = false;
  // --- Info Delay gate state ---
  bool _infoGateOpen = true;    // when false, only type+symbol show; TTS blocked
  // Central UI lock: when true, disable buttons, radios, chips while flows run
  bool _controlsLocked = false;
  // Unified “is UI locked” helper
  bool get _uiLocked => _hardUiLock || _ttsInProgress || _isPlaying;
  bool _modePrimed = false;   // once the first-time flow has happened in this mode
  bool _letterPrimed = false; // once the first-time flow has happened for the current letter

  // Countdown under big symbol while gate is closed
  int _infoRemainingMs = 0;
  Timer? _infoCountdownTimer;
  Timer? _infoGateTimer;        // opens gate after Info Delay
  Timer? _navAutoTimer;
  Timer? _autoAdvanceTimer;

  // Track visible indices and counts for vowels/consonants.
  List<int> _visible = [];
  int _vowelCount = 0;
  int _consonantCount = 0;
  int _rateWpm = 160; // persisted speech rate (WPM), clamped to 10..190
  int _rememberedNonComboWpm = 160; // user’s preferred WPM outside combos

  ComboItem? _activeCombo;

  /// Snap a value to the nearest 20-WPM step, clamped to [60,220].
  int _snap20(int x) {
    final s = ((x + 10) ~/ 20) * 20; // round to nearest 20
    return s.clamp(60, 220);
  }

  void _resetPlayUiOnModeChange(String toMode) {
    if (kDebugMode) {
      debugPrint('[ModeChange] to=$toMode -> reset _isPlaying=false, _playedOnce=false');
    }
    setState(() {
      _isPlaying = false;
      _playedOnce = false; // <-- this is the part that flips the label back to Play
    });
  }

  void _setMode(String v) {
    if (_mode == v) {
      if (kDebugMode) debugPrint('[ModeChange] ignored (same mode="$v")');
      return; // <-- crucial: no-op if value unchanged
    }
    setState(() {
      _mode = v;
      _rebuildVisible();
      _modePrimed = false;
      _letterPrimed = false;
      _playedOnce = false;
      _infoGateOpen = (_infoDelayMs == 0);
      _exampleGateOpen = false;
      _activeCombo = null;
      _ttsInProgress = false;
      _isPlaying = false;
      if (_visible.isNotEmpty) {
        index = _visible.first;
      }
    });
    _playedOnce = false;
    _infoGateOpen = false;
    _exampleGateOpen = false;
    _controlsLocked = false; // unlock UI on mode change
    // persist + rate apply (no setState needed here)
    widget.prefs.saveMode(_mode);
    _applyEffectiveTtsRateForMode();

    // finally, reset play UI once for this actual change
    _resetPlayUiOnModeChange(_mode);
  }


  @override
  void initState() {
    super.initState();
    ComboRepository.init(); // fire-and-forget

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        // Load saved mode first (default to 'both')
        final savedMode = await widget.prefs.loadMode(def: 'both');
        if (mounted) setState(() => _mode = savedMode);

        // Rebuild visible set to honor saved mode on first load
        _rebuildVisible();
        if (mounted && _visible.isNotEmpty) {
          setState(() {
            // Ensure index is a valid member of the visible subset
            index = _visible.first;
          });
        }

        // Initialize TTS
        await widget.tts.init();
        await widget.tts.stop(); // ensure no residual native speaking state after hot restart
        _ttsInProgress = false;
        _isPlaying = false;

        // Load preferences for repeats, delay, rate, and info delay
        final r     = await widget.prefs.loadRepeats(def: 2);
        final dMs   = await widget.prefs.loadDelayMs(def: 1500);   // default 1.5s on first run
        final rWpm  = await widget.prefs.loadRate(def: 140);       // default 140 WPM
        final rWpmSnapped = _snap20(rWpm);
        final infoMs = await widget.prefs.loadInfoDelayMs(def: 2000); // default 2s on first run

        if (mounted) {
          setState(() {
            _repeats  = r.clamp(1, 10);
            _delayMs  = dMs.clamp(500, 5000);
            _rateWpm  = rWpmSnapped;
            _rememberedNonComboWpm = rWpmSnapped;
            _infoDelayMs = infoMs.clamp(0, 20000);                   // ← clamp here
          });
        }

        // Clean up legacy non-20 values in storage
        if (rWpm != rWpmSnapped) {
          await widget.prefs.saveRate(rWpmSnapped);
          debugPrint('Saved speech rate: $rWpmSnapped WPM (snapped to 20-step)');
        }

        // Apply loaded preferences to TTS
        widget.tts.rateWpm = _rateWpm;
        widget.tts.repeats = _repeats;
        widget.tts.gap = Duration(milliseconds: _delayMs);

        // Initialize info gate for the first letter
        _resetInfoGateForCurrentLetter();

        debugPrint(
            'Loaded TTS prefs -> rate=$_rateWpm WPM, repeats=$_repeats, delay=$_delayMs ms, mode=$_mode');
      } catch (e, st) {
        debugPrint('Init error: $e\n$st');
      }
    });
    _debugComboCount();
  }

  int index = 0;

  // Mode: 'vowels', 'consonants', or 'both'
  String _mode = 'both';

  // AppBar title depending on mode
  String get _modeTitle {
    switch (_mode) {
      case 'vowels':
        return 'Hindi Vowels';
      case 'consonants':
        return 'Hindi Consonants';
      case 'combos':
        return 'Hindi Combinations';
      default:
        return 'Hindi Vowels & Consonants'; // title when mode == 'both'
    }
  }
// ============================================================================
  // Rebuild _visible and update counts.
  void _rebuildVisible() {
    _vowelCount = widget.letters
        .where((e) => (e.type ?? '').toLowerCase() == 'vowel')
        .length;
    _consonantCount = widget.letters
        .where((e) => (e.type ?? '').toLowerCase() == 'consonant')
        .length;

    final wantVowel  = _mode == 'vowels';
    final wantCons   = _mode == 'consonants';
    final wantCombos = _mode == 'combos';

    _visible = [];
    for (var i = 0; i < widget.letters.length; i++) {
      final t = (widget.letters[i].type ?? '').toLowerCase();
      final isVowel = t == 'vowel';
      final ok =
          _mode == 'both' ||
              (wantVowel && isVowel) ||
              (wantCons && !isVowel) ||
              (wantCombos && !isVowel); // combos = consonants only
      if (ok) _visible.add(i);
    }
    if (_visible.isEmpty) {
      _visible = List<int>.generate(widget.letters.length, (i) => i);
    }
    if (_visible.isNotEmpty) {
      if (!_visible.contains(index)) {
        index = _visible.first;
      }
    } else {
      index = 0;
    }
    setState(() {});
  }

  String? _formatHint(String? hint) {
    if (hint == null) return null;
    final s = hint.trim();
    if (s.isEmpty) return null;
    final dot = s.indexOf('.');
    if (dot >= 0 && dot < s.length - 1) {
      final first = s.substring(0, dot + 1).trim();
      final second = s.substring(dot + 1).trim();
      return '$first\n$second';
    }
    return s;
  }

  void _startInfoCountdown(int ms) {
    _infoCountdownTimer?.cancel();
    // Only show countdown when delay is at least 3 seconds and not in auto mode
    if (ms < 3000 || _autoMode) {
      setState(() => _infoRemainingMs = 0);
      return;
    }
    setState(() => _infoRemainingMs = ms);
    _infoCountdownTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_infoGateOpen) {
        t.cancel();
        setState(() => _infoRemainingMs = 0);
        return;
      }
      final next = _infoRemainingMs - 1000;
      setState(() => _infoRemainingMs = next > 0 ? next : 0);
      if (_infoRemainingMs <= 0) t.cancel();
    });
  }

  void _clearInfoCountdown() {
    _infoCountdownTimer?.cancel();
    _infoCountdownTimer = null;
    if (mounted && _infoRemainingMs != 0) {
      setState(() => _infoRemainingMs = 0);
    }
  }

  void _applyEffectiveTtsRateForMode() {
    try {
      if (!_slowMode) {
        if (_mode == 'combos') {
          // Auto 90 for combos — reflect in UI but DO NOT persist
          setState(() => _rateWpm = 90);
          widget.tts.rateWpm = 90;
          if (kDebugMode) debugPrint('[TTS] combos → 90 WPM (not persisted)');
        } else {
          // Restore user’s preferred non-combos rate and persist it
          final restore = _snap20(_rememberedNonComboWpm);
          setState(() => _rateWpm = restore);
          widget.tts.rateWpm = restore;
          // Option A: persist only non-combos rate
          widget.prefs.saveRate(restore);
          if (kDebugMode) debugPrint('[TTS] non-combos → $restore WPM (persisted)');
        }
      } else {
        if (kDebugMode) debugPrint('[TTS] slow=ON, keep turtle rate');
      }
    } catch (e) {
      if (kDebugMode) debugPrint('Failed to apply rate on mode switch: $e');
    }
  }

  void _debugComboCount() {
    int total = 0;
    final matraRoman = _buildMatraRomanMap(widget.letters);
    final matraApprox = _buildMatraApproxMap(widget.letters);
    final consonants = widget.letters
        .where((l) => (l.type ?? '').toLowerCase() == 'consonant')
        .toList();
    for (final c in consonants) {
      total += _buildCombosForConsonant(c, matraRoman, matraApprox).length;
    }
    debugPrint('🔢 Total combos = $total (from ${consonants.length} consonants × ${kMatraOrderCore.length} mātrās)');
  }

  // ===========================================================================

  @override
  Widget build(BuildContext context) {
    if (_visible.isEmpty) {
      _rebuildVisible();
    }
    final int effectiveIndex = (_visible.isNotEmpty)
        ? (_visible.contains(index) ? index : _visible.first)
        : index;
    final letter = widget.letters[effectiveIndex];
    final formattedHint = _formatHint(letter.hint);
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 48,
        leading: Builder(
          builder: (context) => IconButton(
            icon: const Icon(Icons.menu),
            tooltip: 'Menu',
            onPressed: () => Scaffold.of(context).openDrawer(),
          ),
        ),
        title: Text(_modeTitle),
      ),
      // Drawer with compact Playback Timing layout (use OPTION_COMPACT_LAYOUT markers to toggle standard vs compact)
      drawer: Drawer(
        child: SafeArea(
          child: ListView(
            padding: EdgeInsets.zero,
            children: [
              Container(
                color: Colors.blueGrey,
                padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                child: const Text('Menu',
                  style: TextStyle(color: Colors.white, fontSize: 20, fontWeight: FontWeight.w600),
                ),
              ),


              // ===== WPM SLIDER START =====
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 8, 8, 2),
                child: Text(
                  'Speech Rate (WPM)',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                ),
              ),
              Padding(
                padding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Icon(Icons.speed, size: 20),
                    Expanded(
                      child: Slider(
                        value: _rateWpm.toDouble(),
                        min: 60,
                        max: 220,
                        divisions: ((220 - 60) / 20).round(), // → 8 divisions for 20 WPM steps
                        label: '$_rateWpm WPM',
                        onChanged: _isPlaying ? null : (v) {
                          final snap = _snap20(v.round());
                          setState(() {
                            _rateWpm = snap;
                            _rememberedNonComboWpm = snap;
                          });
                          widget.tts.rateWpm = snap;
                        },
                        onChangeEnd: (v) async {
                          final next = _snap20(v.round());
                          await widget.prefs.saveRate(next);
                          if (mounted) {
                            setState(() {
                              _rateWpm = next;
                              _rememberedNonComboWpm = next;
                            });
                          }
                        },
                      ),
                    ),
                    Text(
                      '$_rateWpm',
                      style: const TextStyle(fontWeight: FontWeight.w600),
                    ),
                  ],
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(top: 8.0),
                child: Divider(height: 2, thickness: 0.6),
              ),
              // ===== WPM SLIDER END =====

              // ===== OPTION_COMPACT_LAYOUT_START =====
              // Compact Playback Timing section (smaller icons, tighter padding)
              const Padding(
                padding: EdgeInsets.fromLTRB(8, 8, 8, 2),
                child: Text(
                  'Repeats & Playback Timing',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                ),
              ),

              // Repeats control row
              Padding(
                padding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Repeats (1-10)'),
                    Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.remove, size: 18),
                          tooltip: 'Decrease repeats',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                              width: 28, height: 28),
                          visualDensity:
                          const VisualDensity(horizontal: -4, vertical: -4),
                          onPressed: _isPlaying
                              ? null
                              : () =>
                              _changeRepeats((_repeats - 1).clamp(1, 10)),
                        ),
                        const SizedBox(width: 6),
                        Text('$_repeats',
                            style:
                            const TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(width: 6),
                        IconButton(
                          icon: const Icon(Icons.add, size: 18),
                          tooltip: 'Increase repeats',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                              width: 28, height: 28),
                          visualDensity:
                          const VisualDensity(horizontal: -4, vertical: -4),
                          onPressed: _isPlaying
                              ? null
                              : () =>
                              _changeRepeats((_repeats + 1).clamp(1, 10)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),

              // Delay control row (500ms steps)
              Padding(
                padding:
                const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Play Delay (1 - 5 sec)'),
                    Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.remove, size: 18),
                          tooltip: 'Decrease delay',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                              width: 28, height: 28),
                          visualDensity:
                          const VisualDensity(horizontal: -4, vertical: -4),
                          onPressed: _isPlaying
                              ? null
                              : () =>
                              _changeDelayMs(
                                  (_delayMs - 500).clamp(1000, 5000)),
                        ),
                        const SizedBox(width: 6),
                        Text('${(_delayMs / 1000).toStringAsFixed(1)} sec',
                            style:
                            const TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(width: 6),
                        IconButton(
                          icon: const Icon(Icons.add, size: 18),
                          tooltip: 'Increase delay',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(
                              width: 28, height: 28),
                          visualDensity:
                          const VisualDensity(horizontal: -4, vertical: -4),
                          onPressed: _isPlaying
                              ? null
                              : () =>
                              _changeDelayMs(
                                  (_delayMs + 500).clamp(500, 5000)),
                        ),

                      ],
                    ),
                  ],
                ),
              ),
              // Info Delay control row (2000ms steps, 0..20000ms)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 0),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Info Delay (1 - 20 sec)'),
                    Row(
                      children: [
                        IconButton(
                          icon: const Icon(Icons.remove, size: 18),
                          tooltip: 'Decrease info delay',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                          visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                          onPressed: _isPlaying
                              ? null
                              : () => _changeInfoDelayMs((_infoDelayMs - 1000).clamp(1000, 20000)),
                        ),
                        const SizedBox(width: 6),
                        Text('${(_infoDelayMs / 1000).toStringAsFixed(1)} sec',
                            style: const TextStyle(fontWeight: FontWeight.w600)),
                        const SizedBox(width: 6),
                        IconButton(
                          icon: const Icon(Icons.add, size: 18),
                          tooltip: 'Increase info delay',
                          padding: EdgeInsets.zero,
                          constraints: const BoxConstraints.tightFor(width: 28, height: 28),
                          visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                          onPressed: _isPlaying
                              ? null
                              : () => _changeInfoDelayMs((_infoDelayMs + 1000).clamp(1000, 20000)),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              const Padding(
                padding: EdgeInsets.only(top: 8.0),
                child: Divider(height: 2, thickness: 0.6),
              ),
              // ===== OPTION_COMPACT_LAYOUT_END =====

              ListTile(
                leading: const Icon(Icons.info_outline),
                title: const Text('About'),
                onTap: () {
                  Navigator.of(context).pop();
                  showAboutDialog(
                    context: context,
                    applicationName: 'Hindi Alphabet',
                    applicationVersion: '0.1.0',
                    children: const [
                      Text(
                          'Learn to pronounce Hindi vowels and consonants, with audio.')
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      ),
      drawerEnableOpenDragGesture: true,
      body: SafeArea(
        child: LayoutBuilder(
          builder: (context, constraints) {
            // ✅ switch to Combos screen when selected
            if (_mode == 'combos') {
              return SingleChildScrollView(
                padding: const EdgeInsets.only(left: 8, right: 8),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: constraints.maxHeight),
                  child: SizedBox(
                    width: double.infinity,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.center,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        // Include the same Mode selection radio buttons
                        Padding(
                          padding: const EdgeInsets.only(top: 6.0, bottom: 6.0),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Tooltip(
                                message: 'Vowels ($_vowelCount)',
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Radio<String>(
                                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                                      value: 'vowels',
                                      // ignore: deprecated_member_use
                                      groupValue: _mode,
                                      onChanged: (v) {
                                        if (_uiLocked || v == null) return;
                                        _setMode(v);
                                      },
                                    ),
                                    const Text('स्वर', style: TextStyle(fontSize: 13)),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              Tooltip(
                                message: 'Consonants ($_consonantCount)',
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Radio<String>(
                                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                                      value: 'consonants',
                                      // ignore: deprecated_member_use
                                      groupValue: _mode,
                                      onChanged: (v) {
                                        if (_uiLocked || v == null) return;
                                        _setMode(v);
                                      },
                                    ),
                                    const Text('व्यंजन', style: TextStyle(fontSize: 13)),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              Tooltip(
                                message: 'Both vowels and consonants',
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Radio<String>(
                                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                                      value: 'both',
                                      // ignore: deprecated_member_use
                                      groupValue: _mode,
                                      onChanged: (v) {
                                        if (_uiLocked || v == null) return;
                                        _setMode(v);
                                      },
                                    ),
                                    const Text('दोनों', style: TextStyle(fontSize: 13)),
                                  ],
                                ),
                              ),
                              const SizedBox(width: 12),
                              Tooltip(
                                message: 'Consonant + Vowel combos',
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Radio<String>(
                                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                      visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                                      value: 'combos',
                                      // ignore: deprecated_member_use
                                      groupValue: _mode,
                                      onChanged: (v) {
                                        if (_uiLocked || v == null) return;
                                        _setMode(v);
                                      },
                                    ),
                                    const Text('संयुक्ताक्षर', style: TextStyle(fontSize: 13)),
                                  ],
                                ),
                              ),
                            ],
                          ),
                        ),
                        // Then show the combos-specific layout below the buttons
                        _buildCombosBody(constraints),
                      ],
                    ),
                  ),
                ),
              );
            }

            // 👇 normal screen for vowels/consonants/both
            return SingleChildScrollView(
              padding: const EdgeInsets.only(left: 8, right: 8),
              // padding: const EdgeInsets.only(left: 8, right: 8, bottom: 8),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: constraints.maxHeight),
                child: SizedBox(
                  width: double.infinity,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Mode selection radio buttons (compact, with tooltips)
                      Padding(
                        padding: const EdgeInsets.only(top: 6.0, bottom: 6.0),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Tooltip(
                              message: 'Vowels ($_vowelCount)',
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Radio<String>(
                                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                                    value: 'vowels',
                                    // ignore: deprecated_member_use
                                    groupValue: _mode,
                                    onChanged: (v) {
                                      if (v == null) return;
                                      _setMode(v);
                                    },
                                  ),
                                  const Text('स्वर', style: TextStyle(fontSize: 13)),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Tooltip(
                              message: 'Consonants ($_consonantCount)',
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Radio<String>(
                                    materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                    visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                                    value: 'consonants',
                                    // ignore: deprecated_member_use
                                    groupValue: _mode,
                                    onChanged: (v) {
                                      if (v == null) return;
                                      _setMode(v);
                                    },
                                  ),
                                  const Text('व्यंजन', style: TextStyle(fontSize: 13)),
                                ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Tooltip(
                              message: 'Both vowels and consonants',
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                            children: [
                              Radio<String>(
                                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                                value: 'both',
                                // ignore: deprecated_member_use
                                groupValue: _mode,
                                onChanged: _uiLocked ? null : (v) {
                                  if (v == null) return;
                                  _setMode(v);
                                },
                              ),
                              const Text('दोनों', style: TextStyle(fontSize: 13)),
                            ],
                              ),
                            ),
                            const SizedBox(width: 12),
                            Tooltip(
                              message: 'Consonant + Vowel combos',
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                            children: [
                              Radio<String>(
                                materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                visualDensity: const VisualDensity(horizontal: -4, vertical: -4),
                                value: 'combos',
                                // ignore: deprecated_member_use
                                groupValue: _mode,
                                onChanged: _uiLocked ? null : (v) {
                                  if (v == null) return;
                                  _setMode(v);
                                },
                              ),
                              const Text('संयुक्ताक्षर', style: TextStyle(fontSize: 13)),
                            ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      // Big symbol, responsive font size
                      Container(
                        child: Text(
                          letter.symbol,
                          textAlign: TextAlign.center,
                          textHeightBehavior: const TextHeightBehavior(
                            applyHeightToFirstAscent: false,
                            applyHeightToLastDescent: true,
                          ),
                          style: TextStyle(
                            // Larger Hindi symbol — target around 256 px max, scaled to 60% of screen width
                            fontSize: math.min(180.0,
                                MediaQuery
                                    .of(context)
                                    .size
                                    .width * 0.50),
                            height: 0.9,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      if (!_infoGateOpen && _infoRemainingMs >= 3000)
                        Padding(
                          padding: const EdgeInsets.only(top: 2.0, bottom: 4.0),
                          child: Text(
                            'Remember the character and listen:  ${(_infoRemainingMs / 1000).ceil()}…',
                            style: TextStyle(
                              fontSize: 14,
                              color: Colors.grey.shade700,
                              fontWeight: FontWeight.w600,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                      Column(
                        children: [
                          // ---- PRONUNCIATION (NON-COMBOS) ----
                          Visibility(
                            visible: (_mode != 'combos' && _infoGateOpen),
                            maintainState: true,
                            maintainAnimation: true,
                            maintainSize: true,
                            child: Container(
                              padding: const EdgeInsets.all(8),
                              margin: const EdgeInsets.only(top: 4, bottom: 2),
                              decoration: BoxDecoration(
                                color: Colors.blueGrey.shade50,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Builder(
                                builder: (context) {
                                  final sayLine = _buildSayLineSimple(letter);
                                  final hint = _formatHint(letter.hint);
                                  return Column(
                                    children: [
                                      Text(
                                        sayLine,
                                        textAlign: TextAlign.center,
                                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                                      ),
                                      if (hint != null)
                                        Padding(
                                          padding: const EdgeInsets.only(top: 6),
                                          child: Text(
                                            'Hint: $hint',
                                            textAlign: TextAlign.center,
                                            style: const TextStyle(fontSize: 16),
                                          ),
                                        ),
                                    ],
                                  );
                                },
                              ),
                            ),
                          ),

                          // --- NEW PRONUNCIATION UI for combos ---
                          Visibility(
                            visible: (_mode == 'combos' && _infoGateOpen),
                            maintainState: false,
                            maintainAnimation: false,
                            maintainSize: false,
                            child: Container(
                              padding: const EdgeInsets.fromLTRB(8, 8, 8, 6),
                              margin: const EdgeInsets.only(top: 4, bottom: 2),
                              decoration: BoxDecoration(
                                color: Colors.grey.shade50,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Column(
                                children: [
                                  if (letter.example != null)
                                    Text(
                                      letter.example!,
                                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                                      textAlign: TextAlign.center,
                                    ),
                                  if (letter.dependentForm != null &&
                                      letter.dependentForm!.trim().isNotEmpty)
                                    Padding(
                                      padding: const EdgeInsets.only(top: 4.0),
                                      child: RichText(
                                        textAlign: TextAlign.center,
                                        text: TextSpan(
                                          children: [
                                            const TextSpan(
                                              text: 'Dependent form: ',
                                              style: TextStyle(
                                                fontSize: 14,
                                                fontWeight: FontWeight.w500,
                                                color: Colors.black,
                                              ),
                                            ),
                                            TextSpan(
                                              text: letter.dependentForm!,
                                              style: const TextStyle(
                                                fontSize: 18,
                                                fontWeight: FontWeight.w600,
                                                color: Colors.black,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  const SizedBox.shrink(),
                                ],
                              ),
                            ),
                          ),

                          // ---- EXAMPLE (NON-COMBOS) — image + exemplar word; opens AFTER TTS ----
                          Visibility(
                            // AFTER — keep example visible during Repeat even while TTS runs
                            visible: (_mode != 'combos' && _exampleGateOpen && (!_ttsInProgress || _playedOnce)),
                            maintainState: true,
                            maintainAnimation: true,
                            maintainSize: true,
                            child: Padding(
                              padding: const EdgeInsets.only(top: 4.0, bottom: 0.0),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  // Debug marker
                                  Builder(
                                    builder: (_) {
                                      debugPrint('[Example][non-combos] mode=' + _mode +
                                          ' example="' + (letter.example ?? '') + '" slug=' + (letter.exampleNounSlug ?? 'null'));
                                      return const SizedBox.shrink();
                                    },
                                  ),

                                  // Example Image (by slug if present)
                                  if (letter.imageFileName != null)
                                    Builder(
                                      builder: (context) {
                                        final double w = MediaQuery.of(context).size.width * 0.65;
                                        debugPrint('[Example][non-combos][image] path=${letter.imageFileName} width=${w.toStringAsFixed(0)}');
                                        return Center(
                                          child: Container(
                                            width: w,
                                            child: Image.asset(
                                              letter.imageFileName!,
                                              fit: BoxFit.contain,
                                              errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                                            ),
                                          ),
                                        );
                                      },
                                    ),
                                  // const SizedBox(height: 12),
                                  // Example Word
                                  if (letter.example != null)
                                    Text(
                                      letter.example!,
                                      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w600),
                                      textAlign: TextAlign.center,
                                    ),
                                ],
                              ),
                            ),
                          ),
                          // const SizedBox(height: 16),
                        ],
                      )
                    ],
                  ),
                ),
              ),
            );
          },
        ),
      ),
      bottomNavigationBar: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 20), // bottom +8
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Tooltip(
                message: 'Previous',
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF6270BB),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 10),
                  ),
                  onPressed: (!_uiLocked && !_autoMode) ? _prevLetter : null,
                  child: const Icon(Icons.chevron_left, size: 30),
                ),
              ),
              const SizedBox(width: 12),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.indigo, // 6270BBFF
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(
                      horizontal: 20, vertical: 10),
                ),
                onPressed: (!_uiLocked && !_autoMode) ? _playSound : null,
                child: Text(
                  _playedOnce ? 'Repeat' : 'Play',
                  style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
              const SizedBox(width: 12),
              Tooltip(
                message: 'Next',
                child: ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF6270BB),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 20, vertical: 10),
                  ),
                  onPressed: (!_uiLocked && !_autoMode) ? _nextLetter : null,
                  child: const Icon(Icons.chevron_right, size: 30),
                ),
              ),
              // 🐢 Slow TTS button
              const SizedBox(width: 12),
              Tooltip(
                message: 'Slower playback - click on/off',
                child: TextButton(
                  style: ButtonStyle(
                    backgroundColor: WidgetStateProperty.resolveWith<Color?>(
                      (states) {
                        if (states.contains(WidgetState.disabled)) {
                          return Colors.grey.shade200;
                        }
                        return _slowMode ? Colors.indigo.shade100 : null;
                      },
                    ),
                    foregroundColor: WidgetStateProperty.resolveWith<Color?>(
                      (states) {
                        if (states.contains(WidgetState.disabled)) {
                          return Colors.grey;
                        }
                        return _slowMode ? Colors.indigo.shade900 : Colors.indigo;
                      },
                    ),
                  ),
                  onPressed: !_uiLocked ? _toggleSlowTts : null,
                  child: const Text('🐢', style: TextStyle(fontSize: 30)),
                ),
              ),
              const SizedBox(width: 12),
              ChoiceChip(
                label: const Text(
                  'Auto',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                selected: _autoMode,
                selectedColor: Color(0xFFE8EAF6), // indigo.shade100 equivalent without dependency
                labelStyle: TextStyle(
                  color: _autoMode ? const Color(0xFF1A237E) : Colors.indigo, // shade900 vs base
                  fontWeight: FontWeight.w600,
                ),
                onSelected: _uiLocked ? null : (_) {
                  _toggleAuto();
                },
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Pick the default combo for a consonant: prefer inherent 'a' (no mātrā), else first available.
  ComboItem? _defaultComboFor(HindiLetter consonant) {
    final matraRoman = _buildMatraRomanMap(widget.letters);
    final matraApprox = _buildMatraApproxMap(widget.letters);
    final list = _buildCombosForConsonant(consonant, matraRoman, matraApprox);
    // Prefer the inherent 'a' combo if available
    for (final c in list) {
      if (c.matra.isEmpty) return c;
    }
    return list.isNotEmpty ? list.first : null;
  }

  Future<void> _play() async {
    final bool isCombos = (_mode == 'combos');

    if (isCombos) {
      await _playCombos();
      return;
    }

    if (!_letterPrimed) {
      await _playFirstTimeForLetter();
    } else {
      await _playRepeatForLetter();
    }
  }


  Future<void> _playFirstTimeForLetter() async {
    setState(() {
      _isPlaying = true;
      _ttsInProgress = true;
      _exampleGateOpen = false; // hide exemplar until TTS completes (first time)
      _hardUiLock = true;         // 🔒 lock all controls during full first-time sequence
    });

    // Play Delay
    final int pause = (_delayMs < 0 ? 0 : _delayMs);
    if (pause > 0) {
      await Future.delayed(Duration(milliseconds: pause));
      if (!mounted) return;
    }
    if (!mounted) return;

    // Show pronunciation and DWELL for Info Delay before speaking
    setState(() {
      _infoGateOpen = true; // reveal pronunciation block now
    });

    // Use Info Delay as the dwell time on the pronunciation
    final int dwell = (_infoDelayMs < 1000 ? 1000 : _infoDelayMs);
    if (dwell > 0) {
      await Future.delayed(Duration(milliseconds: dwell));
      if (!mounted) return;
    }

    try {
      final currentLetter = widget.letters[index];
      final speakTarget = currentLetter.symbol;
      debugPrint('[TTS][first-time] speak="$speakTarget" mode=$_mode');
      await widget.tts.speakRepeats(speakTarget);
      if (!mounted) return;
    } catch (e, st) {
      debugPrint('TTS error (first-time): $e');
      debugPrint(st.toString());
    }

    if (!mounted) return;
    setState(() {
      _exampleGateOpen = true;   // reveal image + exemplar after TTS
      _letterPrimed = true;
      _modePrimed = true;
      _playedOnce = true;        // button text becomes Repeat
      _ttsInProgress = false;
      _isPlaying = false;
    });

    // Add a short dwell before exemplar speech to match Play Delay
    final int exemplarPause = (_delayMs < 0 ? 0 : _delayMs);
    if (exemplarPause > 0) {
      await Future.delayed(Duration(milliseconds: exemplarPause));
      if (!mounted) return;
    }

    // Automatically speak exemplar if available
    final currentLetter = widget.letters[index];
    final _currentExemplar = _extractDevanagari(currentLetter.example);
    if (_currentExemplar != null && _currentExemplar.isNotEmpty) {
      debugPrint('[TTS] auto-trigger exemplar');
      await _speakExemplarOnce(currentLetter.symbol, _currentExemplar);

      // ✅ Add a dwell here so Auto mode waits before moving on
      if (_autoMode) {
        final int postExemplarPause = (_infoDelayMs * 2).clamp(1000, 6000);
        await Future.delayed(Duration(milliseconds: postExemplarPause));
        if (!mounted) return;
      }
    }
    // 🔓 unlock after exemplar/pauses
    if (mounted) {
      setState(() { _hardUiLock = false; });
    }
  }
  // Extract the first (or longest) contiguous Devanagari span from a mixed exemplar string.
  String? _extractDevanagari(String? exemplar) {
    if (exemplar == null) return null;
    final re = RegExp(r'[\u0900-\u097F\u1CD0-\u1CF6\u1CF8-\u1CF9\u200C\u200D]+');
    final matches = re.allMatches(exemplar);
    if (matches.isEmpty) return null;
    // Pick the longest match for safety
    RegExpMatch best = matches.first;
    for (final m in matches) {
      if (m.end - m.start > best.end - best.start) best = m;
    }
    final raw = exemplar.substring(best.start, best.end);
    // Trim ZWJ/ZWNJ that sometimes cling to edges
    return raw.replaceAll(RegExp('[\u200C\u200D]'), '').trim();
  }

  /// Speak a single Hindi word once at a slightly slower, clear rate, with pauses for clarity.
  Future<void> _speakExemplarOnce(String symbol, String exemplar) async {
    // Speak: "<symbol> [pause] as in [pause] <exemplar>"
    final int prevWpm = widget.tts.rateWpm;
    try {
      debugPrint('[TTS][exemplar] starting at WPM=$prevWpm');
      // Slow down exemplar speech to half speed but clamp into [30, 100] WPM.
      widget.tts.rateWpm = (prevWpm * 0.5).round().clamp(30, 100);
      debugPrint('[TTS][exemplar] slowed rateWpm=${widget.tts.rateWpm}');
      widget.tts.repeats = 1;
      widget.tts.gap = const Duration(milliseconds: 0);

      const pause = Duration(milliseconds: 0);
      await Future.delayed(Duration(milliseconds: 1500)); // pre-pause for clarity

      // 1) Say the character
      await widget.tts.speakRepeats(symbol);
      await Future.delayed(pause);

      // 2) Say "as in"
      await widget.tts.speakRepeats(', as in, ');
      await Future.delayed(pause);

      // 3) Say the exemplar word (Hindi)
      await widget.tts.speakRepeats(exemplar);

      await Future.delayed(pause); // post-pause
      debugPrint('[TTS][exemplar] finished at WPM=${widget.tts.rateWpm}');
    } catch (e, st) {
      debugPrint('TTS error (exemplar): $e');
      debugPrint(st.toString());
    } finally {
      // Restore normal settings for subsequent plays
      try {
        widget.tts.rateWpm = prevWpm;
        debugPrint('[TTS][exemplar] restored rateWpm=$prevWpm');
        widget.tts.repeats = _repeats;
        widget.tts.gap = Duration(milliseconds: _delayMs);
      } catch (_) {}
    }
  }

  Future<void> _playRepeatForLetter() async {
    // IMPORTANT: do NOT hide the example during repeat
    setState(() {
      _isPlaying = true;
      _ttsInProgress = true;
      _hardUiLock = true;   // 🔒 lock controls during repeat TTS
    });

    try {
      final currentLetter = widget.letters[index];
      final speakTarget = currentLetter.symbol;
      debugPrint('[TTS][repeat] speak="$speakTarget" mode=$_mode');
      await widget.tts.speakRepeats(speakTarget);
      if (!mounted) return;
    } catch (e, st) {
      debugPrint('TTS error (repeat): $e');
      debugPrint(st.toString());
    }

    if (!mounted) return;

    // Ensure example (image + word) is visible during Repeat as well
    setState(() {
      _exampleGateOpen = true;
    });

    // Add the same short dwell before exemplar speech as on first-time Play
    final int exemplarPause = (_delayMs < 0 ? 0 : _delayMs);
    if (exemplarPause > 0) {
      await Future.delayed(Duration(milliseconds: exemplarPause));
      if (!mounted) return;
    }

    // Speak the exemplar sequence if available: "<symbol> [pause] as in [pause] <exemplar>"
    final currentLetter = widget.letters[index];
    final String? _currentExemplar = _extractDevanagari(currentLetter.example);
    if (_currentExemplar != null && _currentExemplar.isNotEmpty) {
      await _speakExemplarOnce(currentLetter.symbol, _currentExemplar);
      if (!mounted) return;
    }

    // Now finish and unlock UI
    setState(() {
      _ttsInProgress = false;
      _isPlaying = false;
      _playedOnce = true; // stays Repeat
      _hardUiLock = false;  // 🔓 unlock after repeat sequence completes
    });
  }

  Future<void> _playCombos() async {
    setState(() {
      _isPlaying = true;
      _ttsInProgress = true;
      _comboInfoVisible = false; // hide until TTS completes
      _exampleGateOpen = false;  // exemplar not used in combos
      _hardUiLock = true;   // 🔒 lock controls during combo TTS
    });

    // Always dwell for Info Delay in combos before TTS; open pronunciation then dwell
    setState(() => _infoGateOpen = true);
    if (_infoDelayMs > 0) {
      await Future.delayed(Duration(milliseconds: _infoDelayMs));
      if (!mounted) return;
    }

    // Play Delay
    final int pause = (_delayMs < 0 ? 0 : _delayMs);
    if (pause > 0) {
      await Future.delayed(Duration(milliseconds: pause));
      if (!mounted) return;
    }

    try {
      final currentLetter = widget.letters[index];
      final speakTarget = (_activeCombo?.syllable ?? currentLetter.symbol);
      debugPrint('[TTS][combos] speak="$speakTarget"');
      // Combo-specific rate
      if (!_slowMode) {
        const int comboWpm = 90;
        widget.tts.rateWpm = comboWpm;
      }
      widget.tts.repeats = _repeats;
      widget.tts.gap = Duration(milliseconds: _delayMs);
      await widget.tts.speakRepeats(speakTarget);
      if (!mounted) return;
    } catch (e, st) {
      debugPrint('TTS error (combos): $e');
      debugPrint(st.toString());
    }

    if (!mounted) return;
    setState(() {
      _ttsInProgress = false;
      _isPlaying = false;
      _comboInfoVisible = true; // show after TTS
      _hardUiLock = false;  // 🔓 unlock after combo TTS completes
    });
  }


  void _playNextOrPrevious({required bool next}) {
    if (_isPlaying) return;
    if (_visible.isEmpty) return;

    int cur = index;
    if (!_visible.contains(cur)) {
      cur = _visible.first;
      setState(() => index = cur);
    }

    final currentPos = _visible.indexOf(cur);
    final targetPos = next
        ? (currentPos + 1) % _visible.length
        : (currentPos - 1 + _visible.length) % _visible.length;

    setState(() => index = _visible[targetPos]);

    _resetInfoGateForCurrentLetter(); // sets _letterPrimed=false and closes example

    if (_autoMode) {
      _maybeAutoPlayAfterNavigate();
      return;
    }

    // Treat navigation as if Play had been pressed once in this mode:
    // - Make the button show "Repeat" immediately
    // - Consider the new letter "primed" for subsequent presses
    setState(() {
      _modePrimed = true;
      _playedOnce = true;   // label shows Repeat
      _letterPrimed = true; // state reflects "as if Play had been pressed"
    });

    // Still run the full first-time sequence for the new letter:
    // delay → pronunciation → TTS → reveal example
    _playFirstTimeForLetter();
  }

  void _prev() => _playNextOrPrevious(next: false);
  void _next() => _playNextOrPrevious(next: true);

  void _maybeAutoPlayAfterNavigate() {
    if (_autoMode) return;
    if (!_playedOnce || _isPlaying) return;
    // Cancel any pending auto-play to debounce rapid navigation taps
    _navAutoTimer?.cancel();
    final ms = (_delayMs ~/ 2);
    final clamped = ms < 0 ? 0 : (ms > 10000 ? 10000 : ms);
    _navAutoTimer = Timer(Duration(milliseconds: clamped), () {
      if (!mounted || _isPlaying) return;
      _play();
    });
  }

  void _resetInfoGateForCurrentLetter() {
    _infoGateTimer?.cancel();
    _clearInfoCountdown();

    // New unified behavior: on a new letter, both gates start CLOSED.
    _letterPrimed = false;

    debugPrint('InfoGate reset (no timer): delay=${_infoDelayMs} ms -> CLOSED');

    setState(() {
      _infoGateOpen = false;   // always closed initially; pronunciation opens during Play
      _exampleGateOpen = false;
      _activeCombo = null;
    });

    debugPrint('[Gate] resetForLetter: info=$_infoGateOpen, example=$_exampleGateOpen, activeComboCleared=${_activeCombo == null}');
  }


  // Global UI lock: disables all controls while any TTS (incl. exemplar) is running
  // bool _uiLocked = false;

  void _toggleAuto() {
    final bool turningOn = !_autoMode;

    if (!turningOn) {
      // (1) Hard cancel immediately
      setState(() {
        _autoMode = false;
        _hardUiLock = false; // ensure buttons are usable again
      });

      // Stop all timers
      _autoAdvanceTimer?.cancel();
      _autoAdvanceTimer = null;
      _navAutoTimer?.cancel();
      _navAutoTimer = null;
      _infoGateTimer?.cancel();
      _infoGateTimer = null;
      _infoCountdownTimer?.cancel();
      _infoCountdownTimer = null;

      // Best-effort: stop any in-flight TTS
      try {
        widget.tts.stop();
      } catch (_) {}

      // Close gates so UI reflects "stopped" state
      if (mounted) {
        setState(() {
          _isPlaying = false;
          _ttsInProgress = false;
          // keep pronunciation block state; hide exemplar to avoid flicker
          _exampleGateOpen = false;
        });
      }

      // (3) Brief toast to communicate the stop
      if (mounted) {
        ScaffoldMessenger.of(context).hideCurrentSnackBar();
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Auto mode stopping....'),
            duration: Duration(milliseconds: 2000),
            behavior: SnackBarBehavior.floating,
          ),
        );
      }
      return;
    }

    // Turning ON → stop anything in-flight, then start auto loop from current item
    try {
      widget.tts.stop();
    } catch (_) {}
    _autoAdvanceTimer?.cancel();
    _navAutoTimer?.cancel();
    _infoGateTimer?.cancel();
    _infoCountdownTimer?.cancel();
    if (mounted) {
      setState(() {
        _isPlaying = false;
        _ttsInProgress = false;
      });
    }

    setState(() { _autoMode = true; });
    _startAutoAdvance(startFromCurrent: true);
  }

  void _startAutoAdvance({bool startFromCurrent = true}) {
    _autoAdvanceTimer?.cancel();
    bool first = startFromCurrent;
    void cycle() async {
      if (!mounted || !_autoMode) return;
      // Ensure example is visible after TTS in Auto
      if (!mounted || !_autoMode) return;
      setState(() { _exampleGateOpen = true; });
      // Dwell on the example AFTER it is visible — use 2 × Info Delay (min 1s)
      // Only dwell if we've already shown an example for the current item.
      final int dwell = ((_infoDelayMs < 1000 ? 1000 : _infoDelayMs) * 2);
      if (mounted && _autoMode && !_isPlaying && _playedOnce && _exampleGateOpen) {
        await Future.delayed(Duration(milliseconds: dwell));
        if (!mounted || !_autoMode) return;
      }
      if (_isPlaying) {
        // If TTS is in progress, check again shortly.
        _autoAdvanceTimer = Timer(const Duration(milliseconds: 150), cycle);
        if (!mounted || !_autoMode) return;
        return;
      }
      // On first loop when Auto just started, begin from the current item (no advance).
      if (first) {
        first = false;
      } else {
        _next();
      }
      // Let _play() handle opening the info gate and dwelling for Info Delay
      await _play();
      if (!mounted || !_autoMode) return;
      _autoAdvanceTimer = Timer(const Duration(milliseconds: 0), cycle);
    }
    cycle();
  }

  void _stopAutoAdvance() {
    _autoAdvanceTimer?.cancel();
    _autoAdvanceTimer = null;
  }

  @override
  void dispose() {
    _navAutoTimer?.cancel();
    _infoGateTimer?.cancel();
    _infoCountdownTimer?.cancel();
    _stopAutoAdvance();
    super.dispose();
  }

  // Wrappers to match UI callback names used in IconButtons
  void _prevLetter() => _prev();

  void _nextLetter() => _next();

  void _playSound() => _play();

  // Toggle slow TTS mode with segmented playback when ON
  void _toggleSlowTts() async {
    setState(() {
      _slowMode = !_slowMode;
    });
    if (_slowMode) {
      debugPrint('🐢 Slow TTS toggled ON → segmented phoneme mode');
      await widget.tts.activateTurtle();
      // Break the symbol into phonemes or syllables for clarity.
      final symbol = widget.letters[index].symbol;
      final segments = _segmentPhonemes(symbol);
      debugPrint('🐢 Segmented into ${segments.length} parts: $segments');
      for (final s in segments) {
        await widget.tts.speakRepeats(s);
        await Future.delayed(const Duration(milliseconds: 500));
      }
    } else {
      debugPrint('🐢 Slow TTS toggled OFF → normal mode');
      await widget.tts.deactivateTurtle();
      try {
        final int effWpm = (_mode == 'combos') ? 90 : _rateWpm.clamp(60, 220);
        widget.tts.rateWpm = effWpm;
        if (kDebugMode) {
          debugPrint('[TTS] slow OFF → apply rateWpm=$effWpm (mode=$_mode)');
        }
      } catch (e) {
        if (kDebugMode) debugPrint('Failed to apply rate after slow OFF: $e');
      }
    }
  }

  /// Helper to roughly segment a Hindi symbol into phoneme or syllable parts.
  List<String> _segmentPhonemes(String text) {
    // For simple Hindi letters, treat each combining character as a segment.
    final buffer = <String>[];
    final runes = text.runes.toList();
    for (int i = 0; i < runes.length; i++) {
      final ch = String.fromCharCode(runes[i]);
      // Basic heuristic: if it's a vowel sign (matra), attach it to the previous character.
      if (RegExp(r'[\u093e-\u094c\u0962\u0963]').hasMatch(ch) &&
          buffer.isNotEmpty) {
        buffer[buffer.length - 1] += ch;
      } else {
        buffer.add(ch);
      }
    }
    return buffer;
  }

  // Extract exemplar word after "as in ..." and strip quotes.
  String _asInWord(String raw) {
    var s = raw.trim();
    // Find "as in ..." portion case-insensitively
    final m = RegExp(r'\bas in\b\s+(.+)$', caseSensitive: false).firstMatch(s);
    s = (m != null ? m.group(1)! : s).trim();
    // Strip any surrounding quotes from start/end of the exemplar
    s = s.replaceAll(RegExp(r'''^['"]+|['"]+$'''), '');
    // Remove any remaining stray quotes inside
    s = s.replaceAll(RegExp(r'''['"]'''), '');
    return s.trim();
  }

  // Build uniform "Say: 'X' as in word" for non-combos modes.
  String _buildSayLineSimple(HindiLetter letter) {
    final isCons = (letter.type ?? '').toLowerCase() == 'consonant';
    final roman = isCons ? _romanBase(letter) : (letter.pronunciation ?? '').trim();
    final approx = (letter.englishApprox ?? '').trim();
    final word = _asInWord(approx);
    return word.isEmpty ? "Say: '$roman'" : "Say: '$roman' as in $word";
  }


// ────────────────── Combos (core-only) helpers ──────────────────

  // Bare roman for a consonant: strip a single trailing 'a' if present (e.g., 'ka' -> 'k')
  String _romanBase(HindiLetter c) {
    final t = (c.type ?? '').toLowerCase();
    final p = (c.pronunciation ?? '').trim();
    if (t != 'consonant' || p.isEmpty) return p;
    if (p.endsWith('a') && p.length > 1) {
      return p.substring(0, p.length - 1);
    }
    return p;
  }

  // Compose the Say: line for combos
  String _composeSayLine(HindiLetter consonant, ComboItem combo) {
    final consWord = _asInWord((consonant.englishApprox ?? '').trim());
    final vowWord  = _asInWord((combo.vowelApprox ?? '').trim());

    final parts = <String>[];
    parts.add(consWord.isNotEmpty
        ? "'${combo.baseRoman}' as in $consWord"
        : "'${combo.baseRoman}'");
    parts.add(vowWord.isNotEmpty
        ? "'${combo.vowelRoman}' as in $vowWord"
        : "'${combo.vowelRoman}'");

    return 'Say: ${parts.join('; ')}';
  }

  // Map mātrā sign -> preferred double-letter roman (only for vowels present in data)
  Map<String, String> _buildMatraRomanMap(List<HindiLetter> all) {
    final map = <String, String>{};
    for (final v in all.where((l) => (l.type ?? '').toLowerCase() == 'vowel')) {
      final m = v.dependentForm ?? '';
      if (kMatraRoman.containsKey(m)) {
        map[m] = kMatraRoman[m]!;
      }
    }
    // Ensure inherent 'अ' (no mātrā) present
    map.putIfAbsent('', () => kMatraRoman['']!);
    return map;
  }

  // Map mātrā sign -> English approx (from vowel records), with a sensible fallback for inherent 'a'
  Map<String, String> _buildMatraApproxMap(List<HindiLetter> all) {
    final map = <String, String>{};
    for (final v in all.where((l) => (l.type ?? '').toLowerCase() == 'vowel')) {
      final m = v.dependentForm ?? '';
      final approx = (v.englishApprox ?? '').trim();
      if (m.isNotEmpty && approx.isNotEmpty) {
        map[m] = approx;
      }
    }
    // Try to source inherent 'a' approx from data; otherwise fallback
    final inherentApprox = all
        .where((l) => (l.type ?? '').toLowerCase() == 'vowel')
        .where((l) => (l.dependentForm ?? '') == '' || l.symbol == 'अ')
        .map((l) => (l.englishApprox ?? '').trim())
        .firstWhere((s) => s.isNotEmpty, orElse: () => "as in 'umbrella'");
    map[''] = inherentApprox;
    return map;
  }

  List<ComboItem> _buildCombosForConsonant(
      HindiLetter consonantLetter,
      Map<String, String> matraRoman,
      Map<String, String> matraApprox,
  ) {
    final out = <ComboItem>[];
    final baseRoman = _romanBase(consonantLetter);
    final baseDev   = consonantLetter.symbol;
    for (final m in kMatraOrderCore) {
      final vRoman = matraRoman[m];
      if (vRoman == null) continue; // skip unavailable/unsupported mātrās
      final syl = '$baseDev$m';
      final rom = '$baseRoman$vRoman';
      final vApprox = matraApprox[m];
      out.add(ComboItem(
        base: baseDev,
        matra: m,
        syllable: syl,
        vowelKey: vRoman,
        roman: rom,
        baseRoman: baseRoman,
        vowelRoman: vRoman,
        vowelApprox: vApprox,
      ));
    }
    return out;
  }

  Future<void> _playCombo(ComboItem combo) async {
    // Close example gate immediately to prevent pre-TTS flash on rebuilds
    setState(() {
      _ttsInProgress = true;
      _isPlaying = true;
      _exampleGateOpen = false;
      _comboInfoVisible = false;   // ← ADD (important)
    });
    debugPrint('[Gate] _playCombo(): force example CLOSED at entry');
    // If something is already speaking, ignore this tap.
    if (_ttsInProgress) {
      debugPrint('TTS already playing (combo); ignoring chip tap for "${combo.syllable}"');
      return;
    }
    setState(() { _exampleGateOpen = false; });
    debugPrint('[Gate] _playCombo(): force example CLOSED at entry');
    // Honor Info Delay gate like normal play
    if (!_infoGateOpen && _infoDelayMs > 0) {
      debugPrint('Play combo with gate CLOSED -> waiting InfoDelay=$_infoDelayMs ms before reveal + TTS');
      _infoGateTimer?.cancel();
      _startInfoCountdown(_infoDelayMs);
      await Future.delayed(Duration(milliseconds: _infoDelayMs));
      if (!mounted) return;
      _clearInfoCountdown();
      setState(() => _infoGateOpen = true); // show pronunciation group
    }

    // Configure TTS rate/gap for combos. Do not set playing flags yet.
    try {
      if (_slowMode) {
        if (kDebugMode) debugPrint('[TTS][combo] slow=ON → keep turtle rate');
      } else {
        const int comboWpm = 90;
        widget.tts.rateWpm = comboWpm;
        if (kDebugMode) debugPrint('[TTS][combo] slow=OFF → set rateWpm=$comboWpm');
      }
      widget.tts.repeats = _repeats;
      widget.tts.gap = Duration(milliseconds: _delayMs);
    } catch (e) {
      if (kDebugMode) debugPrint('Error setting TTS params (combo): $e');
    }

    // Pre-TTS pause (same behavior as normal play)
    debugPrint('Pre-TTS pause (combo): waiting $_delayMs ms before speaking.');
    await Future.delayed(Duration(milliseconds: _delayMs));

    // Now we are about to actually speak — flip flags here so Play doesn't disable early.
    if (!mounted) return;
    setState(() {
      _playedOnce = true;     // makes the button label show Repeat next time
      _isPlaying = true;
      _ttsInProgress = true;
      _exampleGateOpen = false; // will open after TTS completes
    });

    try {
      final speakTarget = combo.syllable; // always speak the tapped combo
      debugPrint('TTS speak target (combo): "$speakTarget"');
      await widget.tts.speakRepeats(speakTarget);
      // if (mounted) {
      //   setState(() => _exampleGateOpen = true); // reveal examples only after TTS
      // }
      debugPrint('[Gate] _play(): TTS complete -> open example gate. example=$_exampleGateOpen');
    } catch (e, stack) {
      debugPrint('Error during TTS playback (combo): $e');
      debugPrint('$stack');
    } finally {
      if (mounted) {
        setState(() {
          _ttsInProgress = false;
          _isPlaying = false;

          if (_mode == 'combos') {
            // Only combos use ComboInfoCard
            _comboInfoVisible = true;
            _exampleGateOpen = false;
          } else {
            // Vowels, Consonants, Both all show example AFTER TTS
            _exampleGateOpen = true;
            _comboInfoVisible = false;
          }
        });
      }
    }
  }

  Widget _buildCombosBody(BoxConstraints constraints) {
    if (_visible.isEmpty) {
      _rebuildVisible();
    }
    final int effectiveIndex = (_visible.isNotEmpty)
        ? (_visible.contains(index) ? index : _visible.first)
        : index;
    final letter = widget.letters[effectiveIndex]; // consonant expected
    final matraRoman = _buildMatraRomanMap(widget.letters);
    final matraApprox = _buildMatraApproxMap(widget.letters);
    final combos = _buildCombosForConsonant(letter, matraRoman, matraApprox);

    final double bigSize = (constraints.maxWidth * 0.22).clamp(56.0, 160.0);
    final formattedHint = _formatHint(letter.hint);
    final btnLabelDebug = _isPlaying ? 'Repeat' : 'Play';
    if (kDebugMode) {
      debugPrint('[PlayLabel] build: mode=$_mode, isPlaying=$_isPlaying -> label="$btnLabelDebug"');
    }

    return SingleChildScrollView(
      padding: const EdgeInsets.only(left: 8, right: 8),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: constraints.maxHeight),
        child: SizedBox(
          width: double.infinity,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              // Big glyph: show selected combo syllable if chosen, else base consonant
              Padding(
                padding: const EdgeInsets.only(top: 18.0, bottom: 16.0),
                child: Column(
                  children: [
                    if (_activeCombo != null && _activeCombo!.matra.isNotEmpty)
                      ComboGlyphHighlight(
                        base: letter.symbol,
                        syllable: _activeCombo!.syllable,
                        matra: _activeCombo!.matra,
                        size: bigSize,
                      )
                    else
                      Builder(
                        builder: (ctx) {
                          final text = _activeCombo?.syllable ?? letter.symbol;
                          final style = TextStyle(
                            fontSize: bigSize,
                            fontWeight: FontWeight.w700,
                            color: Colors.black, // hard black for bare consonant
                            height: 1.0,
                          );
                          final tp = TextPainter(
                            text: TextSpan(text: text, style: style),
                            textDirection: Directionality.of(ctx),
                            textAlign: TextAlign.center,
                          )..layout();
                          // if (kDebugMode) {
                          //   debugPrint('[Combos big glyph][bare via painter] size=${tp.size} color=${style.color}');
                          // }
                          // Center the painted glyph in the available width by using an Align.
                          return Align(
                            alignment: Alignment.center,
                            child: SizedBox(
                              width: tp.size.width,
                              height: tp.size.height,
                              child: CustomPaint(
                                painter: _BareGlyphPainter(tp, Offset.zero),
                              ),
                            ),
                          );
                        },
                      ),
                  ],
                ),
              ),

              // Combos as chips (tap to play)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Center(
                  child: Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 8,
                    runSpacing: 8,
                    children: combos.map((combo) {
                      final isSel = _activeCombo?.syllable == combo.syllable;
                      return ChoiceChip(
                        label: Text(
                          combo.syllable,
                          style: const TextStyle(fontSize: 18),
                        ),
                        selected: isSel,
                        showCheckmark: false,
                        onSelected: (_) async {
                          // If TTS is already speaking, ignore chip taps
                          if (_ttsInProgress) return;

                          setState(() {
                            _activeCombo = combo;
                            _comboInfoVisible = false; // hide info immediately in combo mode
                          });

                          debugPrint('[Combo] Chip selected "${combo.syllable}" → speak now');
                          await _play();
                        },

                      );
                    }).toList(),
                  ),
                ),
              ),

              const SizedBox(height: 8),

              // Group 1 — Pronunciation (after Info gate)
              Visibility(
                visible: (_mode == 'combos' && _infoGateOpen),
                maintainState: false,
                maintainAnimation: false,
                maintainSize: false,
                child: Container(
                  padding: const EdgeInsets.all(8),
                  margin: const EdgeInsets.symmetric(vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.blueGrey.shade50,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: Colors.green, width: 3), // <<< diagnostic border
                  ),
                  child: Column(
                    // --- NEW PRONUNCIATION UI for combos ---
                    children: [
                      if (_activeCombo != null) ...[
                        Padding(
                          padding: const EdgeInsets.only(bottom: 4),
                          child: Text(
                            _activeCombo!.roman,                  // e.g., "kee"
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w800),
                          ),
                        ),
                        Text(
                          _composeSayLine(letter, _activeCombo!), // e.g., Say: 'k' … ; 'ee' …
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                        ),
                      ] else ...[
                        const Text(
                          'Tap a combination above to see its transliteration',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 14, fontStyle: FontStyle.italic),
                        ),
                      ],
                      if (formattedHint != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            'Hint: $formattedHint',
                            textAlign: TextAlign.center,
                            style: const TextStyle(fontSize: 16),
                          ),
                        ),
                    ],
                  ),
                ),
              ),

              // ───── Group 2: Example Block (vowels / consonants / both only — never combos) ─────
              // Keep visible during Repeat (after first run) even while TTS is playing.
              Visibility(
                visible: (_mode != 'combos' && _exampleGateOpen && (!_ttsInProgress || _playedOnce)),
                maintainState: false,
                maintainAnimation: false,
                maintainSize: false,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 12.0),
                  child: Column(
                    children: [
                      // Debug print — tells us exactly what data is available
                      Builder(
                        builder: (_) {
                          debugPrint('[Example] mode=$_mode example="${letter.example}" slug=${letter.exampleNounSlug}');
                          return const SizedBox.shrink();
                        },
                      ),

                      const SizedBox(height: 12),

                      // Example Word (Hindi script)
                      if (letter.example != null)
                        Text(
                          letter.example!,
                          style: const TextStyle(fontSize: 28, fontWeight: FontWeight.w600),
                          textAlign: TextAlign.center,
                        ),
                    ],
                  ),
                ),
              ),

              // Group 2 — COMBO INFO CARD (only after TTS, combos mode only)
              Visibility(
                visible: (_comboInfoVisible && !_ttsInProgress && ComboRepository.hasData),
                maintainState: true,
                maintainAnimation: true,
                maintainSize: true,
                child: Padding(
                  padding: const EdgeInsets.only(top: 6.0, bottom: 0.0),
                  child: Builder(
                    builder: (context) {
                      final String comboKey = (_activeCombo?.syllable ?? letter.symbol).trim();
                      final ce = ComboRepository.get(comboKey);

                      debugPrint('[ComboInfo][build] visible=${_comboInfoVisible && !_ttsInProgress}, '
                          'gate=$_comboInfoVisible, tts=$_ttsInProgress, key=$comboKey');

                      if (!ComboRepository.hasData) return const SizedBox.shrink();
                      if (ce == null) return const SizedBox.shrink();

                      return ComboInfoCard(entry: ce, comboKey: comboKey);
                    },
                  ),
                ),
              ),

              const SizedBox(height: 16),
            ],
          ),
        ),
      ),
    );
  }
// Highlights the mātrā by rendering the full combo in red, then "knocking out"
// the base consonant using the background color so the diacritic stands out.

  // Example settings state
  int _repeats = 2;
  int _delayMs = 2000;
  int _infoDelayMs = 0; // 0..20000
  // Example group remains hidden until TTS completes
  bool _exampleGateOpen = false;

  /// Change the number of repeats, min 1, max 10.
  Future<void> _changeRepeats(int next) async {
    if (next != _repeats) {
      setState(() => _repeats = next);
      try {
        await widget.prefs.saveRepeats(_repeats);
      } catch (_) {}
      // keep TTS up-to-date if idle
      if (!_isPlaying) {
        try {
          widget.tts.repeats = _repeats;
        } catch (_) {}
      }
    }
  }

  /// Change delay in ms, min 500, max 5000.
  Future<void> _changeDelayMs(int next) async {
    if (next != _delayMs) {
      setState(() => _delayMs = next);
      try {
        await widget.prefs.saveDelayMs(_delayMs);
      } catch (_) {}
      // keep TTS up-to-date if idle
      if (!_isPlaying) {
        try {
          widget.tts.gap = Duration(milliseconds: _delayMs);
        } catch (_) {}
      }
    }
  }

  /// Change Info Delay in ms, min 0, max 20000.
  Future<void> _changeInfoDelayMs(int next) async {
    if (next != _infoDelayMs) {
      debugPrint('InfoDelay change requested: $next ms (was: $_infoDelayMs ms)');
      setState(() => _infoDelayMs = next);
      try {
        await widget.prefs.saveInfoDelayMs(_infoDelayMs);
        debugPrint('InfoDelay persisted: $_infoDelayMs ms');
      } catch (e) {
        debugPrint('InfoDelay persist failed: $e');
      }
      _clearInfoCountdown();                      // ← add this
      _resetInfoGateForCurrentLetter();           // restart gate for current letter
    } else {
      debugPrint('InfoDelay unchanged: $_infoDelayMs ms');
    }
  }
}


/// Renders a large combo with the mātrā highlighted:
/// - bottom: full combo (consonant + mātrā) in red
/// - top: bare consonant in black, aligned so the consonant bodies overlap.
/// Left-side mātrā (ि) uses right-alignment; all others use left-alignment.
class ComboGlyphHighlight extends StatelessWidget {
  final String base;       // consonant, e.g., "क"
  final String syllable;   // full combo, e.g., "कि"
  final String matra;      // mātrā, e.g., "ि" or "ा" ("" for inherent a)
  final double size;

  const ComboGlyphHighlight({
    super.key,
    required this.base,
    required this.syllable,
    required this.matra,
    required this.size,
  });

  @override
  Widget build(BuildContext context) {
    // Only 'ि' (U+093F) is pre-base in our core set.
    const String leftMatra = '\u093F';
    final bool isLeftMatra = matra == leftMatra;

    final textStyle = TextStyle(
      fontSize: size,
      height: 1.0,
      fontWeight: FontWeight.w700,
    );
    final redStyle = textStyle.copyWith(color: Colors.red);
    final blackStyle = textStyle.copyWith(color: Colors.black);

    // Prepare painters
    final textDir = Directionality.of(context);
    final basePainter = TextPainter(
      text: TextSpan(text: base, style: blackStyle), // force BLACK for base consonant
      textDirection: textDir,
    )..layout();
    final comboPainter = TextPainter(
      text: TextSpan(text: syllable, style: redStyle),
      textDirection: textDir,
    )..layout();

    // Horizontal sizing: use the larger width, then align to left/right edge
    final double maxWidth = basePainter.size.width > comboPainter.size.width
        ? basePainter.size.width
        : comboPainter.size.width;

    // Baseline metrics
    final baseLM = basePainter.computeLineMetrics().first;
    final comboLM = comboPainter.computeLineMetrics().first;

    // Choose a common baseline Y within our box so both baselines coincide
    final baselineY = baseLM.baseline > comboLM.baseline ? baseLM.baseline : comboLM.baseline;

    // Compute y offsets so that baseline of each text sits at baselineY
    final double baseDy = baselineY - baseLM.baseline;
    final double comboDy = baselineY - comboLM.baseline;

    // Compute resulting heights (bottom extents) and pick max as box height
    final double baseBottom = baseDy + basePainter.height;
    final double comboBottom = comboDy + comboPainter.height;
    final double boxHeight = baseBottom > comboBottom ? baseBottom : comboBottom;

    // Horizontal edge alignment: right edge for left-side matra (ि), left edge otherwise
    final bool alignRight = isLeftMatra;
    final double baseDx = alignRight ? (maxWidth - basePainter.width) : 0.0;
    final double comboDx = alignRight ? (maxWidth - comboPainter.width) : 0.0;

    // if (kDebugMode) {
    //   debugPrint('[ComboGlyphHighlight] isLeftMatra=${matra == '\u093F'} '
    //       'baseColor=${Colors.black} comboColor=${Colors.red} '
    //       'defaultTextColor=${DefaultTextStyle.of(context).style.color}');
    // }

    return Align(
      alignment: Alignment.center,
      child: SizedBox(
        width: maxWidth,
        height: boxHeight,
        child: CustomPaint(
          painter: _ComboGlyphPainter(
            basePainter: basePainter,
            comboPainter: comboPainter,
            baseOffset: Offset(baseDx, baseDy),
            comboOffset: Offset(comboDx, comboDy),
          ),
        ),
      ),
    );
  }
}

class _ComboGlyphPainter extends CustomPainter {
  final TextPainter basePainter;
  final TextPainter comboPainter;
  final Offset baseOffset;
  final Offset comboOffset;

  _ComboGlyphPainter({
    required this.basePainter,
    required this.comboPainter,
    required this.baseOffset,
    required this.comboOffset,
  });

  @override
  void paint(Canvas canvas, Size size) {
    // Draw full combo (red) first
    comboPainter.paint(canvas, comboOffset);
    // Draw base consonant (black) on top
    basePainter.paint(canvas, baseOffset);
  }

  @override
  bool shouldRepaint(covariant _ComboGlyphPainter oldDelegate) {
    return oldDelegate.basePainter.text != basePainter.text ||
           oldDelegate.comboPainter.text != comboPainter.text ||
           oldDelegate.baseOffset != baseOffset ||
           oldDelegate.comboOffset != comboOffset;
  }
}

class _BareGlyphPainter extends CustomPainter {
  final TextPainter painter;
  final Offset offset;

  _BareGlyphPainter(this.painter, this.offset);

  @override
  void paint(Canvas canvas, Size size) {
    painter.paint(canvas, offset);
  }

  @override
  bool shouldRepaint(covariant _BareGlyphPainter old) {
    return old.painter.text != painter.text || old.offset != offset;
  }
}

// [!] Automatically assigning platform `iOS` with version `13.0` on target `Runner` because no platform was
// specified. Please specify a platform for this target in your Podfile.
// See `https://guides.cocoapods.org/syntax/podfile.html#platform`.
//
// [!] CocoaPods did not set the base configuration of your project because your project already
// has a custom config set. In order for CocoaPods integration to work at all, please either set the base
// configurations of the target `Runner` to `Target Support Files/Pods-Runner/Pods-Runner.profile.xcconfig`
// or include the `Target Support Files/Pods-Runner/Pods-Runner.profile.xcconfig` in your build
// configuration (`Flutter/Release.xcconfig`).
