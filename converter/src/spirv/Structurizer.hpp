// LLVM 제어 흐름 → SPIR-V 구조화 제어 흐름 (P12 WI-12.005, 재작성·switch WI-16.002).
//
// SPIR-V(Shader)는 구조화 제어 흐름만 받는다(사양 §2.11 Structured Control Flow): 조건 분기·switch 머리 블록은 OpSelectionMerge,
// 반복문 머리 블록은 OpLoopMerge를 가지고, 한 블록은 한 구문의 합류(merge) 블록만 될 수 있으며, 뒤로 가는 간선은
// continue 블록에서 머리 블록으로만 간다. LLVM은 이 제약이 없으므로 함수를 고쳐 쓴다:
//   0) 정규화(cfg::normalize): 반환을 하나로, 반복문 출구를 하나로 모은다(CfgRewrite.hpp).
//   1) 반복문: latch가 여럿이면 continue 블록 하나로 모은다. 출구 앞에 전용 합류 블록을 넣는다. 머리 블록은
//      phi와 OpLoopMerge만 남기고 나머지 명령을 몸체 블록으로 옮긴다.
//   2) 조건 분기·switch: 합류 블록은 직후 지배자(post-dominator)다. 이미 다른 구문이 쓰는 블록이면 전달 블록을 끼워 넣고
//      phi를 옮긴다. 바깥 구문부터 처리한다.
//   3) 2)에서 구문 밖 가운데로 들어가는 간선(짧은 회로 등)이 나오면 그 꼬리를 복제하고, 반복문 밖으로 나가는 조건문
//      (갈래 안의 break)이 나오면 break를 모은 뒤 처음부터 다시 한다(재작성 한도 안에서).
// 비가역 흐름, 모든 갈래가 unreachable인 조건문, 한도를 넘는 복제는 이름을 담은 오류로 끝난다(REQ-101).
#pragma once

#include "ir/Ir.hpp"

#include <cstdint>
#include <string>
#include <vector>

namespace vvair2spv::spv {

enum class MergeKind { None, Selection, Loop };

struct BlockStructure {
    MergeKind kind = MergeKind::None;
    uint32_t mergeBlock = 0;     // Selection·Loop의 합류 블록
    uint32_t continueBlock = 0;  // Loop의 continue 블록
};

struct StructureResult {
    bool ok = false;
    std::string error;
    std::vector<BlockStructure> blocks;  // 고친 함수의 블록마다
    std::vector<uint32_t> order;         // 내보낼 블록 순서(역후위 순서: 지배자가 먼저)
};

// module.kernel을 고쳐 쓰고(블록·명령을 더함) 구조 정보를 돌려준다. 실패하면 module은 일부 바뀐 채일 수 있다.
StructureResult structurize(ir::Module &module);

}  // namespace vvair2spv::spv
