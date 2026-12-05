# Native Kokoro speech benchmark

Run `Benchmarks/Speech/run.sh` on an Apple Silicon Mac in a graphical session. The script downloads two checksum-pinned upstream archives into a temporary directory, prepares the current app’s model weights, and runs the packaged WebKit speech path and a standalone Swift CPU helper three times for each input. Set `MARGIN_BENCH_DIR` to a scratch directory to reuse downloads. Benchmark binaries, models and recordings stay outside the app bundle.

The WebKit probe uses nonpersistent website data and the actual Margin resource server, popup and uncached speech code. It briefly opens a panel. It samples host plus WebContent physical footprint every 50 ms. It uses WebKit’s private process identifier for measurement only and excludes any separate GPU or networking processes. This gives a lower bound. The Swift probe reports its process lifetime peak from Darwin. Both timings end at WAV availability, before playback. The comparison measures the two synthesis paths, not an entire rewritten app.

## Measurements on Apple Silicon, macOS 27.3

Medians of three cold processes per input, voice Heart, normal speed. Memory uses decimal GB.

| Input | WebKit GB | Native GB | WebKit seconds | Native seconds |
|---|---:|---:|---:|---:|
| Word | 2.80 | 0.72 | 1.97 | 1.99 |
| Short sentence | 2.91 | 0.74 | 2.39 | 2.81 |
| Passage | 3.20 | 0.84 | 4.24 | 9.06 |

The native helper uses sherpa-onnx 1.12.20, two CPU threads, the sherpa-compatible quantized Kokoro v1.0 export, and its English lexicons and phonemizer data. The ONNX Runtime bundled with that version rejects the app’s existing quantized model because its ai.onnx.ml opset is newer than the runtime supports. All six corresponding voice embeddings matched the existing app byte for byte. The helper targets macOS 13 and the native libraries declare a minimum of macOS 11. Testing took place on macOS 27.3.

## Pronunciation regression

For “I paid $12.50 in 2026.” the native frontend produced phonemes corresponding to “dollar twelve point five zero”. The current frontend expands the amount to “twelve dollars and fifty cents”. To reproduce the diagnostic, use the downloaded release’s offline TTS CLI with the helper’s model, lexicon, voice and language settings and enable its debug output. Compare the generated token IDs against the supplied tokens.txt.

The native app now expands US and British currency before phonemization. The helper and benchmark share this implementation. The British phonemizer uses the runtime's English (Great Britain) entry, en. The current app-level measurements and playback checks are implemented in Tests/Integration. The table above records the original standalone benchmark.
