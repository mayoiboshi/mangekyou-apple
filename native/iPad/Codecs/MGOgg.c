#include "MGOgg.h"

#include <ogg/ogg.h>
#include <theora/theoradec.h>
#include <vorbis/codec.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    ogg_sync_state sync;
    ogg_stream_state stream;
    const unsigned char *data;
    size_t cursor, length;
    int found, eos;
} MGOggStream;

static int open_stream(MGOggStream *s, const void *bytes, size_t count) {
    if (!bytes || count < 28 || count > 256 * 1024 * 1024) return -1;
    s->data = bytes;
    s->length = count;
    return ogg_sync_init(&s->sync);
}

static void close_stream(MGOggStream *s) {
    if (s->found) ogg_stream_clear(&s->stream);
    ogg_sync_clear(&s->sync);
}

// Ignore Skeleton and all non-selected logical streams. Never expose a
// truncated packet as the end of an otherwise valid track.
static int next_packet(MGOggStream *s, const char signature[7], ogg_packet *pkt) {
    for (;;) {
        if (s->found) {
            int available = ogg_stream_packetout(&s->stream, pkt);
            if (available != 0) return available;
            if (s->eos) return 0;
        }
        ogg_page page;
        int available = ogg_sync_pageout(&s->sync, &page);
        if (available < 0) return -1;
        if (!available) {
            if (s->cursor >= s->length) return -1;
            size_t count = s->length - s->cursor;
            if (count > 16384) count = 16384;
            char *block = ogg_sync_buffer(&s->sync, (long)count);
            if (!block) return -1;
            memcpy(block, s->data + s->cursor, count);
            if (ogg_sync_wrote(&s->sync, (long)count)) return -1;
            s->cursor += count;
            continue;
        }
        int serial = ogg_page_serialno(&page);
        if (!s->found) {
            if (!ogg_page_bos(&page)) return -1;
            if (page.body_len < 7 || memcmp(page.body, signature, 7)) continue;
            if (ogg_stream_init(&s->stream, serial)) return -1;
            s->found = 1;
        }
        if (serial != s->stream.serialno) continue;
        if (ogg_stream_pagein(&s->stream, &page)) return -1;
        if (s->stream.body_fill - s->stream.body_returned > 8 * 1024 * 1024) return -1;
        if (ogg_page_eos(&page)) s->eos = 1;
    }
}

struct MGOggAudio {
    MGOggStream ogg;
    vorbis_info info;
    vorbis_comment comment;
    vorbis_dsp_state dsp;
    vorbis_block block;
    int dspReady, blockReady;
};

void mg_audio_close(MGOggAudio *a) {
    if (!a) return;
    if (a->blockReady) vorbis_block_clear(&a->block);
    if (a->dspReady) vorbis_dsp_clear(&a->dsp);
    vorbis_comment_clear(&a->comment);
    vorbis_info_clear(&a->info);
    close_stream(&a->ogg);
    free(a);
}

MGOggAudio *mg_audio_open(const void *bytes, size_t count) {
    MGOggAudio *a = calloc(1, sizeof(*a));
    if (!a) return NULL;
    if (open_stream(&a->ogg, bytes, count)) { free(a); return NULL; }
    vorbis_info_init(&a->info);
    vorbis_comment_init(&a->comment);
    for (int i = 0; i < 3; ++i) {
        ogg_packet packet;
        if (next_packet(&a->ogg, "\x01vorbis", &packet) != 1 ||
            vorbis_synthesis_headerin(&a->info, &a->comment, &packet)) goto failed;
        if (a->info.channels < 1 || a->info.channels > 2 ||
            a->info.rate < 8000 || a->info.rate > 96000) goto failed;
    }
    if (vorbis_synthesis_init(&a->dsp, &a->info)) goto failed;
    a->dspReady = 1;
    if (vorbis_block_init(&a->dsp, &a->block)) goto failed;
    a->blockReady = 1;
    return a;
failed:
    mg_audio_close(a);
    return NULL;
}

int mg_audio_rate(const MGOggAudio *a) { return a ? (int)a->info.rate : 0; }
int mg_audio_channels(const MGOggAudio *a) { return a ? a->info.channels : 0; }

int mg_audio_read(MGOggAudio *a, float *left, float *right, int capacity) {
    if (!a || !left || !right || capacity < 1 || capacity > 65536) return -1;
    int used = 0;
    while (used < capacity) {
        float **pcm;
        int frames = vorbis_synthesis_pcmout(&a->dsp, &pcm);
        if (frames < 0) return -1;
        if (frames) {
            if (frames > capacity - used) frames = capacity - used;
            memcpy(left + used, pcm[0], (size_t)frames * sizeof(*left));
            memcpy(right + used, pcm[a->info.channels - 1], (size_t)frames * sizeof(*right));
            if (vorbis_synthesis_read(&a->dsp, frames)) return -1;
            used += frames;
        } else {
            ogg_packet packet;
            int result = next_packet(&a->ogg, "\x01vorbis", &packet);
            if (result < 0) return -1;
            if (!result) break;
            if (vorbis_synthesis(&a->block, &packet) || vorbis_synthesis_blockin(&a->dsp, &a->block)) return -1;
        }
    }
    return used;
}

struct MGOggVideo {
    MGOggStream ogg;
    th_info info;
    th_comment comment;
    th_dec_ctx *decoder;
};

void mg_video_close(MGOggVideo *v) {
    if (!v) return;
    if (v->decoder) th_decode_free(v->decoder);
    th_comment_clear(&v->comment);
    th_info_clear(&v->info);
    close_stream(&v->ogg);
    free(v);
}

MGOggVideo *mg_video_open(const void *bytes, size_t count) {
    MGOggVideo *v = calloc(1, sizeof(*v));
    if (!v) return NULL;
    if (open_stream(&v->ogg, bytes, count)) { free(v); return NULL; }
    th_info_init(&v->info);
    th_comment_init(&v->comment);
    th_setup_info *setup = NULL;
    for (int i = 0; i < 3; ++i) {
        ogg_packet packet;
        if (next_packet(&v->ogg, "\x80theora", &packet) != 1 ||
            th_decode_headerin(&v->info, &v->comment, &setup, &packet) <= 0) goto failed;
    }
    th_info *t = &v->info;
    if (t->pixel_fmt != TH_PF_420 || !setup || !t->pic_width || !t->pic_height ||
        t->frame_width > 2048 || t->frame_height > 1152 ||
        t->pic_width > t->frame_width || t->pic_height > t->frame_height ||
        t->pic_x > t->frame_width - t->pic_width || t->pic_y > t->frame_height - t->pic_height ||
        !t->fps_denominator || mg_video_rate(v) < 1 || mg_video_rate(v) > 120) goto failed;
    v->decoder = th_decode_alloc(&v->info, setup);
    if (!v->decoder) goto failed;
    th_setup_free(setup);
    return v;
failed:
    if (setup) th_setup_free(setup);
    mg_video_close(v);
    return NULL;
}

int mg_video_width(const MGOggVideo *v) { return v ? (int)v->info.pic_width : 0; }
int mg_video_height(const MGOggVideo *v) { return v ? (int)v->info.pic_height : 0; }
double mg_video_rate(const MGOggVideo *v) {
    return v && v->info.fps_denominator ? (double)v->info.fps_numerator / v->info.fps_denominator : 0;
}

static inline unsigned char channel(int x) {
    int c = (x + 128) >> 8;
    return (unsigned char)(c < 0 ? 0 : c > 255 ? 255 : c);
}

int mg_video_read(MGOggVideo *v, void *destination, size_t capacity) {
    if (!v || !destination || capacity < (size_t)v->info.pic_width * v->info.pic_height * 4) return -1;
    ogg_packet packet;
    int result = next_packet(&v->ogg, "\x80theora", &packet);
    if (result <= 0) return result;
    int status = th_decode_packetin(v->decoder, &packet, NULL);
    if (status != 0 && status != TH_DUPFRAME) return -1;
    th_ycbcr_buffer planes;
    if (th_decode_ycbcr_out(v->decoder, planes)) return -1;
    // The supported movies use studio-range 4:2:0 Y'CbCr. Respect the
    // visible crop and each plane's signed stride, including padded rows.
    uint8_t *out = destination;
    for (unsigned row = 0; row < v->info.pic_height; ++row) {
        ptrdiff_t y = row + v->info.pic_y;
        const uint8_t *luma = planes[0].data + y * planes[0].stride;
        const uint8_t *cb = planes[1].data + (y / 2) * planes[1].stride;
        const uint8_t *cr = planes[2].data + (y / 2) * planes[2].stride;
        for (unsigned col = 0; col < v->info.pic_width; ++col) {
            unsigned x = col + v->info.pic_x;
            int value = 298 * ((int)luma[x] - 16);
            int u = (int)cb[x / 2] - 128, r = (int)cr[x / 2] - 128;
            *out++ = channel(value + 516 * u);
            *out++ = channel(value - 100 * u - 208 * r);
            *out++ = channel(value + 409 * r);
            *out++ = 255;
        }
    }
    return 1;
}
