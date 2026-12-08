// 변환기 단위 시험의 최소 틀 (P12, WI-12.001). 외부 시험 프레임워크 없이 등록·실행·실패 집계만 한다.
#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace vvair2spv::test {

using TestFunction = void (*)();

struct Registration {
    Registration(const char *name, TestFunction function);
};

// 실패를 기록하고 계속한다(한 시험 안의 다른 검사도 보이게).
void fail(const char *file, int line, const std::string &message);

// 시험이 만든 SPIR-V를 출력 폴더에 쓴다. build.sh가 이 파일들을 spirv-val로 검증한다.
void writeSpirv(const std::string &name, const std::vector<uint32_t> &words);

// converter/tests/fixtures/의 파일을 읽는다. 없으면 실패로 기록하고 빈 배열을 돌려준다.
std::vector<uint8_t> readFixture(const std::string &name);

// fixtures 폴더의 함수 비트코드 이름(<커널>.<source|metallib>.bc) 목록.
const std::vector<std::string> &functionBitcodeFixtures();

}  // namespace vvair2spv::test

#define VV_TEST(name)                                                                  \
    static void name();                                                                \
    static const ::vvair2spv::test::Registration name##_registration(#name, &name); \
    static void name()

#define VV_CHECK(condition)                                                     \
    do {                                                                        \
        if (!(condition)) {                                                     \
            ::vvair2spv::test::fail(__FILE__, __LINE__, "check failed: " #condition); \
        }                                                                       \
    } while (0)

#define VV_CHECK_EQ(actual, expected)                                                                     \
    do {                                                                                                  \
        const auto vvActual = (actual);                                                                   \
        const auto vvExpected = (expected);                                                               \
        if (!(vvActual == vvExpected)) {                                                                  \
            ::vvair2spv::test::fail(__FILE__, __LINE__,                                                   \
                                    "expected " #actual " == " #expected ": got " + std::to_string(vvActual) + \
                                        " vs " + std::to_string(vvExpected));                             \
        }                                                                                                 \
    } while (0)
