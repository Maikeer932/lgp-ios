#include "LgFFmpegBridge.h"

#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if __has_include(<Libavformat/avformat.h>)
#include <Libavformat/avformat.h>
#include <Libavcodec/avcodec.h>
#include <Libavutil/avutil.h>
#include <Libavutil/channel_layout.h>
#include <Libavutil/dict.h>
#include <Libavutil/mathematics.h>
#include <Libavutil/samplefmt.h>
#include <Libswresample/swresample.h>
#else
#include <libavformat/avformat.h>
#include <libavcodec/avcodec.h>
#include <libavutil/avutil.h>
#include <libavutil/channel_layout.h>
#include <libavutil/dict.h>
#include <libavutil/mathematics.h>
#include <libavutil/samplefmt.h>
#include <libswresample/swresample.h>
#endif

#define LG_AUDIO_OUT_RATE 48000
#define LG_AUDIO_OUT_CHANNELS 2

struct LgFFDemuxer {
    AVFormatContext *fmt_ctx;
    int32_t video_stream_idx;
    int32_t audio_stream_idx;
    int32_t audio_streams[32];
    int32_t audio_stream_count;

    int32_t subtitle_stream_idx;
    int32_t subtitle_streams[32];
    int32_t subtitle_stream_count;

    AVCodecContext *audio_ctx;
    struct SwrContext *swr_ctx;
    AVFrame *audio_frame;
    AVPacket *pkt;

    uint8_t *pcm_buf;
    int32_t pcm_buf_cap;

    char sub_text_buf[4096];

    int32_t waiting_keyframe;
    double fps;
    double last_video_pts;
    double last_audio_pts;
    int64_t audio_sample_cursor;
    int32_t audio_cursor_initialized;
    int32_t pending_audio_frames;

    atomic_int aborted;
};

static int lg_interrupt_cb(void *opaque) {
    LgFFDemuxer *d = (LgFFDemuxer *)opaque;
    return (d && atomic_load(&d->aborted)) ? 1 : 0;
}

static double lg_q2d(AVRational r) {
    return (r.den != 0) ? ((double)r.num / (double)r.den) : 0.0;
}

static int lg_is_text_subtitle_codec(enum AVCodecID cid) {
    switch (cid) {
        case AV_CODEC_ID_SUBRIP:
        case AV_CODEC_ID_SRT:
        case AV_CODEC_ID_ASS:
        case AV_CODEC_ID_SSA:
        case AV_CODEC_ID_WEBVTT:
        case AV_CODEC_ID_MOV_TEXT:
        case AV_CODEC_ID_TEXT:
            return 1;
        default:
            return 0;
    }
}

/// Extract clean UTF-8 text from an embedded SRT / ASS / SSA / WebVTT / mov_text packet.
static int32_t lg_extract_subtitle_text(
    enum AVCodecID cid,
    const uint8_t *data,
    int32_t size,
    char *out_buf,
    int32_t out_cap
) {
    if (!data || size <= 0 || !out_buf || out_cap <= 1) return 0;

    const uint8_t *src = data;
    int32_t len = size;

    // mov_text packets start with a 2-byte big-endian text length prefix
    if (cid == AV_CODEC_ID_MOV_TEXT && len >= 2) {
        int32_t txt_len = ((int32_t)src[0] << 8) | (int32_t)src[1];
        if (txt_len > 0 && txt_len + 2 <= len) {
            src += 2;
            len = txt_len;
        }
    }

    // Matroska ASS/SSA packet format: ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text (8 commas before text)
    if (cid == AV_CODEC_ID_ASS || cid == AV_CODEC_ID_SSA) {
        int commas = 0;
        int32_t i = 0;
        while (i < len && commas < 8) {
            if (src[i] == ',') commas++;
            i++;
        }
        if (commas == 8 && i < len) {
            src += i;
            len -= i;
        }
    }

    int32_t w = 0;
    int in_brace = 0;
    int in_angle = 0;
    for (int32_t i = 0; i < len && w < out_cap - 1; i++) {
        uint8_t c = src[i];
        if (c == '\r') continue;
        if (c == '{' && i + 1 < len && src[i + 1] == '\\') {
            in_brace = 1;
            continue;
        }
        if (in_brace) {
            if (c == '}') in_brace = 0;
            continue;
        }
        if (c == '<') {
            in_angle = 1;
            continue;
        }
        if (in_angle) {
            if (c == '>') in_angle = 0;
            continue;
        }
        if (c == '\\' && i + 1 < len && (src[i + 1] == 'N' || src[i + 1] == 'n')) {
            out_buf[w++] = '\n';
            i++;
            continue;
        }
        if (c == '\\' && i + 1 < len && src[i + 1] == 'h') {
            out_buf[w++] = ' ';
            i++;
            continue;
        }
        out_buf[w++] = (char)c;
    }

    // Trim trailing whitespace/newlines
    while (w > 0 && (out_buf[w - 1] == '\n' || out_buf[w - 1] == ' ' || out_buf[w - 1] == '\t')) {
        w--;
    }
    out_buf[w] = '\0';
    return w;
}

static void lg_close_audio_decoder(LgFFDemuxer *d) {
    if (d->audio_frame) {
        av_frame_free(&d->audio_frame);
    }
    if (d->swr_ctx) {
        swr_free(&d->swr_ctx);
    }
    if (d->audio_ctx) {
        avcodec_free_context(&d->audio_ctx);
    }
    d->pending_audio_frames = 0;
}

static int lg_open_audio_decoder(LgFFDemuxer *d, int32_t stream_idx) {
    lg_close_audio_decoder(d);
    if (!d->fmt_ctx || stream_idx < 0 || stream_idx >= (int32_t)d->fmt_ctx->nb_streams) {
        return -1;
    }
    AVStream *st = d->fmt_ctx->streams[stream_idx];
    if (!st || !st->codecpar) return -1;

    const AVCodec *codec = avcodec_find_decoder(st->codecpar->codec_id);
    if (!codec) return -1;

    AVCodecContext *ctx = avcodec_alloc_context3(codec);
    if (!ctx) return -1;

    if (avcodec_parameters_to_context(ctx, st->codecpar) < 0 ||
        avcodec_open2(ctx, codec, NULL) < 0) {
        avcodec_free_context(&ctx);
        return -1;
    }

    AVChannelLayout out_layout;
    memset(&out_layout, 0, sizeof(out_layout));
    av_channel_layout_default(&out_layout, LG_AUDIO_OUT_CHANNELS);

    struct SwrContext *swr = NULL;
    int in_rate = ctx->sample_rate > 0 ? ctx->sample_rate : LG_AUDIO_OUT_RATE;
    int ret = swr_alloc_set_opts2(
        &swr,
        &out_layout,
        AV_SAMPLE_FMT_S16,
        LG_AUDIO_OUT_RATE,
        &ctx->ch_layout,
        ctx->sample_fmt,
        in_rate,
        0,
        NULL
    );
    av_channel_layout_uninit(&out_layout);

    if (ret < 0 || !swr || swr_init(swr) < 0) {
        if (swr) swr_free(&swr);
        avcodec_free_context(&ctx);
        return -1;
    }

    AVFrame *frm = av_frame_alloc();
    if (!frm) {
        swr_free(&swr);
        avcodec_free_context(&ctx);
        return -1;
    }

    d->audio_ctx = ctx;
    d->swr_ctx = swr;
    d->audio_frame = frm;
    d->audio_stream_idx = stream_idx;
    d->audio_cursor_initialized = 0;
    return 0;
}

LgFFDemuxer *lg_ff_open(const char *url, const char *auth_header, double start_sec, char *err_buf, int32_t err_buf_len) {
    LgFFDemuxer *d = (LgFFDemuxer *)calloc(1, sizeof(LgFFDemuxer));
    if (!d) return NULL;
    atomic_init(&d->aborted, 0);
    d->video_stream_idx = -1;
    d->audio_stream_idx = -1;
    d->subtitle_stream_idx = -1;

    AVFormatContext *ctx = avformat_alloc_context();
    if (!ctx) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, (size_t)err_buf_len, "alloc_context failed");
        free(d);
        return NULL;
    }
    ctx->interrupt_callback.callback = lg_interrupt_cb;
    ctx->interrupt_callback.opaque = d;
    // 512 KiB / 0.5s 探针：100% 命中详情页 1.5MiB 本地预热缓存，零额外网络等待秒开；
    // 严禁设置 AVFMT_FLAG_FAST_SEEK：会导致 MKV 跳过文件尾 Cues 索引改用粗略估算跳转并顺序扫描数百 MB 卡死续播
    ctx->probesize = 512 * 1024;
    ctx->max_analyze_duration = 500000;

    AVDictionary *opts = NULL;
    int is_loopback = (url && (strncmp(url, "http://127.0.0.1", 16) == 0 || strncmp(url, "http://localhost", 16) == 0));
    if (!is_loopback) {
        av_dict_set(&opts, "reconnect", "1", 0);
        av_dict_set(&opts, "reconnect_streamed", "1", 0);
        av_dict_set(&opts, "reconnect_delay_max", "3", 0);
    }
    av_dict_set(&opts, "rw_timeout", "15000000", 0);
    av_dict_set(&opts, "recv_buffer_size", "262144", 0);
    if (auth_header && auth_header[0] != '\0') {
        size_t hlen = strlen(auth_header) + 48;
        char *hbuf = (char *)malloc(hlen);
        if (hbuf) {
            snprintf(hbuf, hlen, "X-Emby-Authorization: %s\r\n", auth_header);
            av_dict_set(&opts, "headers", hbuf, 0);
            free(hbuf);
        }
    }

    int open_ret = avformat_open_input(&ctx, url, NULL, &opts);
    av_dict_free(&opts);
    if (open_ret < 0 || atomic_load(&d->aborted)) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, (size_t)err_buf_len, "open_input=%d", open_ret);
        if (ctx) avformat_close_input(&ctx);
        free(d);
        return NULL;
    }
    d->fmt_ctx = ctx;

    int find_ret = avformat_find_stream_info(ctx, NULL);
    if (find_ret < 0 || atomic_load(&d->aborted)) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, (size_t)err_buf_len, "find_stream_info=%d", find_ret);
        lg_ff_close(d);
        return NULL;
    }

    int v_idx = av_find_best_stream(ctx, AVMEDIA_TYPE_VIDEO, -1, -1, NULL, 0);
    if (v_idx < 0) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, (size_t)err_buf_len, "no video stream");
        lg_ff_close(d);
        return NULL;
    }
    AVStream *vst = ctx->streams[v_idx];
    enum AVCodecID vcid = vst->codecpar->codec_id;
    if (vcid != AV_CODEC_ID_H264 && vcid != AV_CODEC_ID_HEVC) {
        if (err_buf && err_buf_len > 0) snprintf(err_buf, (size_t)err_buf_len, "unsupported codec=%d", (int)vcid);
        lg_ff_close(d);
        return NULL;
    }
    d->video_stream_idx = v_idx;

    double afps = lg_q2d(vst->avg_frame_rate);
    double rfps = lg_q2d(vst->r_frame_rate);
    d->fps = (afps > 1.0 && afps < 240.0) ? afps : ((rfps > 1.0 && rfps < 240.0) ? rfps : 30.0);

    for (unsigned int i = 0; i < ctx->nb_streams; i++) {
        AVCodecParameters *cp = ctx->streams[i]->codecpar;
        if (cp->codec_type == AVMEDIA_TYPE_AUDIO && d->audio_stream_count < 32) {
            d->audio_streams[d->audio_stream_count++] = (int32_t)i;
        } else if (cp->codec_type == AVMEDIA_TYPE_SUBTITLE &&
                   lg_is_text_subtitle_codec(cp->codec_id) &&
                   d->subtitle_stream_count < 32) {
            d->subtitle_streams[d->subtitle_stream_count++] = (int32_t)i;
        }
    }
    int a_idx = av_find_best_stream(ctx, AVMEDIA_TYPE_AUDIO, -1, v_idx, NULL, 0);
    if (a_idx >= 0) {
        lg_open_audio_decoder(d, a_idx);
    }

    if (d->subtitle_stream_count > 0) {
        d->subtitle_stream_idx = d->subtitle_streams[0];
    }

    d->pkt = av_packet_alloc();
    if (!d->pkt) {
        lg_ff_close(d);
        return NULL;
    }

    if (start_sec > 1.0) {
        double vtb = lg_q2d(vst->time_base);
        int seek_ret = -1;
        if (vtb > 0.0) {
            int64_t vts = (int64_t)(start_sec / vtb);
            seek_ret = avformat_seek_file(ctx, v_idx, INT64_MIN, vts, vts, AVSEEK_FLAG_BACKWARD);
        }
        if (seek_ret < 0) {
            int64_t ts = (int64_t)(start_sec * (double)AV_TIME_BASE);
            seek_ret = av_seek_frame(ctx, -1, ts, AVSEEK_FLAG_BACKWARD);
        }
        if (seek_ret >= 0) {
            d->waiting_keyframe = 1;
            d->last_video_pts = start_sec;
            d->last_audio_pts = start_sec;
        }
    }

    return d;
}

void lg_ff_abort(LgFFDemuxer *d) {
    if (d) atomic_store(&d->aborted, 1);
}

void lg_ff_close(LgFFDemuxer *d) {
    if (!d) return;
    atomic_store(&d->aborted, 1);
    lg_close_audio_decoder(d);
    if (d->pkt) av_packet_free(&d->pkt);
    if (d->fmt_ctx) avformat_close_input(&d->fmt_ctx);
    if (d->pcm_buf) free(d->pcm_buf);
    free(d);
}

int32_t lg_ff_get_info(LgFFDemuxer *d, LgFFStreamInfo *out_info) {
    if (!d || !d->fmt_ctx || d->video_stream_idx < 0 || !out_info) return -1;
    AVStream *vst = d->fmt_ctx->streams[d->video_stream_idx];
    AVCodecParameters *cp = vst->codecpar;
    memset(out_info, 0, sizeof(*out_info));
    out_info->width = cp->width;
    out_info->height = cp->height;
    out_info->video_codec_kind = (cp->codec_id == AV_CODEC_ID_HEVC) ? 2 : 1;
    out_info->fps = d->fps;
    out_info->duration_sec = (d->fmt_ctx->duration > 0) ? ((double)d->fmt_ctx->duration / (double)AV_TIME_BASE) : 0.0;
    out_info->extradata = cp->extradata;
    out_info->extradata_size = cp->extradata_size;
    out_info->color_primaries = (int32_t)cp->color_primaries;
    out_info->color_trc = (int32_t)cp->color_trc;
    out_info->color_space = (int32_t)cp->color_space;
    out_info->full_range = (cp->color_range == AVCOL_RANGE_JPEG) ? 1 : 0;
    out_info->audio_track_count = d->audio_stream_count;
    out_info->active_audio_stream_idx = d->audio_stream_idx;
    out_info->subtitle_track_count = d->subtitle_stream_count;
    out_info->active_subtitle_stream_idx = d->subtitle_stream_idx;
    return 0;
}

static int32_t lg_fill_track_meta(
    AVStream *st,
    int32_t sidx,
    int32_t active_idx,
    int32_t *out_stream_idx,
    char *title_buf,
    int32_t title_len,
    char *lang_buf,
    int32_t lang_len,
    char *codec_buf,
    int32_t codec_len,
    int32_t *out_selected
) {
    if (out_stream_idx) *out_stream_idx = sidx;
    if (out_selected) *out_selected = (sidx == active_idx) ? 1 : 0;

    AVDictionaryEntry *t = av_dict_get(st->metadata, "title", NULL, 0);
    AVDictionaryEntry *l = av_dict_get(st->metadata, "language", NULL, 0);
    const char *cname = avcodec_get_name(st->codecpar->codec_id);

    if (title_buf && title_len > 0) snprintf(title_buf, (size_t)title_len, "%s", (t && t->value) ? t->value : "");
    if (lang_buf && lang_len > 0) snprintf(lang_buf, (size_t)lang_len, "%s", (l && l->value) ? l->value : "");
    if (codec_buf && codec_len > 0) snprintf(codec_buf, (size_t)codec_len, "%s", cname ? cname : "");
    return 0;
}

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
) {
    if (!d || !d->fmt_ctx || index < 0 || index >= d->audio_stream_count) return -1;
    int32_t sidx = d->audio_streams[index];
    return lg_fill_track_meta(
        d->fmt_ctx->streams[sidx], sidx, d->audio_stream_idx,
        out_stream_idx, title_buf, title_len, lang_buf, lang_len, codec_buf, codec_len, out_selected
    );
}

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
) {
    if (!d || !d->fmt_ctx || index < 0 || index >= d->subtitle_stream_count) return -1;
    int32_t sidx = d->subtitle_streams[index];
    return lg_fill_track_meta(
        d->fmt_ctx->streams[sidx], sidx, d->subtitle_stream_idx,
        out_stream_idx, title_buf, title_len, lang_buf, lang_len, codec_buf, codec_len, out_selected
    );
}

int32_t lg_ff_select_audio(LgFFDemuxer *d, int32_t stream_idx) {
    if (!d) return -1;
    return lg_open_audio_decoder(d, stream_idx);
}

int32_t lg_ff_select_subtitle(LgFFDemuxer *d, int32_t stream_idx) {
    if (!d) return -1;
    if (stream_idx < 0) {
        d->subtitle_stream_idx = -1;
        return 0;
    }
    for (int32_t i = 0; i < d->subtitle_stream_count; i++) {
        if (d->subtitle_streams[i] == stream_idx) {
            d->subtitle_stream_idx = stream_idx;
            return 0;
        }
    }
    return -1;
}

int32_t lg_ff_seek(LgFFDemuxer *d, double target_sec) {
    if (!d || !d->fmt_ctx) return -1;
    int ret = -1;
    if (d->video_stream_idx >= 0 && d->video_stream_idx < (int32_t)d->fmt_ctx->nb_streams) {
        AVStream *vst = d->fmt_ctx->streams[d->video_stream_idx];
        double vtb = lg_q2d(vst->time_base);
        if (vtb > 0.0) {
            int64_t vts = (int64_t)(target_sec / vtb);
            ret = avformat_seek_file(d->fmt_ctx, d->video_stream_idx, INT64_MIN, vts, vts, AVSEEK_FLAG_BACKWARD);
        }
    }
    if (ret < 0) {
        int64_t ts = (int64_t)(target_sec * (double)AV_TIME_BASE);
        ret = av_seek_frame(d->fmt_ctx, -1, ts, AVSEEK_FLAG_BACKWARD);
    }
    if (d->audio_ctx) avcodec_flush_buffers(d->audio_ctx);
    d->pending_audio_frames = 0;
    d->waiting_keyframe = 1;
    d->last_video_pts = target_sec;
    d->last_audio_pts = target_sec;
    d->audio_cursor_initialized = 0;
    return ret;
}

static int32_t lg_pop_decoded_audio_frame(LgFFDemuxer *d, LgFFOutputPacket *out_pkt) {
    if (!d->audio_ctx || !d->swr_ctx || !d->audio_frame) return 0;
    while (avcodec_receive_frame(d->audio_ctx, d->audio_frame) == 0) {
        AVFrame *frm = d->audio_frame;
        int in_samples = frm->nb_samples;
        if (in_samples <= 0) {
            av_frame_unref(frm);
            continue;
        }
        int64_t in_rate = d->audio_ctx->sample_rate > 0 ? d->audio_ctx->sample_rate : LG_AUDIO_OUT_RATE;
        int64_t delay = swr_get_delay(d->swr_ctx, in_rate);
        int max_out = (int)av_rescale_rnd(delay + in_samples, LG_AUDIO_OUT_RATE, in_rate, AV_ROUND_UP);
        int need_bytes = max_out * LG_AUDIO_OUT_CHANNELS * (int)sizeof(int16_t);
        if (need_bytes > d->pcm_buf_cap) {
            uint8_t *nb = (uint8_t *)realloc(d->pcm_buf, (size_t)need_bytes);
            if (!nb) {
                av_frame_unref(frm);
                return 0;
            }
            d->pcm_buf = nb;
            d->pcm_buf_cap = need_bytes;
        }

        uint8_t *out_planes[1] = { d->pcm_buf };
        int converted = swr_convert(
            d->swr_ctx,
            out_planes,
            max_out,
            (const uint8_t **)frm->extended_data,
            in_samples
        );
        AVStream *ast = d->fmt_ctx->streams[d->audio_stream_idx];
        double pts = (frm->best_effort_timestamp != AV_NOPTS_VALUE)
            ? ((double)frm->best_effort_timestamp * lg_q2d(ast->time_base))
            : d->last_audio_pts;
        av_frame_unref(frm);

        if (converted > 0) {
            // Sample-accurate monotonic audio clock: eliminates ±0.5ms MKV millisecond PTS jitter crackling
            int64_t raw_sample_pts = (int64_t)(pts * (double)LG_AUDIO_OUT_RATE + 0.5);
            if (!d->audio_cursor_initialized ||
                llabs(raw_sample_pts - d->audio_sample_cursor) > (LG_AUDIO_OUT_RATE / 12)) {
                d->audio_sample_cursor = raw_sample_pts > 0 ? raw_sample_pts : 0;
                d->audio_cursor_initialized = 1;
            }
            double smooth_pts = (double)d->audio_sample_cursor / (double)LG_AUDIO_OUT_RATE;
            d->audio_sample_cursor += converted;
            d->last_audio_pts = (double)d->audio_sample_cursor / (double)LG_AUDIO_OUT_RATE;

            memset(out_pkt, 0, sizeof(*out_pkt));
            out_pkt->kind = 2;
            out_pkt->data = d->pcm_buf;
            out_pkt->size = converted * LG_AUDIO_OUT_CHANNELS * (int32_t)sizeof(int16_t);
            out_pkt->sample_count = converted;
            out_pkt->pts_sec = smooth_pts;
            out_pkt->dts_sec = smooth_pts;
            out_pkt->duration_sec = (double)converted / (double)LG_AUDIO_OUT_RATE;
            out_pkt->is_keyframe = 1;
            d->pending_audio_frames = 1;
            return 2;
        }
    }
    d->pending_audio_frames = 0;
    return 0;
}

int32_t lg_ff_read_next(LgFFDemuxer *d, LgFFOutputPacket *out_pkt) {
    if (!d || !d->fmt_ctx || !d->pkt || !out_pkt) return -1;

    if (d->pending_audio_frames) {
        int32_t got = lg_pop_decoded_audio_frame(d, out_pkt);
        if (got == 2) return 2;
    }

    while (!atomic_load(&d->aborted)) {
        av_packet_unref(d->pkt);
        int ret = av_read_frame(d->fmt_ctx, d->pkt);
        if (ret < 0) {
            if (atomic_load(&d->aborted)) return -1;
            if (ret == AVERROR_EOF) return 0;
            return -2;
        }

        if (d->pkt->stream_index == d->video_stream_idx) {
            int is_key = (d->pkt->flags & AV_PKT_FLAG_KEY) ? 1 : 0;
            if (d->waiting_keyframe) {
                if (!is_key) continue;
                d->waiting_keyframe = 0;
            }
            AVStream *vst = d->fmt_ctx->streams[d->video_stream_idx];
            double tb = lg_q2d(vst->time_base);
            int64_t raw_pts = (d->pkt->pts != AV_NOPTS_VALUE) ? d->pkt->pts : d->pkt->dts;
            double pts = (raw_pts != AV_NOPTS_VALUE) ? ((double)raw_pts * tb) : d->last_video_pts;
            if (pts < 0) pts = 0;
            d->last_video_pts = pts;
            double dts = (d->pkt->dts != AV_NOPTS_VALUE) ? ((double)d->pkt->dts * tb) : pts;
            double dur = (d->pkt->duration > 0) ? ((double)d->pkt->duration * tb) : (1.0 / d->fps);

            memset(out_pkt, 0, sizeof(*out_pkt));
            out_pkt->kind = 1;
            out_pkt->data = d->pkt->data;
            out_pkt->size = d->pkt->size;
            out_pkt->pts_sec = pts;
            out_pkt->dts_sec = dts;
            out_pkt->duration_sec = dur;
            out_pkt->is_keyframe = is_key;
            return 1;
        } else if (d->pkt->stream_index == d->audio_stream_idx && d->audio_ctx) {
            if (d->waiting_keyframe) continue;
            if (avcodec_send_packet(d->audio_ctx, d->pkt) == 0) {
                int32_t got = lg_pop_decoded_audio_frame(d, out_pkt);
                if (got == 2) return 2;
            }
        } else if (d->subtitle_stream_idx >= 0 && d->pkt->stream_index == d->subtitle_stream_idx) {
            if (d->waiting_keyframe) continue;
            AVStream *sst = d->fmt_ctx->streams[d->subtitle_stream_idx];
            int32_t txt_len = lg_extract_subtitle_text(
                sst->codecpar->codec_id,
                d->pkt->data,
                d->pkt->size,
                d->sub_text_buf,
                (int32_t)sizeof(d->sub_text_buf)
            );
            if (txt_len > 0) {
                double tb = lg_q2d(sst->time_base);
                double pts = (d->pkt->pts != AV_NOPTS_VALUE) ? ((double)d->pkt->pts * tb) : d->last_video_pts;
                double dur = (d->pkt->duration > 0) ? ((double)d->pkt->duration * tb) : 4.0;
                if (dur < 0.5) dur = 2.0;
                if (dur > 15.0) dur = 15.0;
                memset(out_pkt, 0, sizeof(*out_pkt));
                out_pkt->kind = 3;
                out_pkt->data = (const uint8_t *)d->sub_text_buf;
                out_pkt->size = txt_len;
                out_pkt->pts_sec = pts > 0 ? pts : 0;
                out_pkt->dts_sec = out_pkt->pts_sec;
                out_pkt->duration_sec = dur;
                out_pkt->is_keyframe = 1;
                return 3;
            }
        }
    }
    return -1;
}
