// AIR 비트코드 래퍼 검증 (P12, WI-12.002, NFR-019).
//
// Metal 함수 객체의 -bitcodeData(MA-36)와 .air 파일은 LLVM의 공개 "Bitcode Wrapper Format"을 따른다
// (LLVM 문서 BitCodeFormat.html, "Bitcode Wrapper Format"): 리틀 엔디언 32비트 5개
//   [0] magic 0x0B17C0DE  [1] version 0  [2] 비트코드 오프셋  [3] 비트코드 크기  [4] CPU 형식
// 그 뒤 [오프셋, 오프셋+크기) 구간이 비트코드이고, 비트코드는 'B' 'C' 0xC0DE로 시작한다(같은 문서 "Magic Numbers").
// 관찰: Apple의 래퍼는 오프셋 20, CPU 형식 0xFFFFFFFF이고, 비트코드 뒤에 8바이트 채움이 있다(WI-12.002 fixture).
#pragma once

#include <cstddef>
#include <cstdint>
#include <string>

namespace vvair2spv::air {

struct BitcodeSpan {
    const uint8_t *data = nullptr;
    size_t size = 0;
};

struct WrapperResult {
    bool ok = false;
    BitcodeSpan bitcode;  // ok일 때 입력 안의 비트코드 구간
    std::string error;    // 실패 원인(영어)
};

// 입력 전체를 검증하고 비트코드 구간을 돌려준다. 래퍼 없이 비트코드만 온 경우('BC' 0xC0DE로 시작)도 받는다.
// 입력 밖을 읽지 않는다. 모든 길이·오프셋을 덧셈 넘침 없이 검사한다.
WrapperResult extractBitcode(const uint8_t *data, size_t size);

}  // namespace vvair2spv::air
