# Synthetic dictation fixture

`mixed-dictation.wav` contains synthetic speech generated with macOS `say` (Milena and Samantha), joined with ffmpeg and converted to 16 kHz mono PCM. No user audio.

Text: «Проверь Swift code и создай pull request на GitHub. Потом запиши результат в заметку. Не отправляй сообщение автоматически.»

Russian chunks use Milena; English chunks use Samantha; speech rate 155 words/minute. The live test checks both scripts. It is a regression fixture, not a natural-speaker accuracy benchmark.

`long-dictation.wav` appends a longer synthetic Russian planning request (Milena, 135 words/minute). It crosses a 30-second Whisper window; the live test checks that the beginning and the final backup reminder survive VAD chunking.

`dense-dictation.wav` is 39.14 seconds of Milena speech at 230 words/minute, generated from Dictator commit `63e11ce`, `swift/Tests/Fixtures/dense-ru.txt`, with `say --file-format=WAVE --data-format=LEI16@16000 --channels=1`. Checkpoints cover the middle and the final “фиолетовый маяк”.

`quiet-dictation.wav` scales the mixed fixture PCM to a peak of 100/32768 (about 0.003), below the previous 0.01 admission gate. `silent-dictation.wav` contains one second of zero PCM and must be rejected before inference. These are deterministic synthetic inputs, not recordings from the user.
