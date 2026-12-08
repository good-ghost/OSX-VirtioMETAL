/* libvvair2spv: Metal AIR 비트코드를 Vulkan SPIR-V 셰이더로 바꾼다. compute(P12), 정점·조각(WI-15.004), METAL-DESIGN §5.
 *
 * C API다. 번들(Objective-C)이 부르기 쉽게 하고, C++ 예외가 경계를 넘지 않게 한다.
 * 결과는 vvair2spv_result_free로 해제한다. 스레드 안전: 서로 다른 호출은 상태를 공유하지 않는다. */
#ifndef VVAIR2SPV_H
#define VVAIR2SPV_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef enum vvair2spv_status {
    VVAIR2SPV_OK = 0,
    VVAIR2SPV_INVALID_ARGUMENT = 1, /* NULL 포인터, 크기 0 등 호출 오류 */
    VVAIR2SPV_INVALID_INPUT = 2,    /* 비트코드 래퍼·모듈이 형식에 맞지 않음 (NFR-019) */
    VVAIR2SPV_UNSUPPORTED = 3,      /* 지원 범위 밖의 명령·내장 함수 (REQ-101) */
    VVAIR2SPV_NOT_IMPLEMENTED = 4,  /* 아직 구현하지 않은 단계 (개발 중에만) */
    VVAIR2SPV_INTERNAL = 5,         /* 변환기 내부 오류 (메모리 부족 포함) */
} vvair2spv_status;

typedef enum vvair2spv_stage {
    VVAIR2SPV_STAGE_KERNEL = 0,
    VVAIR2SPV_STAGE_VERTEX = 1,
    VVAIR2SPV_STAGE_FRAGMENT = 2,
} vvair2spv_stage;

/* descriptor binding 종류(WI-15.005, METAL-DESIGN §5.6). binding 번호: 버퍼 n은 n, 텍스처 n은 32+n, 샘플러 n은 160+n,
 * 셰이더 안의 constexpr sampler k는 176+k. set은 단계별(compute·정점 0, 조각 1)이다. */
typedef enum vvair2spv_binding_kind {
    VVAIR2SPV_BINDING_BUFFER = 0,           /* storage buffer */
    VVAIR2SPV_BINDING_SAMPLED_IMAGE = 1,    /* sample·read 텍스처 */
    VVAIR2SPV_BINDING_STORAGE_IMAGE = 2,    /* write·read_write 텍스처(형식 없는 storage image) */
    VVAIR2SPV_BINDING_SAMPLER = 3,          /* 샘플러 인자 */
    VVAIR2SPV_BINDING_CONSTANT_SAMPLER = 4, /* constexpr sampler: sampler_state를 풀어 만든 샘플러를 묶음 */
} vvair2spv_binding_kind;

typedef struct vvair2spv_binding {
    uint32_t binding;
    vvair2spv_binding_kind kind;
    uint32_t index;           /* [[buffer/texture/sampler(n)]]의 n, constexpr sampler는 셰이더 안 순번 */
    uint32_t dimension;       /* 이미지: 1·2·3, 큐브 4 */
    uint32_t arrayed;         /* 이미지: 배열이면 1 */
    uint64_t sampler_state[2]; /* CONSTANT_SAMPLER: vvair2spv_decode_constant_sampler로 푼다 */
} vvair2spv_binding;

/* constexpr sampler 값을 푼 것. 값은 Metal API 열거(MTLSamplerMinMagFilter, MTLSamplerMipFilter,
 * MTLSamplerAddressMode, MTLSamplerBorderColor, MTLCompareFunction)와 같은 번호다. */
typedef struct vvair2spv_sampler_desc {
    uint32_t min_filter;
    uint32_t mag_filter;
    uint32_t mip_filter;
    uint32_t address[3]; /* s, t, r */
    int normalized_coordinates;
    uint32_t max_anisotropy;
    int compare_enabled;
    uint32_t compare_function;
    float lod_min_clamp;
    float lod_max_clamp;
    uint32_t border_color;
} vvair2spv_sampler_desc;

typedef struct vvair2spv_result {
    uint32_t *words;   /* 성공하면 SPIR-V 워드 배열, 실패하면 NULL */
    size_t word_count; /* words의 워드 수 */
    char *error;       /* 실패하면 원인 문자열(사람이 읽는 영어), 성공하면 NULL */
    /* 성공하면 커널이 선언한 [[buffer(n)]]·[[threadgroup(n)]] 번호(비트 n, n < 31), 실패하면 0 (WI-11.007).
     * 버퍼 n은 descriptor set 0 binding n의 storage buffer, threadgroup n의 길이는 SpecId 100+n(32비트 워드 수)이다
     * (METAL-DESIGN §5.3). */
    uint32_t buffer_mask;
    uint32_t threadgroup_mask;
    /* 아래는 vvair2spv_convert_function의 결과(WI-15.004, METAL-DESIGN §5.5). vvair2spv_convert는 커널만 받으므로
     * stage는 KERNEL이고 나머지는 비어 있다. */
    vvair2spv_stage stage;
    /* 정점: 사용자 출력의 varying 이름(Location 순서). 조각: 입력 Location에 쓴 이름 목록. 조각 함수를 변환할 때
     * vvair2spv_options로 넘겨 Location을 맞춘다. */
    char **varyings;
    size_t varying_count;
    uint32_t vertex_input_mask;  /* 정점: [[attribute(n)]] 번호(비트 n), Location n의 Input */
    uint32_t render_target_mask; /* 조각: [[color(n)]] 번호(비트 n), Location n의 Output */
    /* 버퍼·텍스처·샘플러 binding(WI-15.005). buffer_mask와 같은 버퍼도 들어 있다. */
    vvair2spv_binding *bindings;
    size_t binding_count;
} vvair2spv_result;

/* 조각 함수를 정점 함수와 이을 때 준다. link_varyings가 0이 아니면 조각 입력의 Location은 varyings 목록의 번호이고,
 * 목록에 없는 (쓰는) 조각 입력은 VVAIR2SPV_UNSUPPORTED다. 0이면 조각 입력 순서대로 Location 0, 1, 2…를 준다. */
typedef struct vvair2spv_options {
    int link_varyings;
    const char *const *varyings;
    size_t varying_count;
} vvair2spv_options;

/* bitcode: 함수 객체의 -bitcodeData가 주는 AIR 비트코드 래퍼(MA-36). function_name: 변환할 커널 함수 이름.
 * out은 항상 초기화된다(실패해도 vvair2spv_result_free를 불러도 된다). */
vvair2spv_status vvair2spv_convert(const void *bitcode, size_t size, const char *function_name, vvair2spv_result *out);

/* 커널·정점·조각 함수 function_name을 바꾼다(WI-15.004). options는 NULL이어도 된다. 버퍼는 단계별 descriptor set
 * (compute·정점 0, 조각 1)의 binding n이다(METAL-DESIGN §5.5). */
vvair2spv_status vvair2spv_convert_function(const void *bitcode, size_t size, const char *function_name,
                                            const vvair2spv_options *options, vvair2spv_result *out);

/* constexpr sampler 값(vvair2spv_binding.sampler_state)을 푼다. 관찰하지 않은 비트·값이 있으면 VVAIR2SPV_UNSUPPORTED
 * (METAL-ANALYSIS MA-62). */
vvair2spv_status vvair2spv_decode_constant_sampler(const uint64_t state[2], vvair2spv_sampler_desc *out);

/* out이 가진 메모리를 해제하고 비운다. NULL이나 이미 비운 결과도 받는다. */
void vvair2spv_result_free(vvair2spv_result *out);

/* 라이브러리 버전 문자열(예: "0.1.0"). */
const char *vvair2spv_version(void);

#ifdef __cplusplus
}
#endif

#endif /* VVAIR2SPV_H */
