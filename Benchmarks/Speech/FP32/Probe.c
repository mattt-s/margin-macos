#include "Probe.h"
#include "onnxruntime_c_api.h"
#include <stdio.h>
static const OrtApi *api;
#define CHECK(expr) do { OrtStatus *err = (expr); if (err) { fprintf(stderr, "%s\n", api->GetErrorMessage(err)); api->ReleaseStatus(err); return 1; } } while (0)
int infer(const char *path, int64_t *ids, int count, float *voice, float *speed, const char *output) {
    api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    OrtEnv *environment;
    OrtSessionOptions *options;
    OrtSession *session;
    OrtMemoryInfo *memory;
    OrtValue *inputs[3], *wave = NULL;
    int64_t idsShape[] = {1, count}, voiceShape[] = {1, 256}, speedShape[] = {1};
    CHECK(api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "KokoroFP32", &environment));
    CHECK(api->CreateSessionOptions(&options));
    CHECK(api->SetIntraOpNumThreads(options, 2));
    CHECK(api->CreateSession(environment, path, options, &session));
    CHECK(api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &memory));
    CHECK(api->CreateTensorWithDataAsOrtValue(memory, ids, count*sizeof(*ids), idsShape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &inputs[0]));
    CHECK(api->CreateTensorWithDataAsOrtValue(memory, voice, 256*sizeof(*voice), voiceShape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[1]));
    CHECK(api->CreateTensorWithDataAsOrtValue(memory, speed, sizeof(*speed), speedShape, 1, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[2]));
    const char *names[] = {"input_ids", "style", "speed"}, *outputs[] = {"waveform"};
    CHECK(api->Run(session, NULL, names, (const OrtValue * const *) inputs, 3, outputs, 1, &wave));
    OrtTensorTypeAndShapeInfo *shape;
    size_t samples;
    float *audio;
    CHECK(api->GetTensorTypeAndShape(wave, &shape));
    CHECK(api->GetTensorShapeElementCount(shape, &samples));
    CHECK(api->GetTensorMutableData(wave, (void **)&audio));
    FILE *file = fopen(output, "wb");
    if (!file) return 1;
    size_t written = fwrite(audio, sizeof(*audio), samples, file);
    fclose(file);
    api->ReleaseTensorTypeAndShapeInfo(shape);
    api->ReleaseValue(wave);
    for (int i = 0; i < 3; i++) api->ReleaseValue(inputs[i]);
    api->ReleaseMemoryInfo(memory);
    api->ReleaseSession(session);
    api->ReleaseSessionOptions(options);
    api->ReleaseEnv(environment);
    return written != samples;
}
