#include <webp/encode.h>
#include <webp/mux.h>

// Input is straight RGBA; caller owns the returned allocation via PeelFree.
size_t PeelWebP(const uint8_t *rgba, int edge, float quality, uint8_t **out) {
    return WebPEncodeRGBA(rgba, edge, edge, edge * 4, quality, out);
}

void PeelFree(void *ptr) { WebPFree(ptr); }

WebPAnimEncoder *PeelAnimStart(int edge) {
    WebPAnimEncoderOptions options;
    if (!WebPAnimEncoderOptionsInit(&options)) return NULL;
    options.minimize_size = 1;
    return WebPAnimEncoderNew(edge, edge, &options);
}

int PeelAnimAdd(WebPAnimEncoder *encoder, const uint8_t *rgba, int edge, int ms, float quality) {
    WebPConfig config;
    WebPPicture picture;
    if (!WebPConfigInit(&config) || !WebPPictureInit(&picture)) return 0;
    config.quality = quality;
    config.method = 2;
    config.thread_level = 1;
    picture.use_argb = 1;
    picture.width = edge;
    picture.height = edge;
    int ok = WebPPictureImportRGBA(&picture, rgba, edge * 4) &&
             WebPAnimEncoderAdd(encoder, &picture, ms, &config);
    WebPPictureFree(&picture);
    return ok;
}

size_t PeelAnimFinish(WebPAnimEncoder *encoder, int ms, uint8_t **out) {
    WebPData result;
    WebPDataInit(&result);
    if (!WebPAnimEncoderAdd(encoder, NULL, ms, NULL) || !WebPAnimEncoderAssemble(encoder, &result)) {
        WebPDataClear(&result);
        return 0;
    }
    *out = (uint8_t *)result.bytes;
    return result.size;
}

void PeelAnimDestroy(WebPAnimEncoder *encoder) { WebPAnimEncoderDelete(encoder); }
