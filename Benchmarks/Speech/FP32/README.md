# Original Kokoro FP32 weights in native ONNX Runtime

This standalone probe uses the original WebKit build’s FP32 `model.onnx` and Heart voice embedding. The checked-in fixture records the token IDs produced by the old WebKit worker for “agreement”. Feeding the same IDs to native ONNX Runtime 1.17.1 isolates inference from differences in English text processing.

Run `Benchmarks/Speech/FP32/run.sh` on Apple Silicon with the Xcode command-line tools and FFmpeg. The script reports peak physical memory and writes a WAV to a temporary directory. It accepts the same MARGIN_NATIVE_DEPS cache as the app build. MARGIN_FP32_WORK can select the output directory.

| Output | Duration | Relative level after a 4 kHz high-pass filter |
|---|---:|---:|
| WebKit FP32 | 1.45 s | −11.90 dB |
| Native FP32 | 1.45 s | −11.95 dB |

On the test Mac, the two waveforms had a correlation of 0.998. The native probe peaked at about 892 MB. The measurement covers the standalone process and one word. The app’s Listen button now uses the original FP32 graph and the same ONNX Runtime version through its native helper. Its eSpeak tokenizer independently produced the same duration and waveform correlation of 0.998 for this word. The fixed token fixture remains useful for isolating inference.
