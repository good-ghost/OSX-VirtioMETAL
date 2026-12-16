// 내부 표현 → SPIR-V 모듈: compute(P12, WI-12.004~), 정점·조각(WI-15.004, METAL-DESIGN §5.5).
//
// 범위: 형식, 상수, 함수 하나(진입점 main), 정수·실수 산술, 비교, 선택, 변환, 벡터 원소(WI-12.004),
// 구조화 제어 흐름과 phi(WI-12.005, spirv/Structurizer).
// 아직 다루지 않는 것은 이름과 담당 WI를 담은 NotImplemented로 끝낸다:
//   커널 인자(버퍼·내장 변수)·load·store·getelementptr·call → WI-12.006.
// 지원 범위 밖(예: 비정상 비트 폭 정수)은 Unsupported로 끝낸다(REQ-101).
#pragma once

#include "ir/Ir.hpp"

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace vvair2spv::spv {

enum class GenerateStatus { Ok, Unsupported, NotImplemented };

// 번들이 descriptor set layout을 만들 때 쓰는 binding 하나(METAL-DESIGN §5.6). set은 단계별(compute·정점 0, 조각 1)이다.
enum class BindingKind { Buffer, SampledImage, StorageImage, Sampler, ConstantSampler };

struct Binding {
    uint32_t binding = 0;
    BindingKind kind = BindingKind::Buffer;
    uint32_t index = 0;          // [[buffer(n)]]·[[texture(n)]]·[[sampler(n)]]의 n, ConstantSampler는 셰이더 안의 순번
    uint32_t dimension = 0;      // 이미지: 1·2·3, 큐브는 4
    bool arrayed = false;        // 이미지
    bool multisampled = false;   // 이미지: 다중 표본(WI-30.007)
    bool requiresNormalizedCoordinates = false;  // Sampler: 정규 좌표로 보고 계산했다(상수가 아닌 텍셀 오프셋, WI-29.010b)
    uint64_t samplerState[2] = {0, 0};  // ConstantSampler: AIR의 상수 샘플러 값(decodeConstantSampler로 푼다)
};

// 텍스처·샘플러 binding 배치(METAL-DESIGN §5.6): 버퍼 n은 n, 텍스처 n은 32+n, 샘플러 n은 160+n, 상수 샘플러 k는 176+k
constexpr uint32_t kTextureBindingBase = 32;
constexpr uint32_t kMaxTextures = 128;
constexpr uint32_t kSamplerBindingBase = kTextureBindingBase + kMaxTextures;
constexpr uint32_t kMaxSamplers = 16;
constexpr uint32_t kConstantSamplerBindingBase = kSamplerBindingBase + kMaxSamplers;
constexpr uint32_t kMaxConstantSamplers = 16;
// macOS 13·14 컴파일러의 constexpr sampler(i64 하나)에서 켜져 있는 맨 위 비트. 15·26의 [2 x i64]에는 없다(WI-28.009, MA-124).
constexpr uint64_t kLegacySamplerStateFlag = uint64_t{1} << 63;

struct GenerateResult {
    GenerateStatus status = GenerateStatus::Unsupported;
    std::vector<uint32_t> words;
    std::string error;  // 실패 원인(영어). 명령·형식 이름을 담는다
    // 커널이 선언한 [[buffer(n)]]·[[threadgroup(n)]] 번호(비트 n). 번들이 descriptor set layout과 spec 상수를 만들 때 쓴다
    // (WI-11.007, METAL-DESIGN §5.3). 번호는 kMaxArgumentSlots 미만이다.
    uint32_t bufferMask = 0;
    uint32_t threadgroupMask = 0;
    uint32_t optionalBufferMask = 0;  // bufferMask 가운데 다른 메모리와 실행 중에 골라 쓰는 것(WI-29.010b)
    ir::Stage stage = ir::Stage::Kernel;
    // 정점: 사용자 출력의 varying 이름(Location 순서). 조각: 입력 Location에 쓴 이름 목록(링크한 목록 또는 입력 순서).
    std::vector<std::string> varyings;
    uint32_t vertexInputMask = 0;   // 정점: [[attribute(n)]] 번호(비트 n). TES는 stage_in 제어점 속성
    uint32_t patchInputMask = 0;    // TES: 패치마다 하나인 stage_in 속성 번호(WI-32.006)
    uint32_t renderTargetMask = 0;  // 조각: [[color(n)]] 번호(비트 n)
    std::vector<Binding> bindings;  // 버퍼·텍스처·샘플러(binding 순)
    bool usesResourceHeap = false;     // set 2의 텍스처·샘플러 배열을 쓴다(argument buffer, WI-30.009)
    bool usesBufferAddresses = false;  // argument buffer의 버퍼 주소를 쓴다
    bool usesGridConstants = false;  // 커널이 kGridConstantsBytes의 push constant를 읽는다(WI-29.010)
};

struct GenerateOptions {
    // 조각 함수를 정점 함수와 이을 때 정점 결과의 varyings. 조각 입력의 Location은 이 목록의 번호다.
    // 없으면 조각 입력 순서대로 Location 0, 1, 2…를 준다(단독 변환).
    std::optional<std::vector<std::string>> varyings;
    // 테셀레이션 뒤 정점 함수(WI-32.006): 파이프라인 서술자의 분할 방식(MTLTessellationPartitionMode)과 출력 감는 방향(MTLWinding).
    uint32_t tessellationPartition = 0;
    uint32_t tessellationWinding = 0;
};

// 테셀레이션 뒤 정점 함수(TES)가 받는 패치 값(WI-32.006). 번들이 만드는 TCS가 Location 0, Patch로 uvec2(패치 번호, 인스턴스 번호)를 낸다.
constexpr uint32_t kTessPatchIdsLocation = 0;
// stage_in 속성 n(제어점·패치)은 uvec4로 담겨 Location n+1로 온다. 제어점 수의 상한(Vulkan maxTessellationPatchSize의 최소 보장값).
constexpr uint32_t kMaxPatchControlPoints = 32;

// 나누어떨어지지 않는 격자(WI-29.010, METAL-DESIGN §5.3). 번들은 격자를 threadgroup 크기가 다른 조각들로 나눠 실행하므로, 조각의
// 크기(SpecId 0~2)와 별도로 dispatch가 정한 크기를 SpecId 3~5로 준다. 0(기본값)이면 조각의 크기와 같다.
// push constant: offset 0 uvec3 threads_per_grid, offset 16 uvec3 threadgroups_per_grid. 0이면 NumWorkgroups에서 구한다.
constexpr uint32_t kNominalSizeSpecIdX = 3;
constexpr uint32_t kGridConstantsBytes = 32;

// [[buffer(n)]]·[[threadgroup(n)]] 번호의 상한(Metal의 compute 버퍼 인자 31개). 넘으면 UNSUPPORTED.
constexpr uint32_t kMaxArgumentSlots = 31;

GenerateResult generate(const ir::Module &module, const GenerateOptions &options = {});

// IEEE 754 binary64 값을 binary16 비트로 바꾼다(가장 가까운 짝수로 반올림). 실수 상수 기록과 시험에 쓴다.
uint16_t toHalfBits(double value);

}  // namespace vvair2spv::spv
