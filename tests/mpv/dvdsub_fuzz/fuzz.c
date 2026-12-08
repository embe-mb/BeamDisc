// Mutation test for the patched dvdsub decoder (CHG_COLCON and animated
// subpictures). Seeds are real subpictures from a disc; each round corrupts a
// copy (byte flips, truncation, forged CHG_COLCON headers and dates), decodes
// it, drains every state, and sometimes flushes. Built with ASan + UBSan.
//   fuzz <seeds.bin> <rounds>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <libavcodec/avcodec.h>
#include <libavutil/log.h>

static uint64_t rng = 0x9e3779b97f4a7c15ull;
static uint32_t rnd(void)
{
    rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17;
    return (uint32_t)rng;
}

int main(int argc, char **argv)
{
    if (argc < 3)
        return 2;
    FILE *f = fopen(argv[1], "rb");
    if (!f)
        return 2;
    uint8_t *seeds[64]; int sizes[64]; int n = 0;
    uint32_t len;
    while (n < 64 && fread(&len, 4, 1, f) == 1 && len < 65536) {
        seeds[n] = malloc(len);
        if (fread(seeds[n], 1, len, f) != len)
            break;
        sizes[n++] = len;
    }
    fclose(f);
    long rounds = atol(argv[2]);
    av_log_set_level(AV_LOG_QUIET);

    const AVCodec *codec = avcodec_find_decoder(AV_CODEC_ID_DVD_SUBTITLE);
    AVCodecContext *ctx = avcodec_alloc_context3(codec);
    static const char pal[] = "palette: 000000, 828282, 828282, 828282, 828282, 828282, "
        "828282, 828282, 828282, bababa, 828282, 828282, 828282, 828282, 828282, 828282\n";
    ctx->extradata = av_mallocz(sizeof(pal) + AV_INPUT_BUFFER_PADDING_SIZE);
    memcpy(ctx->extradata, pal, sizeof(pal) - 1);
    ctx->extradata_size = sizeof(pal) - 1;
    ctx->pkt_timebase = (AVRational){1, 90000};
    if (avcodec_open2(ctx, codec, NULL) < 0)
        return 3;

    AVPacket *pkt = av_packet_alloc();
    long subs = 0, states = 0, maxcolors = 0;
    for (long r = 0; r < rounds; r++) {
        int s = rnd() % n;
        int size = sizes[s];
        uint8_t *buf = malloc(size + 64);
        memcpy(buf, seeds[s], size);
        if (r % 8) { // 1 in 8 rounds: the seed itself
            int flips = 1 + rnd() % 8;
            for (int i = 0; i < flips; i++) {
                int at = rnd() % size;
                switch (rnd() % 6) {
                case 0: buf[at] ^= 1u << (rnd() % 8); break;
                case 1: buf[at] = rnd(); break;
                case 2: buf[at] = 0x07; // forge a CHG_COLCON command
                        if (at + 2 < size) { buf[at + 1] = rnd() % 2; buf[at + 2] = rnd(); }
                        break;
                case 3: if (at + 4 < size) { // forge a line control
                            uint32_t v = rnd();
                            memcpy(buf + at, &v, 4);
                        }
                        break;
                case 4: buf[at] = 0xff; break;
                case 5: buf[at] = rnd() % 0x10; break;
                }
            }
            if (rnd() % 4 == 0)
                size = 1 + rnd() % size;
        }
        if (av_new_packet(pkt, size) < 0)
            return 4;
        memcpy(pkt->data, buf, size);
        pkt->pts = r * 90000;
        AVSubtitle sub;
        int got = 0;
        if (avcodec_decode_subtitle2(ctx, &sub, &got, pkt) >= 0 && got) {
            subs++;
            for (unsigned i = 0; i < sub.num_rects; i++)
                if (sub.rects[i]->nb_colors > maxcolors) maxcolors = sub.rects[i]->nb_colors;
            avsubtitle_free(&sub);
        }
        av_packet_unref(pkt);
        for (int d = 0; d < 100; d++) { // drain
            AVPacket empty = {0};
            got = 0;
            if (avcodec_decode_subtitle2(ctx, &sub, &got, &empty) < 0 || !got)
                break;
            states++;
            for (unsigned i = 0; i < sub.num_rects; i++) {
                AVSubtitleRect *rc = sub.rects[i];
                if (rc->nb_colors > maxcolors) maxcolors = rc->nb_colors;
                // every pixel must index the palette it came with
                for (int y = 0; y < rc->h; y++)
                    for (int x = 0; x < rc->w; x++)
                        if (rc->data[0][y * rc->linesize[0] + x] >= rc->nb_colors)
                            { fprintf(stderr, "pixel outside palette\n"); abort(); }
            }
            avsubtitle_free(&sub);
        }
        if (rnd() % 16 == 0)
            avcodec_flush_buffers(ctx);
        free(buf);
    }
    avcodec_free_context(&ctx);
    av_packet_free(&pkt);
    for (int i = 0; i < n; i++)
        free(seeds[i]);
    printf("rounds %ld, subtitles %ld, drained states %ld, max palette %ld\n",
           rounds, subs, states, maxcolors);
    return 0;
}
