#include "KokoroBridge.h"
#include "onnxruntime_c_api.h"
#include "espeak-ng/speak_lib.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

struct KokoroModel {
    const OrtApi *api;
    OrtEnv *env;
    OrtSession *session;
    OrtMemoryInfo *memory;
};

#define CHECK(expr) do { \
    OrtStatus *error = (expr); \
    if (error) { \
        fprintf(stderr, "%s\n", api->GetErrorMessage(error)); \
        api->ReleaseStatus(error); \
        goto cleanup; \
    } \
} while (0)

void kokoro_close(KokoroModel *model) {
    if (!model) return;
    const OrtApi *api = model->api;
    api->ReleaseMemoryInfo(model->memory);
    api->ReleaseSession(model->session);
    api->ReleaseEnv(model->env);
    free(model);
}

KokoroModel *kokoro_open(const char *path) {
    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (!api) return NULL;
    KokoroModel *model = calloc(1, sizeof(*model));
    if (!model) return NULL;
    model->api = api;
    OrtSessionOptions *options = NULL;
    CHECK(api->CreateEnv(ORT_LOGGING_LEVEL_WARNING, "Kokoro", &model->env));
    CHECK(api->CreateSessionOptions(&options));
    CHECK(api->SetIntraOpNumThreads(options, 2));
    CHECK(api->CreateSession(model->env, path, options, &model->session));
    CHECK(api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &model->memory));
    api->ReleaseSessionOptions(options);
    return model;
cleanup:
    api->ReleaseSessionOptions(options);
    kokoro_close(model);
    return NULL;
}

float *kokoro_run(KokoroModel *model, int64_t *ids, size_t count, float *style,
                  float speed, size_t *samples) {
    const OrtApi *api = model->api;
    OrtValue *inputs[3] = {NULL}, *wave = NULL;
    OrtTensorTypeAndShapeInfo *shape = NULL;
    float *raw = NULL, *copy = NULL;
    int64_t ids_shape[] = {1, (int64_t)count}, style_shape[] = {1, 256}, speed_shape[] = {1};
    CHECK(api->CreateTensorWithDataAsOrtValue(model->memory, ids, count * sizeof(*ids),
        ids_shape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT64, &inputs[0]));
    CHECK(api->CreateTensorWithDataAsOrtValue(model->memory, style, 256 * sizeof(*style),
        style_shape, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[1]));
    CHECK(api->CreateTensorWithDataAsOrtValue(model->memory, &speed, sizeof(speed),
        speed_shape, 1, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &inputs[2]));
    const char *names[] = {"input_ids", "style", "speed"}, *output[] = {"waveform"};
    CHECK(api->Run(model->session, NULL, names, (const OrtValue *const *)inputs, 3, output, 1, &wave));
    CHECK(api->GetTensorTypeAndShape(wave, &shape));
    CHECK(api->GetTensorShapeElementCount(shape, samples));
    CHECK(api->GetTensorMutableData(wave, (void **)&raw));
    if (*samples > 0 && *samples <= 24000 * 300) {
        copy = malloc(*samples * sizeof(*copy));
        if (copy) memcpy(copy, raw, *samples * sizeof(*copy));
    }
cleanup:
    api->ReleaseTensorTypeAndShapeInfo(shape);
    api->ReleaseValue(wave);
    for (int i = 0; i < 3; i++) api->ReleaseValue(inputs[i]);
    return copy;
}

int kokoro_phonemizer_init(const char *directory) {
    return espeak_Initialize(AUDIO_OUTPUT_SYNCHRONOUS, 0, directory,
                            espeakINITIALIZE_DONT_EXIT) > 0;
}

char *kokoro_phonemize(const char *text, const char *language) {
    if (espeak_SetVoiceByName(language) != EE_OK) return NULL;
    const void *remaining = text;
    char *result = calloc(1, 1);
    size_t used = 0;
    if (!result) return NULL;
    while (remaining) {
        const char *clause = espeak_TextToPhonemes(&remaining, espeakCHARS_UTF8, espeakPHONEMES_IPA);
        if (!clause) break;
        size_t length = strlen(clause);
        if (!length) continue;
        char *grown = realloc(result, used + length + 2);
        if (!grown) { free(result); return NULL; }
        result = grown;
        if (used) result[used++] = ' ';
        memcpy(result + used, clause, length + 1);
        used += length;
    }
    return result;
}
