import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:http/http.dart' as http;
import 'package:just_audio/just_audio.dart';
import 'google_cloud_tts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:device_info_plus/device_info_plus.dart';
import 'dart:convert';

import 'dart:typed_data';

// ---- TTS Voice Defaults ----------------------------------------------------
class TtsVoiceConfig {
  static const String languageCode = 'hi-IN';
  static const String defaultVoiceName = 'hi-IN-Standard-A';
  static const double defaultPitch = 0.0;

  static String describe() => '$languageCode / $defaultVoiceName';
}


class CloudTtsPlayer {
  final _player = AudioPlayer();
  final _endpoint = "https://hindi-tts-2hb4eyf73a-uc.a.run.app/speak";

  Future<void> speak(
    String text, {
    String languageCode = TtsVoiceConfig.languageCode,
    String voiceName = TtsVoiceConfig.defaultVoiceName,
    double speakingRate = 1.0,
    double pitch = TtsVoiceConfig.defaultPitch,
  }) async {
    final resp = await http.post(
      Uri.parse(_endpoint),
      headers: {"Content-Type": "application/json"},
      body: jsonEncode({
        "text": text,
        "languageCode": languageCode,
        "voiceName": voiceName,
        "speakingRate": speakingRate,
        "pitch": pitch,
      }),
    );

    if (resp.statusCode != 200) {
      throw Exception("TTS backend error: ${resp.statusCode} → ${resp.body}");
    }

    final audioBase64 = jsonDecode(resp.body)["audio_base64"] as String;
    final bytes = base64Decode(audioBase64);

    // ✅ Play directly from memory (no temp file needed)
    await _player.setAudioSource(BytesAudioSource(bytes));
    await _player.play();
  }
}

enum TtsRoute { proxy, google, flutterTts }

// Optional dev override: force proxy everywhere during testing
const bool kForceProxyOnAll = false;

class BytesAudioSource extends StreamAudioSource {
  final Uint8List _bytes;
  BytesAudioSource(this._bytes) : super(tag: 'cloud_tts');

  @override
  Future<StreamAudioResponse> request([int? start, int? end]) async {
    final actualEnd = end ?? _bytes.length;
    final slice = _bytes.sublist(start ?? 0, actualEnd);

    return StreamAudioResponse(
      sourceLength: _bytes.length,
      contentLength: slice.length,
      offset: start ?? 0,
      stream: Stream.value(slice),
      contentType: 'audio/mpeg',
    );
  }
}


class TtsService {
  final FlutterTts _tts = FlutterTts();
  final AudioPlayer _player = AudioPlayer();

  int _rateWpm;
  int repeats;
  Duration gap;
  int? _savedRateForTurtle;
  bool _turtleActive = false;
  final int turtleWpmFloor;

  late TtsRoute _route;

  TtsService({
    int rateWpm = 160,
    this.repeats = 2,
    Duration? gap,
    this.turtleWpmFloor = 80,
  })  : _rateWpm = rateWpm,
        gap = gap ?? const Duration(milliseconds: 2000);

  void _logRoute(String stage, {String? voice, double? rate, String? extra}) {
    final v = voice != null ? ' voice=$voice' : '';
    final r = rate != null ? ' rate=${rate.toStringAsFixed(2)}' : '';
    final x = (extra != null && extra.isNotEmpty) ? ' $extra' : '';
    debugPrint('[TTS][$stage] route=${_route.name}$v$r$x');
  }

  int get rateWpm => _rateWpm;
  set rateWpm(int v) {
    if (_turtleActive) {
      _savedRateForTurtle = v; // Remember for restore
      return;
    }
    _rateWpm = v;
    unawaited(_applyRate());
  }

  Future<void> init() async {
    // Recommended defaults
    try {
      if (Platform.isIOS) {
        // iOS only
        await _tts.setSharedInstance(true);          // reuse engine
        await _tts.setIosAudioCategory(
          IosTextToSpeechAudioCategory.playback,
          [
            IosTextToSpeechAudioCategoryOptions.defaultToSpeaker,
            IosTextToSpeechAudioCategoryOptions.duckOthers,
          ],
          IosTextToSpeechAudioMode.defaultMode,
        );
      } else {
        debugPrint('TTS: Skipping iOS-specific setup (setSharedInstance / setIosAudioCategory) on ${Platform.operatingSystem}.');
      }
    } catch (e) {
      debugPrint('TTS: init platform setup skipped: $e');
    }

    try {
      await _tts.setLanguage('hi-IN');             // Hindi (may fallback if unsupported)
      await _tts.awaitSpeakCompletion(true);       // await finish
    } catch (e) {
      debugPrint('TTS: init common setup error: $e');
    }

    // ---- Decide TTS route once at startup -----------------------------------
    if (kForceProxyOnAll) {
      _route = TtsRoute.proxy;
    } else if (kIsWeb) {
      _route = TtsRoute.flutterTts;
    } else if (Platform.isIOS || Platform.isAndroid) {
      try {
        final info = DeviceInfoPlugin();
        if (Platform.isIOS) {
          final ios = await info.iosInfo;
          final isPhysical = ios.isPhysicalDevice ?? true;
          _route = isPhysical ? TtsRoute.proxy : TtsRoute.google;
        } else {
          final and = await info.androidInfo;
          final isPhysical = and.isPhysicalDevice ?? true;
          _route = isPhysical ? TtsRoute.proxy : TtsRoute.google;
        }
      } catch (e) {
        debugPrint('TTS: Device info unavailable; defaulting to proxy on mobile. Error=$e');
        _route = TtsRoute.proxy;
      }
    } else if (Platform.isMacOS) {
      _route = TtsRoute.google; // Simulator/macOS: direct Google OK
    } else {
      _route = TtsRoute.flutterTts;
    }
    _logRoute('init');
// -------------------------------------------------------------------------

    // Apply initial rate
    await _applyRate();
  }

  /// Map user WPM (60–220) to engine rate (~0.25–0.85).
  double _mapWpmToEngineRate(int wpm) {
    final clamped = wpm.clamp(60, 220);
    const inMin = 60, inMax = 220;
    const outMin = 0.25, outMax = 0.85;
    return outMin + (clamped - inMin) * (outMax - outMin) / (inMax - inMin);
  }

  int _countWords(String s) {
    final t = s.trim();
    if (t.isEmpty) return 0;
    // Treat any contiguous non-space as a word (works for Devanagari too).
    return t.split(RegExp(r'\s+')).length;
  }

  Future<void> _applyRate() async {
    final engineRate = _mapWpmToEngineRate(_rateWpm);
    try {
      await _tts.setSpeechRate(engineRate);
    } catch (e) {
      debugPrint('[TTS][rate] setSpeechRate error: $e');
    }
    debugPrint('[TTS][map] apply: wpm=${_rateWpm} → engineRate=${engineRate.toStringAsFixed(2)}');
  }

  Future<bool> _playViaProxy(String text) async {
    try {
      final proxy = CloudTtsPlayer();
      // Map our WPM to Google's speakingRate domain (~0.25–2.0)
      final double speakingRate =
        (_mapWpmToEngineRate(_rateWpm) * 2.0).clamp(0.25, 2.0);
      debugPrint('[TTS][force][proxy] language='
          + TtsVoiceConfig.languageCode
          + ' voice='
          + TtsVoiceConfig.defaultVoiceName);

      await proxy.speak(
        text,
        languageCode: TtsVoiceConfig.languageCode,
        voiceName: TtsVoiceConfig.defaultVoiceName,
        speakingRate: speakingRate,
        pitch: TtsVoiceConfig.defaultPitch,
      );
      _logRoute('play', voice: TtsVoiceConfig.defaultVoiceName, rate: speakingRate, extra: 'via=proxy');
      return true;
    } catch (e, st) {
      _logRoute('error', extra: 'proxy failed: $e');
      debugPrint('$st');
      return false;
    }
  }

  Future<bool> _playViaGoogle(String text) async {
    if (_route != TtsRoute.google) {
      return false;
    }
    // Allow Google Cloud TTS on iOS Simulator; skip Android and physical iOS devices.
    if (Platform.isAndroid) {
      _logRoute('skip', extra: 'android:google->proxy/fallback');
      return false;
    }

    if (Platform.isIOS) {
      try {
        final info = DeviceInfoPlugin();
        final ios = await info.iosInfo;
        final isPhysical = ios.isPhysicalDevice ?? true;
        if (isPhysical) {
          _logRoute('skip', extra: 'ios:physical:google->proxy/fallback');
          return false;
        } else {
          _logRoute('allow', extra: 'ios:simulator:google OK');
        }
      } catch (e) {
        debugPrint('TTS: Could not determine iOS device type; skipping Google Cloud TTS. Error=$e');
        return false;
      }
    }
    try {
      final double cloudRate = (_mapWpmToEngineRate(_rateWpm) * 2.0).clamp(0.25, 2.0);
      debugPrint('[TTS][map] google: wpm=${_rateWpm} → cloudRate=${cloudRate.toStringAsFixed(2)}');

      final bytes = await GoogleCloudTts.instance.synth(
        text: text,
        languageCode: TtsVoiceConfig.languageCode,
        voiceName: TtsVoiceConfig.defaultVoiceName,
        speakingRate: (_mapWpmToEngineRate(_rateWpm) * 2.0).clamp(0.25, 2.0),
        pitch: TtsVoiceConfig.defaultPitch,
      );
      // final source =
      // LockCachingAudioSource(Uri.dataFromBytes(bytes, mimeType: 'audio/mpeg'));
      // await _player.setAudioSource(source);
      // await _player.play();
      // await _player.stop();
      // debugPrint('TTS: Using Google Cloud TTS');
      // return true;
      // Write bytes to a temporary MP3 and play from file (macOS prefers file paths).
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/tts_${DateTime.now().millisecondsSinceEpoch}.mp3');
      await file.writeAsBytes(bytes, flush: true);
      await _player.setFilePath(file.path);
      await _player.play();
      await _player.stop();
// Best-effort cleanup
      try { await file.delete(); } catch (_) {}
      _logRoute('play', voice: TtsVoiceConfig.defaultVoiceName, rate: (_mapWpmToEngineRate(_rateWpm) * 2.0).clamp(0.25, 2.0), extra: 'via=google');
      return true;
    } catch (e, st) {
      _logRoute('error', extra: 'google failed: $e');
      debugPrint('$st');
      return false;
    }
  }

  Future<void> speakRepeats(String text, {bool forceHindi = true}) async {
    // Ensure the latest rate & gap are applied before playing
    await _applyRate();

    if (forceHindi) {
      try {
        await _tts.setLanguage(TtsVoiceConfig.languageCode); // 'hi-IN'
        // Some engines accept setVoice; ignore errors if not supported.
        try {
          await _tts.setVoice({
            'name': TtsVoiceConfig.defaultVoiceName, // 'hi-IN-Standard-A'
            'locale': TtsVoiceConfig.languageCode,   // 'hi-IN'
          });
        } catch (_) {}
      } catch (_) {}
      debugPrint('[TTS][force] language='
          + TtsVoiceConfig.languageCode
          + ' voice='
          + TtsVoiceConfig.defaultVoiceName);
    }

    final double engineRate = _mapWpmToEngineRate(_rateWpm);
    final double cloudRate = (engineRate * 2.0).clamp(0.25, 2.0);
    debugPrint('[TTS][map] request: wpm=${_rateWpm} → engineRate=${engineRate.toStringAsFixed(2)} → '
        'cloudRate=${cloudRate.toStringAsFixed(2)} textLen=${text.length}');

    _logRoute('request', extra: 'text="$text"');

    for (var i = 0; i < repeats; i++) {
      final sw = Stopwatch()..start();
      bool ok = false;

      switch (_route) {
        case TtsRoute.proxy:
          ok = await _playViaProxy(text);
          if (!ok) {
            // If proxy fails (e.g., network), try direct Google (useful on simulators/macOS)
            ok = await _playViaGoogle(text);
          }
          break;

        case TtsRoute.google:
          ok = await _playViaGoogle(text);
          if (!ok) {
            // If Google fails, try proxy
            ok = await _playViaProxy(text);
          }
          break;

        case TtsRoute.flutterTts:
          ok = false; // force the fallback block below
          break;
      }

      if (!ok) {
        // Try to prefer a female Hindi voice when falling back to FlutterTts.
        String? chosenIosVoice;
        try {
          await _tts.setLanguage('hi-IN');
          if (Platform.isIOS) {
            // Known iOS Hindi voices: "Lekha" (female), "Sangeeta" (female) on many systems.
            // The exact bundle names vary by iOS version; try common identifiers.
            const candidates = [
              {'name': 'com.apple.ttsbundle.Lekha-compact', 'locale': 'hi-IN'},
              {'name': 'com.apple.ttsbundle.Sangeeta-compact', 'locale': 'hi-IN'},
              {'name': 'Lekha', 'locale': 'hi-IN'},
              {'name': 'Sangeeta', 'locale': 'hi-IN'},
            ];
            for (final c in candidates) {
              try {
                await _tts.setVoice(c);
                chosenIosVoice = c['name'] as String?;
                break;
              } catch (_) {
                // try next
              }
            }
          }
        } catch (_) {}
        _logRoute('fallback', extra: 'flutterTts${chosenIosVoice != null ? " voice=$chosenIosVoice" : ""}');
        await _tts.stop();        // clear any queued speech
        await _tts.speak(text);   // await due to awaitSpeakCompletion(true)
      }

      sw.stop();
      final words = _countWords(text);
      final ms = sw.elapsedMilliseconds;
      if (ms > 0 && words > 0) {
        final effWpm = words / (ms / 60000.0);
        debugPrint('[TTS][timing] played=${ms}ms words=$words → effective_wpm=${effWpm.toStringAsFixed(1)} (target=${_rateWpm})');
      } else {
        debugPrint('[TTS][timing] played=${ms}ms words=$words (skip eff_wpm)');
      }

      if (i < repeats - 1) {
        await Future.delayed(gap);
      }
    }
  }

  /// Set the underlying engine speech rate directly (0.0–1.0).
  /// Useful for extra-slow turtle mode beyond normal WPM mapping.
  Future<void> setRawEngineRate(double rate) async {
    final r = rate.clamp(0.01, 1.0);
    try {
      await _tts.setSpeechRate(r);
    } catch (_) {}
  }

  Future<void> activateTurtle() async {
    if (_turtleActive) return;
    _savedRateForTurtle = _rateWpm;
    _turtleActive = true;
    _rateWpm = turtleWpmFloor;
    await _applyRate();
  }

  Future<void> deactivateTurtle() async {
    if (!_turtleActive) return;
    _turtleActive = false;
    final restore = _savedRateForTurtle ?? _rateWpm;
    _savedRateForTurtle = null;
    _rateWpm = restore;
    await _applyRate();
  }

  Future<void> stop() async {
    try { await _tts.stop(); } catch (_) {}
    try { await _player.stop(); } catch (_) {}
  }
}
