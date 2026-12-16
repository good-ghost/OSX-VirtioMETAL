// 테셀레이션 통과 셰이더 생성(WI-32.006, METAL-DESIGN §5.12).
// Metal의 테셀레이션 뒤 정점 함수(TES로 변환) 앞에 둘 정점 셰이더와 제어 셰이더를 파이프라인마다 만든다.
#pragma once

#include <cstdint>
#include <string>
#include <vector>

namespace vvair2spv::spv {

enum class TessScalar : uint32_t { Float = 0, Int = 1, Uint = 2 };

// stage_in 속성 하나. 제어점 속성은 정점 입력(Location n)으로 읽고, 패치 속성은 제어 셰이더가 버퍼(set 0 binding = 버퍼 번호)에서
// 패치 번호 × stride + offset의 32비트 값 components개를 읽는다.
struct TessAttribute {
    uint32_t location = 0;
    TessScalar scalar = TessScalar::Float;
    bool perPatch = false;
    uint32_t components = 4;
    uint32_t bufferIndex = 0;
    uint32_t offset = 0;
    uint32_t stride = 0;
};

struct TessShaderSet {
    bool ok = false;
    std::string error;
    std::vector<uint32_t> vertex;
    std::vector<uint32_t> control;
};

// verticesPerPatch: Vulkan 패치의 정점 수(stage_in 제어점이 없으면 1, 있으면 함수의 제어점 수).
TessShaderSet buildTessellationShaders(uint32_t verticesPerPatch, const std::vector<TessAttribute> &attributes);

}  // namespace vvair2spv::spv
