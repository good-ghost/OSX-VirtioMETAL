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
    uint32_t dimension;       /* 이미지: 1·2·3, 큐브 4, texture_buffer 5(texel buffer, WI-30.006) */
    uint32_t arrayed;         /* 이미지: 배열이면 1 */
    uint32_t multisampled;    /* 이미지: 다중 표본이면 1(WI-30.007) */
    uint64_t sampler_state[2]; /* CONSTANT_SAMPLER: vvair2spv_decode_constant_sampler로 푼다 */
    /* SAMPLER: 0이 아니면 정규 좌표 샘플러로 보고 변환했다(상수가 아닌 텍셀 오프셋). 픽셀 좌표 샘플러를 묶으면 결과가 틀리므로
     * 부르는 쪽이 거절해야 한다(WI-29.010b). */
    int requires_normalized_coordinates;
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

/* 인자 정보(reflection, WI-29.010). 값은 Metal API 열거와 같은 번호다. */
typedef enum vvair2spv_argument_kind {
    VVAIR2SPV_ARGUMENT_BUFFER = 0,      /* MTLBindingTypeBuffer */
    VVAIR2SPV_ARGUMENT_THREADGROUP = 1, /* MTLBindingTypeThreadgroupMemory */
    VVAIR2SPV_ARGUMENT_TEXTURE = 2,     /* MTLBindingTypeTexture */
    VVAIR2SPV_ARGUMENT_SAMPLER = 3,     /* MTLBindingTypeSampler */
} vvair2spv_argument_kind;

/* argument buffer의 자리 종류(WI-30.009). BUFFER·TEXTURE·SAMPLER는 8바이트, CONSTANT는 값 그대로다. */
typedef enum vvair2spv_indirect_kind {
    VVAIR2SPV_INDIRECT_NONE = 0,
    VVAIR2SPV_INDIRECT_BUFFER = 1,
    VVAIR2SPV_INDIRECT_TEXTURE = 2,
    VVAIR2SPV_INDIRECT_SAMPLER = 3,
    VVAIR2SPV_INDIRECT_CONSTANT = 4,
    VVAIR2SPV_INDIRECT_STRUCT = 5, /* 안쪽 필드가 자리를 가진다. index는 안쪽 번호의 시작 */
    VVAIR2SPV_INDIRECT_OTHER = 6,  /* 간접 명령 버퍼·함수 테이블 등 지원하지 않는 것 */
} vvair2spv_indirect_kind;

/* 버퍼가 가리키는 구조체의 필드. 중첩 구조체의 필드는 바깥 필드 바로 뒤에 이어진다. */
typedef struct vvair2spv_struct_member {
    char *name;
    char *type_name;       /* MSL 형식 이름: "float4", "packed_float3", 구조체 이름 등 */
    uint32_t offset;       /* 바깥 구조체의 시작부터 바이트 */
    uint32_t size;         /* 배열이면 원소 하나의 간격 */
    uint32_t array_length; /* 0이면 배열이 아님 */
    uint32_t parent;       /* 바깥 필드의 (번호 + 1), 맨 위면 0 */
    int is_struct;
    vvair2spv_indirect_kind indirect_kind;
    uint32_t indirect_index; /* [[id(n)]]의 n. 안쪽 필드는 바깥 필드의 index에 더한다 */
    uint32_t indirect_count;
} vvair2spv_struct_member;

typedef struct vvair2spv_argument {
    vvair2spv_argument_kind kind;
    uint32_t index;   /* [[buffer/threadgroup/texture/sampler(n)]]의 n */
    char *name;
    char *type_name;  /* 버퍼: 가리키는 형식, 텍스처: "texture2d<float, sample>" 등 */
    uint32_t size;    /* 버퍼·threadgroup: 가리키는 형식의 크기 */
    uint32_t align;
    uint32_t access;  /* MTLBindingAccess: 0 읽기, 1 읽고 쓰기, 2 쓰기 */
    int used;         /* 함수가 실제로 쓰는지 */
    vvair2spv_struct_member *members;
    size_t member_count;
    int argument_buffer; /* 0이 아니면 argument buffer(air.indirect_buffer, WI-30.009) */
} vvair2spv_argument;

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
    /* 커널: 0이 아니면 push constant 32바이트(offset 0 uvec3 threads_per_grid, 16 uvec3 threadgroups_per_grid, 모르면 0)를
     * 읽는다. dispatch가 정한 threadgroup 크기는 SpecId 3~5(기본 0 = SpecId 0~2와 같음)이다(WI-29.010, METAL-DESIGN §5.3). */
    int uses_grid_constants;
    /* argument buffer(WI-30.009, METAL-DESIGN §5.11). uses_resource_heap: descriptor set 2의 런타임 배열을 쓴다
     * (binding 0 표본 이미지, 1 저장 이미지, 2 샘플러, 3 uniform texel buffer, 4 storage texel buffer). 번호는 argument buffer의
     * 8바이트 자리 아래 32비트다. uses_buffer_addresses: 자리의 64비트 장치 주소로 버퍼를 읽고 쓴다. */
    int uses_resource_heap;
    int uses_buffer_addresses;
    /* buffer_mask 가운데 셰이더가 다른 메모리와 실행 중에 골라 쓰는 번호. 앱이 비워 둘 수 있으므로(MPSGraph 행렬 곱의 편향 등)
     * 부르는 쪽이 0으로 채운 버퍼를 대신 묶는다(WI-29.010b). */
    uint32_t optional_buffer_mask;
    /* 버퍼·threadgroup 메모리·텍스처·샘플러 인자의 이름과 형식(선언 순서, WI-29.010). */
    vvair2spv_argument *arguments;
    size_t argument_count;
    /* 테셀레이션 뒤 정점 함수(WI-32.006): 패치 종류(0 아님, 1 삼각형, 2 사각형 = MTLPatchType)와 제어점 수. 결과는 Vulkan
     * 테셀레이션 평가 셰이더(TES)이고, Location 0의 Patch 입력 uvec2(패치 번호, 인스턴스 번호)를 앞 단계가 채워야 한다. */
    uint32_t patch_type;
    uint32_t patch_control_points;
    /* 테셀레이션 뒤 정점 함수의 stage_in: vertex_input_mask는 제어점 속성, patch_input_mask는 패치마다 하나인 속성(비트 n =
     * [[attribute(n)]]). 앞 단계가 속성 n을 32비트 값 그대로 uvec4에 담아 Location n+1로 넘겨야 한다(제어점은 정점마다 배열,
     * 패치 속성은 Patch). */
    uint32_t patch_input_mask;
} vvair2spv_result;

/* 조각 함수를 정점 함수와 이을 때 준다. link_varyings가 0이 아니면 조각 입력의 Location은 varyings 목록의 번호이고,
 * 목록에 없는 (쓰는) 조각 입력은 VVAIR2SPV_UNSUPPORTED다. 0이면 조각 입력 순서대로 Location 0, 1, 2…를 준다. */
typedef struct vvair2spv_options {
    int link_varyings;
    const char *const *varyings;
    size_t varying_count;
    /* 파이프라인 서술자의 linkedFunctions(WI-29.010b): 셰이더가 이름으로 부르는 다른 함수의 AIR 비트코드. 인라인한다. */
    const struct vvair2spv_linked_function *linked_functions;
    size_t linked_function_count;
    /* 테셀레이션 뒤 정점 함수(WI-32.006)를 바꿀 때만 쓴다. 값은 Metal API 열거와 같은 번호다
     * (MTLTessellationPartitionMode, MTLWinding). 0은 Metal 기본값(pow2, clockwise)이다. */
    uint32_t tessellation_partition;
    uint32_t tessellation_winding;
} vvair2spv_options;

typedef struct vvair2spv_linked_function {
    const void *bitcode;
    size_t size;
    const char *name;
} vvair2spv_linked_function;

/* bitcode: 함수 객체의 -bitcodeData가 주는 AIR 비트코드 래퍼(MA-36). function_name: 변환할 커널 함수 이름.
 * out은 항상 초기화된다(실패해도 vvair2spv_result_free를 불러도 된다). */
vvair2spv_status vvair2spv_convert(const void *bitcode, size_t size, const char *function_name, vvair2spv_result *out);

/* 커널·정점·조각 함수 function_name을 바꾼다(WI-15.004). options는 NULL이어도 된다. 버퍼는 단계별 descriptor set
 * (compute·정점 0, 조각 1)의 binding n이다(METAL-DESIGN §5.5). */
vvair2spv_status vvair2spv_convert_function(const void *bitcode, size_t size, const char *function_name,
                                            const vvair2spv_options *options, vvair2spv_result *out);

/* 변환하지 않고 인자 정보(arguments)만 읽는다(argument encoder의 자리 배치, WI-30.010). 나머지 결과는 비어 있다. */
vvair2spv_status vvair2spv_describe_function(const void *bitcode, size_t size, const char *function_name, vvair2spv_result *out);

/* constexpr sampler 값(vvair2spv_binding.sampler_state)을 푼다. 관찰하지 않은 비트·값이 있으면 VVAIR2SPV_UNSUPPORTED
 * (METAL-ANALYSIS MA-62). */
vvair2spv_status vvair2spv_decode_constant_sampler(const uint64_t state[2], vvair2spv_sampler_desc *out);

/* 테셀레이션 통과 셰이더(WI-32.006, METAL-DESIGN §5.12). 테셀레이션 뒤 정점 함수(TES) 앞에 둘 정점 셰이더와 제어 셰이더를
 * 파이프라인마다 만든다. vertices_per_patch: stage_in 제어점이 없으면 1(패치마다 정점 하나), 있으면 함수의 제어점 수.
 * 정점 셰이더: 제어점 속성 n(정점 입력 Location n)을 32비트 그대로 uvec4로 Location n+1에, uvec2(정점 번호 / vertices_per_patch,
 *   인스턴스 번호)를 Location 0에 낸다. 그리기는 firstVertex = patchStart × vertices_per_patch(색인 그리기는 firstIndex).
 * 제어 셰이더: 제어점 속성을 옮기고, 계수 버퍼를 읽어 TessLevel을 정하고, Patch 출력으로 uvec2(패치 번호, 인스턴스 번호)
 *   (Location 0)와 패치 속성(Location n+1, set 0 binding buffer_index의 버퍼에서 읽음)을 낸다.
 * 결과의 words만 채운다. vvair2spv_result_free로 해제한다. */
#define VVAIR2SPV_TESS_FACTOR_BINDING 31u       /* descriptor set 0의 계수 버퍼(storage buffer) */
#define VVAIR2SPV_TESS_PUSH_CONSTANT_BYTES 12u  /* 0 계수 버퍼 바이트 오프셋(4의 배수), 4 instanceStride, 8 패치 번호 기준 */
#define VVAIR2SPV_TESS_NO_PATCH_BASE 0xFFFFFFFFu /* 패치 번호 기준이 이 값이면 정점 번호로 패치 번호를 구한다(색인 없는 그리기) */
#define VVAIR2SPV_TESS_SPEC_QUAD 0u             /* uint: 사각형 패치면 1 */
#define VVAIR2SPV_TESS_SPEC_POW2 1u             /* uint: MTLTessellationPartitionModePow2면 1 */
#define VVAIR2SPV_TESS_SPEC_STEP 2u             /* uint: MTLTessellationFactorStepFunction */
#define VVAIR2SPV_TESS_SPEC_MAX_FACTOR 3u       /* float: maxTessellationFactor */
typedef enum vvair2spv_tess_scalar {
    VVAIR2SPV_TESS_FLOAT = 0, /* float·unorm·snorm 정점 형식 */
    VVAIR2SPV_TESS_INT = 1,
    VVAIR2SPV_TESS_UINT = 2,
} vvair2spv_tess_scalar;
typedef struct vvair2spv_tess_attribute {
    uint32_t location;       /* [[attribute(n)]] */
    vvair2spv_tess_scalar scalar;
    int per_patch;           /* 0: 제어점(정점 입력), 1: 패치마다 하나(제어 셰이더가 버퍼에서 읽음) */
    uint32_t components;     /* per_patch: 32비트 값의 수 1~4 */
    uint32_t buffer_index;   /* per_patch: 버퍼 번호 = set 0 binding */
    uint32_t offset;         /* per_patch: 속성 오프셋(4의 배수) */
    uint32_t stride;         /* per_patch: 패치 사이 간격(4의 배수) */
} vvair2spv_tess_attribute;
vvair2spv_status vvair2spv_tessellation_shaders(uint32_t vertices_per_patch, const vvair2spv_tess_attribute *attributes,
                                                size_t attribute_count, vvair2spv_result *vertex_out, vvair2spv_result *control_out);

/* out이 가진 메모리를 해제하고 비운다. NULL이나 이미 비운 결과도 받는다. */
void vvair2spv_result_free(vvair2spv_result *out);

/* 라이브러리 버전 문자열(예: "0.1.0"). */
const char *vvair2spv_version(void);

#ifdef __cplusplus
}
#endif

#endif /* VVAIR2SPV_H */
