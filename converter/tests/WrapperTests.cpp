// AIR 비트코드 래퍼 검증 시험 (P12, WI-12.002, NFR-019).
// fixture는 우리 장치의 함수 객체가 준 -bitcodeData(MA-36)다(converter/tests/fixtures/README.md).
#include "Test.hpp"

#include "air/BitcodeWrapper.hpp"

#include <chrono>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <vector>

using vvair2spv::air::extractBitcode;
using vvair2spv::air::WrapperResult;

namespace {

constexpr size_t kHeaderBytes = 20;
// 무작위 입력 시험 횟수. 결과(시간·횟수)는 출력으로 남겨 WI 기록에 쓴다.
constexpr int kMutationsPerFixture = 5000;
constexpr int kRandomBuffers = 20000;
constexpr size_t kMaxRandomBufferBytes = 256;
// 재현할 수 있게 고정한 씨앗.
constexpr uint64_t kSeed = 20261204;

void put32(std::vector<uint8_t> &bytes, size_t at, uint32_t value)
{
    for (int i = 0; i < 4; ++i) {
        bytes[at + i] = static_cast<uint8_t>(value >> (8 * i));
    }
}

// 머리 + 'BC' 0xC0DE로 시작하는 비트코드(length 바이트) + 뒤 채움(padding 바이트)
std::vector<uint8_t> makeWrapper(uint32_t offset, uint32_t length, size_t bitcodeBytes, size_t padding)
{
    std::vector<uint8_t> bytes(kHeaderBytes + bitcodeBytes + padding, 0);
    put32(bytes, 0, 0x0B17C0DE);
    put32(bytes, 4, 0);
    put32(bytes, 8, offset);
    put32(bytes, 12, length);
    put32(bytes, 16, 0xFFFFFFFF);
    if (bitcodeBytes >= 4) {
        const uint8_t magic[4] = {0x42, 0x43, 0xC0, 0xDE};
        std::memcpy(bytes.data() + kHeaderBytes, magic, 4);
    }
    return bytes;
}

bool spanInside(const WrapperResult &result, const std::vector<uint8_t> &input)
{
    const uint8_t *begin = input.data();
    const uint8_t *end = begin + input.size();
    return result.bitcode.data >= begin && result.bitcode.size <= static_cast<size_t>(end - result.bitcode.data);
}

// 간단한 선형 합동 생성기(64비트). 플랫폼마다 같은 수열을 내도록 표준 라이브러리 분포를 쓰지 않는다.
struct Random {
    uint64_t state;
    uint32_t next()
    {
        state = state * 6364136223846793005ull + 1442695040888963407ull;
        return static_cast<uint32_t>(state >> 33);
    }
};

}  // namespace

VV_TEST(function_bitcode_fixtures_are_accepted)
{
    for (const std::string &name : vvair2spv::test::functionBitcodeFixtures()) {
        const std::vector<uint8_t> input = vvair2spv::test::readFixture(name);
        const WrapperResult result = extractBitcode(input.data(), input.size());
        if (!result.ok) {
            vvair2spv::test::fail(__FILE__, __LINE__, name + ": " + result.error);
            continue;
        }
        // Apple 래퍼: 오프셋 20, 헤더의 크기 그대로, 뒤에 채움이 있어 비트코드가 입력보다 짧다.
        uint32_t headerLength = 0;
        std::memcpy(&headerLength, input.data() + 12, 4);
        VV_CHECK(result.bitcode.data == input.data() + kHeaderBytes);
        VV_CHECK_EQ(result.bitcode.size, size_t{headerLength});
        VV_CHECK(result.bitcode.size < input.size() - kHeaderBytes);
    }
}

VV_TEST(raw_bitcode_without_wrapper_is_accepted)
{
    const std::vector<uint8_t> input = vvair2spv::test::readFixture("add_arrays.source.bc");
    const WrapperResult wrapped = extractBitcode(input.data(), input.size());
    VV_CHECK(wrapped.ok);
    const std::vector<uint8_t> raw(wrapped.bitcode.data, wrapped.bitcode.data + wrapped.bitcode.size);
    const WrapperResult result = extractBitcode(raw.data(), raw.size());
    VV_CHECK(result.ok && result.bitcode.data == raw.data() && result.bitcode.size == raw.size());
}

VV_TEST(malformed_wrappers_are_rejected_with_reasons)
{
    struct Case {
        const char *what;
        std::vector<uint8_t> bytes;
        const char *reasonFragment;
    };
    std::vector<uint8_t> badMagic = makeWrapper(20, 8, 8, 0);
    put32(badMagic, 0, 0x12345678);
    std::vector<uint8_t> badVersion = makeWrapper(20, 8, 8, 0);
    put32(badVersion, 4, 1);
    std::vector<uint8_t> badBitcodeMagic = makeWrapper(20, 8, 8, 0);
    badBitcodeMagic[kHeaderBytes] = 0;
    std::vector<uint8_t> headerCut = makeWrapper(20, 8, 8, 0);
    headerCut.resize(12);
    const std::vector<Case> cases = {
        {"header cut", headerCut, "shorter than the wrapper header"},
        {"bad magic", badMagic, "bad magic"},
        {"version 1", badVersion, "version 1"},
        {"offset inside header", makeWrapper(16, 8, 8, 0), "outside the input"},
        {"offset past end", makeWrapper(1000, 8, 8, 0), "outside the input"},
        {"length past end", makeWrapper(20, 12, 8, 0), "runs past the input"},
        {"length 2^32-1", makeWrapper(20, 0xFFFFFFFF, 8, 0), "runs past the input"},
        {"length zero", makeWrapper(20, 0, 8, 0), "length is zero"},
        {"length not multiple of 4", makeWrapper(20, 6, 8, 0), "not a multiple of 4"},
        {"bitcode magic", badBitcodeMagic, "does not start with"},
    };
    for (const Case &c : cases) {
        const WrapperResult result = extractBitcode(c.bytes.data(), c.bytes.size());
        if (result.ok || result.error.find(c.reasonFragment) == std::string::npos) {
            vvair2spv::test::fail(__FILE__, __LINE__,
                                  std::string(c.what) + ": expected rejection with '" + c.reasonFragment + "', got " +
                                      (result.ok ? "ok" : "'" + result.error + "'"));
        }
    }
    VV_CHECK(!extractBitcode(nullptr, 8).ok);
    // 경계: 비트코드가 입력 끝에 딱 맞으면 받는다.
    const std::vector<uint8_t> exact = makeWrapper(20, 8, 8, 0);
    VV_CHECK(extractBitcode(exact.data(), exact.size()).ok);
}

// 잘린 입력: fixture의 모든 앞부분 길이(0 ~ 전체)를 넣어 본다. 비트코드가 끝나기 전에 잘리면 거절해야 한다.
VV_TEST(every_truncation_is_handled)
{
    long accepted = 0, rejected = 0;
    for (const std::string &name : vvair2spv::test::functionBitcodeFixtures()) {
        const std::vector<uint8_t> input = vvair2spv::test::readFixture(name);
        uint32_t length = 0;
        std::memcpy(&length, input.data() + 12, 4);
        for (size_t cut = 0; cut <= input.size(); ++cut) {
            const std::vector<uint8_t> prefix(input.begin(), input.begin() + static_cast<long>(cut));
            const WrapperResult result = extractBitcode(prefix.data(), prefix.size());
            const bool complete = cut >= kHeaderBytes + length;
            if (result.ok != complete || (result.ok && !spanInside(result, prefix))) {
                vvair2spv::test::fail(__FILE__, __LINE__, name + " cut at " + std::to_string(cut));
                return;
            }
            (result.ok ? accepted : rejected)++;
        }
    }
    std::printf("  truncations: accepted %ld, rejected %ld\n", accepted, rejected);
}

// 무작위 입력: fixture의 바이트를 1~8개 바꾼 입력과 완전한 무작위 버퍼. 충돌하지 않고, 받은 경우 구간이 입력 안에 있어야 한다.
// 충돌·범위 밖 읽기는 AddressSanitizer가 잡는다(build.sh).
VV_TEST(random_inputs_do_not_crash)
{
    Random random{kSeed};
    long accepted = 0, rejected = 0;
    const auto start = std::chrono::steady_clock::now();
    for (const std::string &name : vvair2spv::test::functionBitcodeFixtures()) {
        const std::vector<uint8_t> original = vvair2spv::test::readFixture(name);
        for (int i = 0; i < kMutationsPerFixture; ++i) {
            std::vector<uint8_t> input = original;
            const uint32_t flips = 1 + random.next() % 8;
            for (uint32_t f = 0; f < flips; ++f) {
                // 머리 쪽을 더 자주 바꾼다(검사하는 필드가 있는 곳).
                const size_t at = (random.next() % 2 == 0) ? random.next() % kHeaderBytes : random.next() % input.size();
                input[at] = static_cast<uint8_t>(random.next());
            }
            const WrapperResult result = extractBitcode(input.data(), input.size());
            if (result.ok && !spanInside(result, input)) {
                vvair2spv::test::fail(__FILE__, __LINE__, "span outside input after mutation");
                return;
            }
            (result.ok ? accepted : rejected)++;
        }
    }
    for (int i = 0; i < kRandomBuffers; ++i) {
        std::vector<uint8_t> input(1 + random.next() % kMaxRandomBufferBytes);
        for (uint8_t &byte : input) {
            byte = static_cast<uint8_t>(random.next());
        }
        if (i % 2 == 0 && input.size() >= 4) {
            put32(input, 0, 0x0B17C0DE);  // 절반은 래퍼 매직으로 시작해 더 깊은 검사까지 가게 한다
        }
        const WrapperResult result = extractBitcode(input.data(), input.size());
        if (result.ok && !spanInside(result, input)) {
            vvair2spv::test::fail(__FILE__, __LINE__, "span outside input for random buffer");
            return;
        }
        (result.ok ? accepted : rejected)++;
    }
    const double seconds =
        std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
    std::printf("  random inputs: %ld (accepted %ld, rejected %ld) in %.2f s\n", accepted + rejected, accepted, rejected,
                seconds);
}
