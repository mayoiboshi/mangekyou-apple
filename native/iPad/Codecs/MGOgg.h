#ifndef MANGEKYOU_OGG_H
#define MANGEKYOU_OGG_H

#include <stddef.h>
#include <stdint.h>

// Each decoder borrows immutable storage until it is closed. A movie with
// sound has two independent readers, so neither track blocks the other.
typedef struct MGOggAudio MGOggAudio;
typedef struct MGOggVideo MGOggVideo;

MGOggAudio *mg_audio_open(const void *bytes, size_t size);
int mg_audio_rate(const MGOggAudio *audio);
int mg_audio_channels(const MGOggAudio *audio);
// Planar float PCM. Returns frames, 0 at EOS or a negative error.
int mg_audio_read(MGOggAudio *audio, float *left, float *right, int capacity);
void mg_audio_close(MGOggAudio *audio);

MGOggVideo *mg_video_open(const void *bytes, size_t size);
int mg_video_width(const MGOggVideo *video);
int mg_video_height(const MGOggVideo *video);
double mg_video_rate(const MGOggVideo *video);
// Top-down, tightly packed BGRA. A repeated frame is delivered again.
int mg_video_read(MGOggVideo *video, void *destination, size_t capacity);
void mg_video_close(MGOggVideo *video);
#endif
