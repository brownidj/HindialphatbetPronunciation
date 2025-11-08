from flask import Flask, request, jsonify
from google.cloud import texttospeech
import base64

app = Flask(__name__)
client = texttospeech.TextToSpeechClient()

@app.post("/speak")
def speak():
    data = request.get_json(force=True)
    text = data.get("text", "")
    language = data.get("language", "hi-IN")
    voice = data.get("voice", "hi-IN-Wavenet-A")

    synthesis_input = texttospeech.SynthesisInput(text=text)
    voice_params = texttospeech.VoiceSelectionParams(
        language_code=language,
        name=voice
    )
    audio_config = texttospeech.AudioConfig(
        audio_encoding=texttospeech.AudioEncoding.OGG_OPUS
    )

    response = client.synthesize_speech(
        input=synthesis_input,
        voice=voice_params,
        audio_config=audio_config,
    )

    audio_b64 = base64.b64encode(response.audio_content).decode("utf-8")
    return jsonify({"audio_base64": audio_b64})


'''
https://hindi-tts-2hb4eyf73a-uc.a.run.app
'''