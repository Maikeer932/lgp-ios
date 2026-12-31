#ifndef LG_FFMPEG_BRIDGE_H
#define LG_FFMPEG_BRIDGE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct LgFFDemuxer LgFFDemuxer;

typedef struct LgFFStreamInfo {
    int32_t width;
    int32_t height;
    int32_t video_codec_kind; // 1 = H264, 2 = HEVC
    double fps;
    double duration_sec;
    const uint8_t *extradata;
    int32_t extradata_size;
    int32_t color_primaries;
    int32_t color_trc;
    int32_t color_space;
    int32_t full_range;
    int32_t audio_track_count;
    int32_t active_audio_stream_idx;
    int32_t subtitle_track_count;
    int32_t active_subtitle_stream_idx;
} LgFFStreamInfo;

typedef struct LgFFOutputPacket {
    int32_t kind;        // 1 = video compressed packet, 2 = audio Float32 stereo 48kHz PCM, 3 = embedded subtitle UTF-8 text
    const uint8_t *data; // valid until next lg_ff_read_next / lg_ff_close
    int32_t size;
    int32_t sample_count; // for audio: number of PCM frames
    double pts_sec;
    double dts_sec;
    double duration_sec;
    int32_t is_keyframe;
} LgFFOutputPacket;

LgFFDemuxer *lg_ff_open(const char *url, const char *auth_header, double start_sec, char *err_buf, int32_t err_buf_len);
void lg_ff_abort(LgFFDemuxer *d);
void lg_ff_close(LgFFDemuxer *d);

int32_t lg_ff_get_info(LgFFDemuxer *d, LgFFStreamInfo *out_info);
int32_t lg_ff_get_audio_track(
    LgFFDemuxer *d,
    int32_t index,
    int32_t *out_stream_idx,
    char *title_buf,
    int32_t title_len,
    char *lang_buf,
    int32_t lang_len,
    char *codec_buf,
    int32_t codec_len,
    int32_t *out_selected
);
int32_t lg_ff_get_subtitle_track(
    LgFFDemuxer *d,
    int32_t index,
    int32_t *out_stream_idx,
    char *title_buf,
    int32_t title_len,
    char *lang_buf,
    int32_t lang_len,
    char *codec_buf,
    int32_t codec_len,
    int32_t *out_selected
);
int32_t lg_ff_select_audio(LgFFDemuxer *d, int32_t stream_idx);
int32_t lg_ff_select_subtitle(LgFFDemuxer *d, int32_t stream_idx); // pass -1 to disable embedded subtitle
int32_t lg_ff_seek(LgFFDemuxer *d, double target_sec);

// Returns: 1 = video packet, 2 = audio PCM packet, 3 = embedded subtitle text, 0 = EOF, -1 = error/aborted, -2 = transient retry
int32_t lg_ff_read_next(LgFFDemuxer *d, LgFFOutputPacket *out_pkt);

#ifdef __cplusplus
}
#endif

#endif /* LG_FFMPEG_BRIDGE_H */
