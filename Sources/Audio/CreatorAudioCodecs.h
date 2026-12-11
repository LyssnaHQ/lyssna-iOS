#ifndef LYSSNA_CREATOR_AUDIO_CODECS_H
#define LYSSNA_CREATOR_AUDIO_CODECS_H

#include <stdint.h>
#include "../Romanization/Romanization.h"

#define LYSSNA_AUDIO_API __attribute__((visibility("default")))

typedef struct LyssnaAudioEncoder LyssnaAudioEncoder;

LYSSNA_AUDIO_API LyssnaAudioEncoder *lyssna_audio_encoder_open(const char *path, int32_t vorbis,
                                                            int32_t channels, int32_t sample_rate);
LYSSNA_AUDIO_API int32_t lyssna_audio_encoder_tag(LyssnaAudioEncoder *encoder, const char *key, const char *value);
LYSSNA_AUDIO_API int32_t lyssna_audio_encoder_begin(LyssnaAudioEncoder *encoder);
LYSSNA_AUDIO_API int32_t lyssna_audio_encoder_write(LyssnaAudioEncoder *encoder, const float *left, const float *right,
                                                  int32_t frames);
LYSSNA_AUDIO_API int32_t lyssna_audio_encoder_finish(LyssnaAudioEncoder *encoder);
LYSSNA_AUDIO_API void lyssna_audio_encoder_close(LyssnaAudioEncoder *encoder);

#endif
