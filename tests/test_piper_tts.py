from freefall.audio.piper_tts import has_cyrillic, voice_name


def test_russian_letters_pick_irina():
    assert has_cyrillic("Что сейчас на экране?")
    assert voice_name("Что сейчас на экране?") == "ru_RU-irina-medium.onnx"


def test_english_picks_amy():
    assert not has_cyrillic("What is on the screen?")
    assert voice_name("What is on the screen?") == "en_US-amy-medium.onnx"
