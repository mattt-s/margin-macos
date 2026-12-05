#include <stdint.h>
#include <stddef.h>

typedef struct KokoroModel KokoroModel;
KokoroModel *kokoro_open(const char *path);
void kokoro_close(KokoroModel *model);
float *kokoro_run(KokoroModel *model, int64_t *ids, size_t count, float *style,
                  float speed, size_t *samples);
int kokoro_phonemizer_init(const char *directory);
char *kokoro_phonemize(const char *text, const char *language);
