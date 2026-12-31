#include "cadence.h"

namespace {
using namespace video;
static_assert(!redundant(-1, 0));
static_assert(!redundant(33000, 10000));
static_assert(!redundant(0, 16667));
static_assert(redundant(16667, 33333));
static_assert(redundant(16667, step + step / 4));
static_assert(!redundant(16667, step + step / 4 + 1));
static_assert(!redundant(16667, 90000));

// Compare against the original renderer's while-loop, including fractional
// rates and repeated 30 fps output pictures for slower sources.
constexpr int countSkipped(int numerator, int denominator, int frames) {
    int64_t slot = 0;
    int skipped = 0;
    for (int i = 0; i < frames - 1; ++i) {
        auto pts = int64_t(i) * 1000000 * denominator / numerator;
        auto next = int64_t(i + 1) * 1000000 * denominator / numerator;
        auto previous = slot;
        while (slot < next - step / 4) slot += step;
        if (redundant(pts, next) != (slot == previous)) return -1;
        if (slot == previous) ++skipped;
    }
    return skipped;
}
static_assert(countSkipped(24, 1, 240) == 0);
static_assert(countSkipped(30, 1, 300) == 0);
static_assert(countSkipped(60, 1, 600) == 299);
static_assert(countSkipped(120, 1, 1200) == 899);
static_assert(countSkipped(60000, 1001, 6000) > 2900);
}
