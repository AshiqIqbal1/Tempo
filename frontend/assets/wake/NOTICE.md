# Wake word model

"Hey Tempo" is spotted on the phone by the sherpa-onnx keyword spotter with the
model `sherpa-onnx-kws-zipformer-gigaspeech-3.3M-2024-01-01` (int8 files).

- Model card licence: Apache License 2.0 (k2-fsa / sherpa-onnx release `kws-models`).
- sherpa-onnx code and the `sherpa_onnx` Flutter package: Apache License 2.0.
- The model was trained on the GigaSpeech corpus, which is distributed under its
  own terms of access. The model files themselves are published under Apache 2.0.
- `keywords.txt` holds the phrase as BPE pieces (boost 2.0, threshold 0.25).
  Source: https://github.com/k2-fsa/sherpa-onnx/releases/tag/kws-models

No audio is stored or sent anywhere; detection runs on the phone only.
