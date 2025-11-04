import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/services.dart' show rootBundle;
import 'package:googleapis/texttospeech/v1.dart';
import 'package:googleapis_auth/auth_io.dart';
import 'package:flutter/foundation.dart';

class GoogleCloudTts {
  GoogleCloudTts._();
  static final GoogleCloudTts instance = GoogleCloudTts._();

  TexttospeechApi? _api;

  Future<TexttospeechApi> _getApi() async {
    if (_api != null) return _api!;

    String? jsonCreds;

    // On macOS sandboxed builds, prefer bundled asset and skip env file
    if (Platform.isMacOS || Platform.isIOS) {
      try {
        jsonCreds = await rootBundle.loadString('assets/keys/google_tts_key.json');
        debugPrint('TTS: Loaded Google TTS credentials from asset (macOS sandbox).');
      } catch (e) {
        throw StateError(
          'Failed to load Google TTS key from assets/keys/google_tts_key.json. '
          'Ensure it exists and is declared in pubspec.yaml. Error: $e',
        );
      }
    } else {
      // 1) Prefer environment variable when available and readable
      try {
        final credPath = Platform.environment['GOOGLE_APPLICATION_CREDENTIALS'];
        if (credPath != null && File(credPath).existsSync()) {
          jsonCreds = File(credPath).readAsStringSync();
          debugPrint('TTS: Loaded Google TTS credentials from env file.');
        }
      } catch (e) {
        debugPrint('TTS: Failed to read GOOGLE_APPLICATION_CREDENTIALS file: $e');
      }

      // 2) Fallback to bundled asset if env file is missing/unreadable
      if (jsonCreds == null) {
        try {
          jsonCreds = await rootBundle.loadString('assets/keys/google_tts_key.json');
          debugPrint('TTS: Loaded Google TTS credentials from asset fallback.');
        } catch (e) {
          throw StateError(
            'No Google TTS credentials available. '
            'Set GOOGLE_APPLICATION_CREDENTIALS or bundle assets/keys/google_tts_key.json. Error: $e',
          );
        }
      }
    }

    final creds = ServiceAccountCredentials.fromJson(jsonCreds);
    final scopes = [TexttospeechApi.cloudPlatformScope];
    final client = await clientViaServiceAccount(creds, scopes);
    _api = TexttospeechApi(client);
    return _api!;
  }

  /// Returns MP3 bytes for the given [text].
  Future<Uint8List> synth({
    required String text,
    String languageCode = 'hi-IN',
    String voiceName = 'hi-IN-Wavenet-A',
    double speakingRate = 1.0,
    double pitch = 0.0,
  }) async {
    final api = await _getApi();
    final req = SynthesizeSpeechRequest(
      input: SynthesisInput(text: text),
      voice: VoiceSelectionParams(languageCode: languageCode, name: voiceName),
      audioConfig: AudioConfig(
        audioEncoding: 'MP3',
        speakingRate: speakingRate,
        pitch: pitch,
      ),
    );
    final res = await api.text.synthesize(req);
    final b64 = res.audioContent;
    if (b64 == null) throw StateError('No audioContent from TTS.');
    return base64.decode(b64);
  }
}