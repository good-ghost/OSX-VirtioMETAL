// 변환기 전체 무작위 입력 시험 (P12, WI-12.007, NFR-019).
// fixture 32개(기준 커널 8 + 지원 밖 6 + 정점·조각 7(WI-15.004) + 텍스처·수학 11(WI-15.005))의 비트코드 영역을 무작위로 바꾸거나 잘라 C API로 끝까지 넣는다.
// 입력마다 fork한 자식 프로세스에서 변환하고, 부모가 자식의 끝(정상 종료와 상태 코드, 또는 시그널·ASan 오류)을 센다.
// 충돌 위치는 두 가지로 나눈다(NFR-019 v2.9, 사용자 결정 "범위 조정과 기록"):
//   - LLVM 비트코드 파싱·검증 중: LLVM 리더는 망가진 입력에 견고하지 않다(2026-12-04 측정 약 1.5%). 호출 프로세스 안에
//     한정되므로 비율만 기록한다.
//   - 파싱 뒤 우리 단계(내부 표현 옮기기, 구조화, 생성): 0이어야 한다. 하나라도 있으면 실패다.
// 자식은 파싱과 LLVM 검증이 끝나면 표시 바이트를 보낸다(air::testing::afterLlvmParse). 변환에 성공한 결과는 파이프로 받아 .spv로 남기고
// build.sh가 spirv-val로 검증한다(잘못된 SPIR-V를 내지 않는다, REQ-101 v2.9).
// 횟수는 환경 변수 VV_FUZZ_ITERATIONS(fixture마다, 기본 300)로 바꾼다. 결과(시간·횟수·상태별 수)를 출력한다.
#include "Test.hpp"

#include "air/AirReader.hpp"
#include "vvair2spv/vvair2spv.h"

#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <set>
#include <string>
#include <vector>

#include <sys/wait.h>
#include <unistd.h>

namespace {

constexpr long kDefaultIterations = 300;
constexpr size_t kHeaderBytes = 20;
// 성공한 결과 가운데 spirv-val로 검증할 서로 다른 모듈의 최대 수(검증 시간을 제한)
constexpr size_t kMaxValidatedOutputs = 200;
constexpr uint64_t kSeed = 20261205;
constexpr long kMaxCrashesShown = 5;

// 자식 프로세스에서 파싱이 끝났음을 부모에게 알리는 파이프(자식 안에서만 씀)
int gParsedPipe = -1;

void markParsed()
{
    const char mark = 'P';
    if (gParsedPipe >= 0 && ::write(gParsedPipe, &mark, 1) != 1) {
        _exit(96);
    }
}

struct Random {
    uint64_t state;
    uint32_t next()
    {
        state = state * 6364136223846793005ull + 1442695040888963407ull;
        return static_cast<uint32_t>(state >> 33);
    }
};

std::vector<std::string> allFixtures()
{
    std::vector<std::string> names = vvair2spv::test::functionBitcodeFixtures();
    for (const char *kernel : {"uses_texture", "uses_atomic", "uses_math", "uses_half", "uses_char", "uses_simd"}) {
        names.push_back(std::string("unsupported.") + kernel + ".bc");
    }
    for (const char *function : {"solid_vertex", "solid_fragment", "buffer_vertex", "color_fragment", "flat_fragment",
                                 "attribute_vertex", "builtin_fragment"}) {
        names.push_back(std::string("render.") + function + ".bc");
    }
    for (const char *function : {"quad_vertex", "sample_fragment", "constant_sampler_fragment", "half_fragment", "read_fragment",
                                 "array_fragment", "math1_fragment", "derivative_fragment", "discard_fragment_test", "bool_fragment",
                                 "texture_kernel"}) {
        names.push_back(std::string("texture.") + function + ".bc");
    }
    return names;
}

std::string kernelOf(const std::string &fixture)
{
    const std::string base = fixture.rfind("unsupported.", 0) == 0 ? fixture.substr(12)
                             : fixture.rfind("render.", 0) == 0    ? fixture.substr(7)
                             : fixture.rfind("texture.", 0) == 0   ? fixture.substr(8)
                                                                   : fixture;
    return base.substr(0, base.find('.'));
}

void put32(std::vector<uint8_t> &bytes, size_t at, uint32_t value)
{
    for (int i = 0; i < 4; ++i) {
        bytes[at + i] = static_cast<uint8_t>(value >> (8 * i));
    }
}

}  // namespace

VV_TEST(random_bitcode_through_the_whole_converter)
{
    const char *env = std::getenv("VV_FUZZ_ITERATIONS");
    const long iterations = env != nullptr ? std::strtol(env, nullptr, 10) : kDefaultIterations;
    Random random{kSeed};
    std::map<int, long> statuses;
    std::set<std::vector<uint32_t>> outputs;
    long total = 0;
    long crashesShown = 0;
    long llvmCrashes = 0;
    long oursCrashes = 0;
    const auto start = std::chrono::steady_clock::now();
    for (const std::string &fixture : allFixtures()) {
        const std::vector<uint8_t> original = vvair2spv::test::readFixture(fixture);
        if (original.size() <= kHeaderBytes) {
            continue;
        }
        uint32_t bitcodeLength = 0;
        std::memcpy(&bitcodeLength, original.data() + 12, 4);
        const std::string kernel = kernelOf(fixture);
        const bool graphics = fixture.rfind("render.", 0) == 0 || fixture.rfind("texture.", 0) == 0;
        for (long i = 0; i < iterations; ++i) {
            std::vector<uint8_t> input = original;
            const uint32_t mode = random.next() % 4;
            if (mode == 0) {
                // 비트코드 앞부분만 남기고 래퍼 길이를 맞춘다(4바이트 단위)
                const uint32_t keep = 4 + (random.next() % (bitcodeLength / 4)) * 4;
                input.resize(kHeaderBytes + keep);
                put32(input, 12, keep);
            } else {
                // 비트코드 영역의 바이트 1~16개를 바꾼다(magic 4바이트는 남겨 LLVM까지 들어가게 함)
                const uint32_t flips = 1 + random.next() % 16;
                for (uint32_t f = 0; f < flips; ++f) {
                    const size_t at = kHeaderBytes + 4 + random.next() % (bitcodeLength - 4);
                    input[at] = mode == 1 ? static_cast<uint8_t>(random.next()) : static_cast<uint8_t>(input[at] ^ (1u << (random.next() % 8)));
                }
            }
            int pipe[2];
            int parsedPipe[2];
            if (::pipe(pipe) != 0 || ::pipe(parsedPipe) != 0) {
                vvair2spv::test::fail(__FILE__, __LINE__, "pipe failed");
                return;
            }
            const pid_t child = fork();
            if (child == 0) {
                // 자식: 변환하고 결과를 파이프로 보낸 뒤 상태 코드로 끝난다(오류 원인이 없으면 99).
                ::close(pipe[0]);
                ::close(parsedPipe[0]);
                gParsedPipe = parsedPipe[1];
                vvair2spv::air::testing::afterLlvmParse = markParsed;
                vvair2spv_result result;
                const vvair2spv_status status =
                    graphics ? vvair2spv_convert_function(input.data(), input.size(), kernel.c_str(), nullptr, &result)
                             : vvair2spv_convert(input.data(), input.size(), kernel.c_str(), &result);
                if (status == VVAIR2SPV_OK && result.words != nullptr) {
                    const ssize_t bytes = static_cast<ssize_t>(result.word_count * sizeof(uint32_t));
                    if (::write(pipe[1], result.words, static_cast<size_t>(bytes)) != bytes) {
                        _exit(98);
                    }
                }
                const bool reasonMissing = status != VVAIR2SPV_OK && result.error == nullptr;
                vvair2spv_result_free(&result);
                ::close(pipe[1]);
                _exit(reasonMissing ? 99 : static_cast<int>(status));
            }
            ::close(pipe[1]);
            ::close(parsedPipe[1]);
            std::vector<uint32_t> words;
            uint32_t word = 0;
            while (::read(pipe[0], &word, sizeof word) == static_cast<ssize_t>(sizeof word)) {
                words.push_back(word);
            }
            ::close(pipe[0]);
            char mark = 0;
            const bool parsed = ::read(parsedPipe[0], &mark, 1) == 1;
            ::close(parsedPipe[0]);
            int wait = 0;
            waitpid(child, &wait, 0);
            ++total;
            // 시그널(SEGV·abort) 또는 ASan이 찾은 오류(build.sh가 ASAN_OPTIONS=exitcode=97로 상태 코드와 나눔)
            if (WIFSIGNALED(wait) || (WIFEXITED(wait) && WEXITSTATUS(wait) >= 90)) {
                (parsed ? oursCrashes : llvmCrashes)++;
                if (parsed && crashesShown++ < kMaxCrashesShown) {
                    std::printf("    crash after LLVM parse: %s iteration %ld (%s %d)\n", fixture.c_str(), i,
                                WIFSIGNALED(wait) ? "signal" : "exit", WIFSIGNALED(wait) ? WTERMSIG(wait) : WEXITSTATUS(wait));
                }
                continue;
            }
            const int status = WEXITSTATUS(wait);
            statuses[status]++;
            if (status == VVAIR2SPV_OK) {
                if (words.size() < 5) {
                    vvair2spv::test::fail(__FILE__, __LINE__, fixture + ": OK without words");
                } else if (outputs.size() < kMaxValidatedOutputs) {
                    outputs.insert(words);
                }
            }
        }
    }
    const double seconds = std::chrono::duration<double>(std::chrono::steady_clock::now() - start).count();
    size_t written = 0;
    for (const std::vector<uint32_t> &words : outputs) {
        vvair2spv::test::writeSpirv("fuzz_" + std::to_string(written++), words);
    }
    std::printf("  whole-converter random inputs: %ld in %.1f s (seed %llu, %ld per fixture)\n", total, seconds,
                static_cast<unsigned long long>(kSeed), iterations);
    for (const auto &[status, count] : statuses) {
        std::printf("    status %d: %ld\n", status, count);
    }
    std::printf("    crashes inside LLVM bitcode parsing: %ld (%.2f%%, recorded, NFR-019 v2.9)\n", llvmCrashes,
                total > 0 ? 100.0 * static_cast<double>(llvmCrashes) / static_cast<double>(total) : 0.0);
    std::printf("    crashes after parsing (our code): %ld\n", oursCrashes);
    if (oursCrashes > 0) {
        vvair2spv::test::fail(__FILE__, __LINE__, std::to_string(oursCrashes) + " random inputs crashed after LLVM parsing");
    }
    std::printf("    distinct successful outputs written for spirv-val: %zu\n", written);
}
