#include "include/CAprilTag.h"
#include "apriltag.h"
#include "tag16h5.h"
#include "common/image_u8.h"
#include "common/zarray.h"
#include <stdlib.h>

struct sk_tag_detector {
    apriltag_detector_t *detector;
    apriltag_family_t *family;
};

sk_tag_detector *sk_tag_detector_create(int threads, float decimate) {
    sk_tag_detector *d = calloc(1, sizeof(*d));
    if (!d) return NULL;
    d->family = tag16h5_create();
    d->detector = apriltag_detector_create();
    if (!d->family || !d->detector) { sk_tag_detector_destroy(d); return NULL; }
    // tag16h5 码距小，不允许纠错，降低误检。
    apriltag_detector_add_family_bits(d->detector, d->family, 0);
    d->detector->nthreads = threads;
    d->detector->quad_decimate = decimate;
    d->detector->refine_edges = 1;
    return d;
}

void sk_tag_detector_destroy(sk_tag_detector *d) {
    if (!d) return;
    if (d->detector) apriltag_detector_destroy(d->detector);
    if (d->family) tag16h5_destroy(d->family);
    free(d);
}

int sk_tag_detect(sk_tag_detector *d, const uint8_t *luma, int width, int height, int row_bytes, sk_tag_detection *out, int capacity) {
    image_u8_t im = { .width = width, .height = height, .stride = row_bytes, .buf = (uint8_t *)luma };
    zarray_t *found = apriltag_detector_detect(d->detector, &im);
    if (!found) return 0;
    int n = 0;
    for (int i = 0; i < zarray_size(found) && n < capacity; i++) {
        apriltag_detection_t *t;
        zarray_get(found, i, &t);
        out[n].id = t->id;
        out[n].hamming = t->hamming;
        out[n].decision_margin = t->decision_margin;
        // 库内次序从左下起逆时针，换成从左上起顺时针。
        static const int order[4] = {3, 2, 1, 0};
        for (int k = 0; k < 4; k++) {
            out[n].corners[2 * k] = t->p[order[k]][0];
            out[n].corners[2 * k + 1] = t->p[order[k]][1];
        }
        n++;
    }
    apriltag_detections_destroy(found);
    return n;
}

int sk_tag_render(int id, uint8_t *cells) {
    apriltag_family_t *f = tag16h5_create();
    if (id < 0 || id >= (int)f->ncodes) { tag16h5_destroy(f); return 0; }
    image_u8_t *im = apriltag_to_image(f, id);
    int ok = im && im->width == 8 && im->height == 8;
    if (ok) for (int y = 0; y < 8; y++) for (int x = 0; x < 8; x++) cells[y * 8 + x] = im->buf[y * im->stride + x];
    if (im) image_u8_destroy(im);
    tag16h5_destroy(f);
    return ok;
}
