#ifndef C_APRILTAG_SHIM_H
#define C_APRILTAG_SHIM_H
#include <stdint.h>

/// AprilTag 3.4.5（BSD-2）的最小封装，只支持 tag16h5。
typedef struct {
    int id;
    int hamming;
    float decision_margin;
    double corners[8]; // 左上、右上、右下、左下，像素坐标
} sk_tag_detection;

typedef struct sk_tag_detector sk_tag_detector;

sk_tag_detector *sk_tag_detector_create(int threads, float decimate);
void sk_tag_detector_destroy(sk_tag_detector *d);
/// 返回写入 out 的个数，最多 capacity 个。
int sk_tag_detect(sk_tag_detector *d, const uint8_t *luma, int width, int height, int row_bytes, sk_tag_detection *out, int capacity);
/// 渲染一个标签的 8×8 格（含白边），供打印和测试使用。cells 为 64 字节，0 黑 255 白。
int sk_tag_render(int id, uint8_t *cells);

#endif
