import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:just_audio/just_audio.dart';
import 'google_cloud_tts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:device_info_plus/device_info_plus.dart';


class TtsService {
  final FlutterTts _tts = FlutterTts();
  final AudioPlayer _player = AudioPlayer();

  int _rateWpm;
  int repeats;
  Duration gap;
  int? _savedRateForTurtle;
  bool _turtleActive = false;
  final int turtleWpmFloor;

  TtsService({
    int rateWpm = 160,
    this.repeats = 2,
    Duration? gap,
    this.turtleWpmFloor = 80,
  })  : _rateWpm = rateWpm,
        gap = gap ?? const Duration(milliseconds: 2000);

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

  Future<void> _applyRate() async {
    final engineRate = _mapWpmToEngineRate(_rateWpm);
    await _tts.setSpeechRate(engineRate);
  }

  Future<bool> _playViaGoogle(String text) async {
    // Allow Google Cloud TTS on iOS Simulator; skip Android and physical iOS devices.
    if (Platform.isAndroid) {
      debugPrint('TTS: Skipping Google Cloud TTS on Android (use backend proxy). Falling back to FlutterTts.');
      return false;
    }
    // if (Platform.isIOS) {
    //   try {
    //     final info = DeviceInfoPlugin();
    //     final ios = await info.iosInfo;
    //     final isPhysical = ios.isPhysicalDevice ?? true;
    //     if (isPhysical) {
    //       debugPrint('TTS: iOS physical device detected → skip Google Cloud TTS (use backend proxy). Falling back to FlutterTts.');
    //       return false;
    //     } else {
    //       debugPrint('TTS: iOS Simulator detected → allowing Google Cloud TTS.');
    //     }
    //   } catch (e) {
    //     debugPrint('TTS: Could not determine if iOS device is simulator. Skipping Google Cloud TTS. Error=$e');
    //     return false;
    //   }
    // }
    try {
      final bytes = await GoogleCloudTts.instance.synth(
        text: text,
        languageCode: 'hi-IN',
        voiceName: 'hi-IN-Wavenet-A',
        speakingRate: (_mapWpmToEngineRate(_rateWpm) * 2.0).clamp(0.25, 2.0),
        pitch: 0.0,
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
      debugPrint('TTS: Using Google Cloud TTS');
      return true;
    } catch (e, st) {
      debugPrint('TTS: Google Cloud TTS failed, will use FlutterTts fallback. Error=$e');
      debugPrint('$st');
      return false;
    }
  }

  Future<void> speakRepeats(String text) async {
    // Ensure the latest rate & gap are applied before playing
    await _applyRate();

    for (var i = 0; i < repeats; i++) {
      // Try Google first
      final ok = await _playViaGoogle(text);
      if (!ok) {
        debugPrint('TTS: Using FlutterTts fallback');
        // Fallback to FlutterTts
        await _tts.stop();        // clear any queued speech
        await _tts.speak(text);   // await due to awaitSpeakCompletion(true)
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

  Future<void> stop() => _tts.stop();
}
