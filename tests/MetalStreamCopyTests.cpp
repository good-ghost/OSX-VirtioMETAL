#include "TestMain.hpp"

#include <vector>

#include "../bundle/src/VVMetalStreamCopy.h"

namespace {
constexpr uint8_t kGuard = 0xa5;

uint8_t pattern(size_t i)
{
    return static_cast<uint8_t>(i * 131 + (i >> 8) * 7 + 3);
}
} // namespace

// 원본·대상의 정렬과 길이를 바꿔 가며 내용이 같고 앞뒤를 건드리지 않는지 본다(넘겨 읽기는 ASan이 잡는다).
VV_TEST(streamCopy_everyAlignmentAndLength)
{
    const size_t lengths[] = {0, 1, 15, 16, 63, 64, 65, 127, 128, 129, 200, 1000, 4096, 4097};
    for (size_t sourceOffset = 0; sourceOffset < 64; sourceOffset += 3) {
        for (size_t targetOffset = 0; targetOffset < 20; targetOffset += 5) {
            for (const size_t length : lengths) {
                std::vector<uint8_t> source(sourceOffset + length);
                for (size_t i = 0; i < length; ++i) {
                    source[sourceOffset + i] = pattern(i);
                }
                std::vector<uint8_t> target(targetOffset + length + 16, kGuard);
                VVMetalStreamCopy(target.data() + targetOffset, source.data() + sourceOffset, length);
                bool same = true;
                for (size_t i = 0; i < target.size(); ++i) {
                    const bool inside = i >= targetOffset && i < targetOffset + length;
                    same = same && target[i] == (inside ? pattern(i - targetOffset) : kGuard);
                }
                VV_EXPECT(same);
            }
        }
    }
}
