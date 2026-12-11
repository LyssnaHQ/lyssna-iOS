#include "CreatorAudioCodecs.h"
#include <lame.h>
#include <vorbis/vorbisenc.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

enum { frameLimit = 8192, mp3BufferSize = frameLimit * 5 / 4 + 7200 };

struct LyssnaAudioEncoder {
    FILE *file;
    off_t audioOffset;
    int channels;
    int vorbis;
    int started;
    lame_t lame;
    vorbis_info info;
    vorbis_comment comments;
    vorbis_dsp_state dsp;
    vorbis_block block;
    ogg_stream_state stream;
    int infoReady;
    int commentsReady;
    int dspReady;
    int blockReady;
    int streamReady;
};

static int write_bytes(FILE *file, const void *data, size_t length) {
    return fwrite(data, 1, length, file) == length;
}

static int write_pages(LyssnaAudioEncoder *encoder, int flush) {
    ogg_page page;
    while ((flush ? ogg_stream_flush(&encoder->stream, &page) : ogg_stream_pageout(&encoder->stream, &page)) > 0) {
        if (!write_bytes(encoder->file, page.header, (size_t)page.header_len) ||
            !write_bytes(encoder->file, page.body, (size_t)page.body_len)) return 0;
    }
    return 1;
}

LyssnaAudioEncoder *lyssna_audio_encoder_open(const char *path, int32_t vorbis, int32_t channels, int32_t sample_rate) {
    if (channels < 1 || channels > 2 || sample_rate <= 0) return NULL;
    LyssnaAudioEncoder *encoder = calloc(1, sizeof(*encoder));
    if (!encoder) return NULL;
    encoder->channels = channels;
    encoder->vorbis = vorbis;
    // Swift writes the ID3 tag first, before the MP3 frames and the Xing header.
    encoder->file = fopen(path, vorbis ? "wb" : "r+b");
    if (!encoder->file) goto failed;
    if (vorbis) {
        vorbis_info_init(&encoder->info);
        encoder->infoReady = 1;
        if (vorbis_encode_init_vbr(&encoder->info, channels, sample_rate, 0.8f) != 0) goto failed;
        vorbis_comment_init(&encoder->comments);
        encoder->commentsReady = 1;
    } else {
        if (fseeko(encoder->file, 0, SEEK_END) != 0) goto failed;
        encoder->audioOffset = ftello(encoder->file);
        if (encoder->audioOffset < 0) goto failed;
        encoder->lame = lame_init();
        if (!encoder->lame ||
            lame_set_num_channels(encoder->lame, channels) != 0 ||
            lame_set_in_samplerate(encoder->lame, sample_rate) != 0 ||
            lame_set_VBR(encoder->lame, vbr_mtrh) != 0 ||
            lame_set_VBR_q(encoder->lame, 0) != 0 ||
            lame_set_bWriteVbrTag(encoder->lame, 1) != 0) goto failed;
        lame_set_write_id3tag_automatic(encoder->lame, 0);
        if (lame_init_params(encoder->lame) < 0) goto failed;
    }
    return encoder;
failed:
    lyssna_audio_encoder_close(encoder);
    return NULL;
}

int32_t lyssna_audio_encoder_tag(LyssnaAudioEncoder *encoder, const char *key, const char *value) {
    if (!encoder || !encoder->vorbis || encoder->started) return 0;
    vorbis_comment_add_tag(&encoder->comments, key, value);
    return 1;
}

int32_t lyssna_audio_encoder_begin(LyssnaAudioEncoder *encoder) {
    if (!encoder || encoder->started) return 0;
    if (encoder->vorbis) {
        if (vorbis_analysis_init(&encoder->dsp, &encoder->info) != 0) return 0;
        encoder->dspReady = 1;
        if (vorbis_block_init(&encoder->dsp, &encoder->block) != 0) return 0;
        encoder->blockReady = 1;
        if (ogg_stream_init(&encoder->stream, (int)arc4random()) != 0) return 0;
        encoder->streamReady = 1;
        ogg_packet info, comments, codebooks;
        if (vorbis_analysis_headerout(&encoder->dsp, &encoder->comments, &info, &comments, &codebooks) != 0 ||
            ogg_stream_packetin(&encoder->stream, &info) != 0 ||
            ogg_stream_packetin(&encoder->stream, &comments) != 0 ||
            ogg_stream_packetin(&encoder->stream, &codebooks) != 0 ||
            !write_pages(encoder, 1)) return 0;
    }
    encoder->started = 1;
    return 1;
}

static int write_vorbis(LyssnaAudioEncoder *encoder, int frames) {
    if (vorbis_analysis_wrote(&encoder->dsp, frames) != 0) return 0;
    while (vorbis_analysis_blockout(&encoder->dsp, &encoder->block) == 1) {
        if (vorbis_analysis(&encoder->block, NULL) != 0 || vorbis_bitrate_addblock(&encoder->block) != 0) return 0;
        ogg_packet packet;
        while (vorbis_bitrate_flushpacket(&encoder->dsp, &packet) == 1) {
            if (ogg_stream_packetin(&encoder->stream, &packet) != 0 || !write_pages(encoder, 0)) return 0;
        }
    }
    return 1;
}

int32_t lyssna_audio_encoder_write(LyssnaAudioEncoder *encoder, const float *left, const float *right, int32_t frames) {
    if (!encoder || !encoder->started || !left || !right || frames <= 0 || frames > frameLimit) return 0;
    if (encoder->vorbis) {
        float **buffer = vorbis_analysis_buffer(&encoder->dsp, frames);
        if (!buffer) return 0;
        memcpy(buffer[0], left, (size_t)frames * sizeof(float));
        if (encoder->channels == 2) memcpy(buffer[1], right, (size_t)frames * sizeof(float));
        return write_vorbis(encoder, frames);
    }
    unsigned char bytes[mp3BufferSize];
    const int length = lame_encode_buffer_ieee_float(encoder->lame, left, right, frames, bytes, sizeof(bytes));
    return length >= 0 && write_bytes(encoder->file, bytes, (size_t)length);
}

int32_t lyssna_audio_encoder_finish(LyssnaAudioEncoder *encoder) {
    if (!encoder || !encoder->started) return 0;
    if (encoder->vorbis) {
        if (!write_vorbis(encoder, 0) || !write_pages(encoder, 1)) return 0;
    } else {
        unsigned char bytes[mp3BufferSize];
        const int length = lame_encode_flush(encoder->lame, bytes, sizeof(bytes));
        if (length < 0 || !write_bytes(encoder->file, bytes, (size_t)length)) return 0;
        const size_t xing = lame_get_lametag_frame(encoder->lame, bytes, sizeof(bytes));
        if (xing > sizeof(bytes) || (xing > 0 && (fseeko(encoder->file, encoder->audioOffset, SEEK_SET) != 0 ||
                                                 !write_bytes(encoder->file, bytes, xing)))) return 0;
    }
    encoder->started = 0;
    return fflush(encoder->file) == 0;
}

void lyssna_audio_encoder_close(LyssnaAudioEncoder *encoder) {
    if (!encoder) return;
    if (encoder->streamReady) ogg_stream_clear(&encoder->stream);
    if (encoder->blockReady) vorbis_block_clear(&encoder->block);
    if (encoder->dspReady) vorbis_dsp_clear(&encoder->dsp);
    if (encoder->commentsReady) vorbis_comment_clear(&encoder->comments);
    if (encoder->infoReady) vorbis_info_clear(&encoder->info);
    if (encoder->lame) lame_close(encoder->lame);
    if (encoder->file) fclose(encoder->file);
    free(encoder);
}
