// 변환기 내부 표현 (P12, WI-12.003, 정점·조각 WI-15.004).
//
// AIR(LLVM IR) 진입 함수(커널·정점·조각) 하나를 LLVM 없이 다룰 수 있게 옮긴 것이다. 리더(air/AirReader)만 LLVM을 알고, 이후 단계
// (SPIR-V 생성, WI-12.004~)는 이 표현만 본다. 지원 범위 밖의 명령도 읽기 단계에서는 Unsupported로 이름과 함께 남기고,
// 생성 단계가 이름을 담은 오류로 끝낸다(REQ-101, WI-12.007).
#pragma once

#include <cstdint>
#include <optional>
#include <string>
#include <vector>

namespace vvair2spv::ir {

using TypeId = uint32_t;

enum class TypeKind { Void, Bool, Int, Float, Vector, Array, Struct, Pointer, Label, Unsupported };

struct Type {
    TypeKind kind = TypeKind::Void;
    uint32_t bits = 0;                 // Int·Float의 비트 수
    TypeId element = 0;                // Vector·Array의 원소 형식
    uint64_t count = 0;                // Vector·Array의 원소 수
    std::vector<TypeId> fields;        // Struct 필드
    std::string name;                  // Struct 이름(있으면), Unsupported면 LLVM 형식 문자열
    uint32_t addressSpace = 0;         // Pointer의 AIR 주소 공간(1 장치, 2 상수, 3 threadgroup, MA-27)
    bool packed = false;               // Struct가 LLVM packed 구조체(<{...}>, 필드 사이 채움 없음)인지

    bool operator==(const Type &other) const;
};

// 값 참조. 인자·명령 결과·상수를 같은 방식으로 가리킨다.
enum class ValueKind { None, Argument, Instruction, Constant };

struct ValueRef {
    ValueKind kind = ValueKind::None;
    uint32_t index = 0;  // Argument: 인자 번호, Instruction: 함수 안 명령 번호(블록을 이어 붙인 순서), Constant: 상수 표 번호

    bool operator==(const ValueRef &other) const { return kind == other.kind && index == other.index; }
};

// Global: 전역 변수 참조(포인터 값). text에 이름, elements[0]에 초기값 상수(있으면), addressSpace에 주소 공간.
enum class ConstantKind { Int, Float, Null, Undef, Poison, ZeroAggregate, Aggregate, Global, Unsupported };

struct Constant {
    ConstantKind kind = ConstantKind::Int;
    TypeId type = 0;
    uint64_t intBits = 0;              // Int: 비트 패턴(비트 수는 형식에)
    double floatValue = 0;             // Float(16·32·64비트를 double로 정확히 담음)
    std::vector<uint32_t> elements;    // Aggregate: 원소 상수 번호, Global: 초기값 상수 번호(있으면 하나)
    std::string text;                  // Unsupported: LLVM 상수 문자열, Global: 전역 변수 이름
    uint32_t addressSpace = 0;         // Global
    // Global: 상수 식(전역 변수 + intBits 바이트)이면 그 전역 변수의 상수 번호(WI-29.010b)
    static constexpr uint32_t kItself = 0xFFFFFFFFu;
    uint32_t baseGlobal = kItself;
    TypeId valueType = 0;              // Global: 전역 변수가 담는 형식(threadgroup 전역 변수의 크기, WI-27.002)
};

enum class Opcode {
    // 정수 산술·비트
    Add, Sub, Mul, UDiv, SDiv, URem, SRem, Shl, LShr, AShr, And, Or, Xor,
    // 실수 산술
    FAdd, FSub, FMul, FDiv, FRem, FNeg,
    // 비교·선택
    ICmp, FCmp, Select,
    // 변환
    ZExt, SExt, Trunc, FPToUI, FPToSI, UIToFP, SIToFP, FPExt, FPTrunc, BitCast,
    // freeze(WI-27.003): 값을 그대로 넘긴다(정의되지 않은 비트를 고정하는 명령, 우리 값에는 그런 비트가 없음)
    Freeze,
    // 메모리
    // Alloca(WI-17.002): 지역 변수, sourceElementType이 할당 형식, operands[0]이 원소 수(상수)
    Load, Store, GetElementPtr, Alloca,
    // 벡터·집합(WI-15.004: 단계 출력 구조체)
    ExtractElement, InsertElement, ShuffleVector, ExtractValue, InsertValue,
    // 제어 흐름(Switch·Unreachable WI-16.002)
    Phi, Br, Switch, Ret, Unreachable,
    // 호출(AIR 내장 함수 @air.*)
    Call,
    // 지원 범위 밖(이름을 opcodeName에 남김)
    Unsupported,
};

// LLVM 비교 술어(값도 LLVM CmpInst::Predicate와 같게 둔다. 공개 LLVM 언어 참조의 icmp/fcmp 조건).
enum class Predicate : uint32_t {
    FcmpFalse = 0, FcmpOeq, FcmpOgt, FcmpOge, FcmpOlt, FcmpOle, FcmpOne, FcmpOrd,
    FcmpUno, FcmpUeq, FcmpUgt, FcmpUge, FcmpUlt, FcmpUle, FcmpUne, FcmpTrue,
    IcmpEq = 32, IcmpNe, IcmpUgt, IcmpUge, IcmpUlt, IcmpUle, IcmpSgt, IcmpSge, IcmpSlt, IcmpSle,
};

struct Instruction {
    Opcode opcode = Opcode::Unsupported;
    TypeId type = 0;                    // 결과 형식(void면 결과 없음)
    // Br: [조건] / Switch: [선택 값, 경우 값 상수들...] / Phi: 들어오는 값들 / Call: 인자들 / Store: [값, 포인터]
    std::vector<ValueRef> operands;
    // Br: [참 블록, 거짓 블록] 또는 [대상] / Switch: [기본 대상, 경우마다 대상...] / Phi: 값마다 들어오는 블록
    std::vector<uint32_t> blocks;
    Predicate predicate = Predicate::IcmpEq;  // ICmp·FCmp
    TypeId sourceElementType = 0;       // GetElementPtr의 원본 원소 형식, Load의 읽는 형식은 type
    bool inBounds = false;              // GetElementPtr
    uint32_t alignment = 0;             // Load·Store
    std::string callee;                 // Call의 대상 이름
    // ExtractValue·InsertValue: 상수 첨자들. ShuffleVector: 결과 원소마다 고를 원소 번호(poison은 kUndefinedLane)
    std::vector<uint32_t> indices;
    std::string opcodeName;             // 원래 LLVM 명령 이름(오류 메시지용)
};

struct Block {
    std::string name;                    // LLVM 블록 이름(없으면 빈 문자열)
    std::vector<uint32_t> instructions;  // 함수의 명령 번호
};

// ShuffleVector 마스크의 poison 원소. SPIR-V OpVectorShuffle의 "정해지지 않은 원소"(0xFFFFFFFF)와 같다.
constexpr uint32_t kUndefinedLane = 0xFFFFFFFFu;

// 진입 함수 종류(!air.kernel, !air.vertex, !air.fragment).
enum class Stage { Kernel, Vertex, Fragment };

// 진입 함수 인자 메타데이터(커널 MA-27, 정점·조각 MA-61).
enum class ArgumentRole {
    Buffer,
    ThreadPositionInGrid,
    ThreadPositionInThreadgroup,
    ThreadsPerThreadgroup,
    ThreadgroupPositionInGrid,
    ThreadIndexInThreadgroup,  // air.thread_index_in_threadgroup (WI-16.003)
    ThreadgroupsPerGrid,       // air.threadgroups_per_grid (WI-16.003)
    ThreadsPerGrid,                // air.threads_per_grid (WI-29.010)
    DispatchThreadsPerThreadgroup,  // air.dispatch_threads_per_threadgroup: 가장자리에서도 dispatch가 정한 크기 (WI-29.010)
    // SIMD 그룹·quad(WI-27.003): uint 또는 ushort
    ThreadIndexInSimdgroup,        // air.thread_index_in_simdgroup
    SimdgroupIndexInThreadgroup,   // air.simdgroup_index_in_threadgroup
    ThreadsPerSimdgroup,           // air.threads_per_simdgroup
    SimdgroupsPerThreadgroup,      // air.simdgroups_per_threadgroup
    ThreadIndexInQuadgroup,        // air.thread_index_in_quadgroup
    QuadgroupIndexInThreadgroup,   // air.quadgroup_index_in_threadgroup
    QuadgroupsPerThreadgroup,      // air.quadgroups_per_threadgroup
    // 정점 단계(WI-15.004)
    VertexId,          // air.vertex_id
    InstanceId,        // air.instance_id
    BaseVertex,        // air.base_vertex
    BaseInstance,      // air.base_instance
    VertexInput,       // air.vertex_input: [[stage_in]] 속성, locationIndex = [[attribute(n)]]
    // 조각 단계(WI-15.004)
    FragmentPosition,  // air.position
    FrontFacing,       // air.front_facing
    PointCoord,        // air.point_coord (WI-16.003)
    SampleId,          // air.sample_id (WI-30.007)
    SampleMaskIn,      // air.sample_mask_in (WI-30.007)
    ViewportIndexIn,   // 조각 입력 air.viewport_array_index (WI-32.006)
    LayerIn,           // 조각 입력 air.render_target_array_index (WI-32.006)
    PositionInPatch,   // 테셀레이션 뒤 정점 함수의 air.position_in_patch (WI-32.006): 삼각형 float3, 사각형 float2
    PatchId,           // 테셀레이션 뒤 정점 함수의 air.patch_id (WI-32.006)
    PatchControlPointInput,  // air.patch_control_point_input: stage_in 제어점(WI-32.006 2단계). 값은 제어점 함수에만 넘긴다
    PatchInput,              // air.patch_input: 패치마다 하나인 stage_in 속성(locationIndex)
    FragmentInput,     // air.fragment_input: 정점 출력과 varying 이름으로 이어짐
    // 텍스처·샘플러(WI-15.005)
    Texture,           // air.texture: locationIndex = [[texture(n)]], textureAccess, argTypeName = "texture2d<float, sample>" 등
    Sampler,           // air.sampler: locationIndex = [[sampler(n)]]
    Other,  // 그 밖의 air.* 의미(텍스처 등). attribute에 이름을 남김
};

// 조각 입력 보간(air.perspective·air.no_perspective·air.flat)과 표본 위치(air.center·air.centroid·air.sample).
enum class Interpolation { Perspective, NoPerspective, Flat };
enum class Sampling { Center, Centroid, Sample };

enum class Access { None, Read, Write, ReadWrite };

// 텍스처 인자의 접근 한정자(air.sample, air.read, air.write, air.read_write)
enum class TextureAccess { Sample, Read, Write, ReadWrite };

// 버퍼가 가리키는 구조체의 필드(air.struct_type_info, WI-29.010). 중첩은 parent로 나타낸다.
struct StructMember {
    static constexpr uint32_t kTopLevel = 0;
    std::string name;
    std::string typeName;      // "float4", "packed_float3", 구조체 이름 등
    uint32_t offset = 0;       // 바깥 구조체(원소)의 시작부터
    uint32_t size = 0;         // 배열이면 원소 하나의 간격
    uint32_t arrayLength = 0;  // 0이면 배열이 아님
    uint32_t parent = kTopLevel;  // 바깥 필드의 (목록 번호 + 1), 맨 위면 0
    bool isStruct = false;     // 안쪽 필드가 이어진다
    // argument buffer의 자리(air.indirect_argument, WI-30.009)
    enum class Indirect { None, Buffer, Texture, Sampler, Constant, Struct, Other };
    Indirect indirect = Indirect::None;
    uint32_t indirectIndex = 0;  // [[id(n)]]의 n. 안쪽 필드는 바깥 필드의 번호부터 센 값
    uint32_t indirectCount = 0;  // 이어지는 번호 수(텍스처 배열 등)
};

struct Argument {
    std::vector<StructMember> members;  // 구조체를 가리키는 버퍼 인자
    std::string name;            // air.arg_name
    TypeId type = 0;
    ArgumentRole role = ArgumentRole::Other;
    std::string attribute;       // Other일 때 air.* 이름
    std::optional<uint32_t> locationIndex;  // air.location_index (버퍼 번호 [[buffer(n)]], threadgroup은 [[threadgroup(n)]])
    uint32_t addressSpace = 0;   // air.address_space
    Access access = Access::None;
    uint32_t argTypeSize = 0;    // air.arg_type_size
    uint32_t argTypeAlign = 0;   // air.arg_type_align_size
    std::optional<uint32_t> bufferSize;  // air.buffer_size (상수 버퍼의 크기)
    std::string argTypeName;     // air.arg_type_name (예: "float", "uint2", "MatmulShape")
    std::string varying;         // FragmentInput: 정점 출력과 잇는 이름(예: "generated(5colorDv4_f)")
    Interpolation interpolation = Interpolation::Perspective;
    Sampling sampling = Sampling::Center;
    bool unused = false;         // air.arg_unused
    bool indirect = false;       // air.indirect_buffer: argument buffer(WI-30.009)
    TextureAccess textureAccess = TextureAccess::Sample;  // Texture
    // PatchControlPointInput: 제어점 하나를 읽는 외부 함수(<형식>.MTL_CONTROL_POINT_FN(i32 번호, ptr))와 그 결과 구조체의
    // 필드마다 [[attribute(n)]]의 n·쓰지 않음 표시(필드 순서, MA-170)
    std::string controlPointFunction;
    std::vector<std::pair<uint32_t, bool>> controlPointFields;
};

// 정점·조각 함수의 출력(반환값, 구조체면 필드마다 하나). MA-61.
enum class OutputRole {
    Position,      // air.position (정점)
    VertexOutput,  // air.vertex_output: varying 이름으로 조각 입력과 이어짐
    RenderTarget,  // air.render_target n, index: 색 첨부 n(index는 이중 소스 혼합 번호)
    PointSize,     // air.point_size (정점, WI-16.003)
    Depth,         // air.depth (조각, WI-29.010b). 비교 방향(any·greater·less)은 힌트라 쓰지 않는다
    SampleMask,    // air.sample_mask (조각, WI-30.007)
    ViewportIndex, // air.viewport_array_index (정점, WI-32.006): 그릴 뷰포트 번호
    Layer,         // air.render_target_array_index (정점, WI-32.006): 그릴 층 번호
    Other,         // 그 밖(깊이, 점 크기 등). attribute에 이름을 남김
};

struct Output {
    OutputRole role = OutputRole::Other;
    std::string attribute;       // Other일 때 air.* 이름
    std::string varying;         // VertexOutput
    uint32_t renderTarget = 0;   // RenderTarget의 색 첨부 번호
    uint32_t renderTargetIndex = 0;  // RenderTarget의 이중 소스 번호
    std::string argTypeName;
    std::string name;
};

// 테셀레이션 뒤 정점 함수의 패치 종류(진입 메타데이터 air.patch, WI-32.006). None이면 보통 정점 함수.
enum class PatchKind { None, Triangle, Quad };

struct Function {
    std::string name;
    Stage stage = Stage::Kernel;
    PatchKind patch = PatchKind::None;
    uint32_t patchControlPoints = 0;  // air.patch_control_point
    TypeId returnType = 0;        // 반환 형식(커널은 void)
    std::vector<Argument> arguments;
    std::vector<Output> outputs;  // 정점·조각만
    std::vector<Block> blocks;
    std::vector<Instruction> instructions;
};

struct Module {
    std::string targetTriple;
    std::vector<uint32_t> airVersion;  // !air.version (예: 2, 7, 0)
    std::vector<Type> types;
    std::vector<Constant> constants;
    std::vector<uint32_t> samplerStates;  // !air.sampler_states의 전역 변수(상수 번호): 셰이더 안 constexpr sampler
    Function kernel;                   // 요청한 진입 함수 하나(커널·정점·조각, 이름은 P12부터의 것)
    // 진입 함수가 (직접 또는 다른 함수를 거쳐) 부르는 모듈 안 함수(WI-17.001). 인자는 형식만 있고, 생성 전에 진입 함수로
    // 인라인한다(spirv/Inline.hpp). AIR 내장 함수(@air.*)와 LLVM 내장 함수(@llvm.*)는 들어가지 않는다.
    std::vector<Function> functions;

    TypeId internType(const Type &type);  // 같은 형식이 있으면 그 번호, 없으면 추가
};

const char *opcodeName(Opcode opcode);
const char *roleName(ArgumentRole role);

}  // namespace vvair2spv::ir
