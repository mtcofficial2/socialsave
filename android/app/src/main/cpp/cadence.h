#pragma once
#include <stdint.h>

namespace video {
// Match FitSurface.emitUntil: slots strictly before pts - step/4 belong
// to the preceding picture. Two boundaries with the same slot count
// leave no output slot for the intervening picture.
constexpr int64_t step = 1000000 / 30;
constexpr int64_t boundary(int64_t pts) {
    return pts <= step / 4 ? 0 : 1 + (pts - step / 4 - 1) / step;
}
constexpr bool redundant(int64_t pending, int64_t next) {
    return pending >= 0 && next >= pending && boundary(pending) == boundary(next);
}
}
