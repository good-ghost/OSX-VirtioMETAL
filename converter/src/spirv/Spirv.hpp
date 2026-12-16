// SPIR-V 상수 (P12). 공개 사양 "SPIR-V Specification"(Khronos, unified)의 값 가운데 이 변환기가 쓰는 것만 정의한다.
// SPIRV-Headers를 들이지 않는 이유: 쓰는 값이 적고, 외부 헤더 없이 커널·번들과 같은 방식으로 빌드하려고(METAL-DESIGN §5).
// 새 값을 더할 때는 사양의 절 번호를 주석으로 남긴다. 값은 spirv-val 시험(converter/build.sh)으로 함께 확인된다.
#pragma once

#include <cstdint>

namespace vvair2spv::spv {

// §2.3 Physical Layout
inline constexpr uint32_t kMagic = 0x07230203;
// Vulkan 1.2는 SPIR-V 1.5까지 받는다(Vulkan 사양 "Versions and Formats"). 버전 워드는 0x00MMmm00.
inline constexpr uint32_t kVersion1_5 = 0x00010500;
// §2.3: 생성기 번호. 0은 "등록되지 않은 도구"다(Khronos 등록부에 등록하지 않았음).
inline constexpr uint32_t kGeneratorUnregistered = 0;

// §3.52 Instructions (opcode 값)
enum class Op : uint16_t {
    Undef = 1,
    Name = 5,
    Extension = 10,
    ExtInstImport = 11,
    ExtInst = 12,
    MemoryModel = 14,
    EntryPoint = 15,
    ExecutionMode = 16,
    Capability = 17,
    TypeVoid = 19,
    TypeBool = 20,
    TypeInt = 21,
    TypeFloat = 22,
    TypeVector = 23,
    TypeArray = 28,
    TypeRuntimeArray = 29,
    TypeStruct = 30,
    TypeImage = 25,
    TypeSampler = 26,
    TypeSampledImage = 27,
    TypePointer = 32,
    TypeFunction = 33,
    ConstantTrue = 41,
    ConstantFalse = 42,
    Constant = 43,
    ConstantComposite = 44,
    ConstantNull = 46,
    SpecConstant = 50,
    SpecConstantComposite = 51,
    Function = 54,
    FunctionParameter = 55,
    FunctionEnd = 56,
    FunctionCall = 57,
    Variable = 59,
    Load = 61,
    Store = 62,
    AccessChain = 65,
    Decorate = 71,
    MemberDecorate = 72,
    VectorExtractDynamic = 77,
    VectorInsertDynamic = 78,
    VectorShuffle = 79,
    CompositeConstruct = 80,
    CompositeExtract = 81,
    CompositeInsert = 82,
    CopyObject = 83,
    SampledImage = 86,
    ImageSampleImplicitLod = 87,
    ImageSampleExplicitLod = 88,
    ImageSampleDrefImplicitLod = 89,
    ImageSampleDrefExplicitLod = 90,
    ImageFetch = 95,
    ImageGather = 96,
    ImageRead = 98,
    ImageWrite = 99,
    ImageQuerySizeLod = 103,
    ImageQuerySize = 104,
    ImageQuerySamples = 107,
    ImageQueryLevels = 106,
    ConvertFToU = 109,
    ConvertFToS = 110,
    ConvertSToF = 111,
    ConvertUToF = 112,
    UConvert = 113,
    SConvert = 114,
    FConvert = 115,
    ConvertUToPtr = 120,
    Bitcast = 124,
    FNegate = 127,
    IAdd = 128,
    FAdd = 129,
    ISub = 130,
    FSub = 131,
    IMul = 132,
    FMul = 133,
    UDiv = 134,
    SDiv = 135,
    FDiv = 136,
    UMod = 137,
    SRem = 138,
    FRem = 140,
    Dot = 148,
    UMulExtended = 151,
    SMulExtended = 152,
    Any = 154,
    All = 155,
    IsNan = 156,
    LogicalEqual = 164,
    LogicalNotEqual = 165,
    LogicalOr = 166,
    LogicalAnd = 167,
    LogicalNot = 168,
    Select = 169,
    IEqual = 170,
    INotEqual = 171,
    UGreaterThan = 172,
    SGreaterThan = 173,
    UGreaterThanEqual = 174,
    SGreaterThanEqual = 175,
    ULessThan = 176,
    SLessThan = 177,
    ULessThanEqual = 178,
    SLessThanEqual = 179,
    FOrdEqual = 180,
    FUnordEqual = 181,
    FOrdNotEqual = 182,
    FUnordNotEqual = 183,
    FOrdLessThan = 184,
    FUnordLessThan = 185,
    FOrdGreaterThan = 186,
    FUnordGreaterThan = 187,
    FOrdLessThanEqual = 188,
    FUnordLessThanEqual = 189,
    FOrdGreaterThanEqual = 190,
    FUnordGreaterThanEqual = 191,
    ShiftRightLogical = 194,
    ShiftRightArithmetic = 195,
    ShiftLeftLogical = 196,
    BitwiseOr = 197,
    BitwiseXor = 198,
    BitwiseAnd = 199,
    Not = 200,
    BitReverse = 204,
    BitCount = 205,
    DPdx = 207,
    DPdy = 208,
    Fwidth = 209,
    ControlBarrier = 224,
    MemoryBarrier = 225,
    AtomicLoad = 227,
    AtomicStore = 228,
    AtomicExchange = 229,
    AtomicCompareExchange = 230,
    AtomicIAdd = 234,
    AtomicISub = 235,
    AtomicSMin = 236,
    AtomicUMin = 237,
    AtomicSMax = 238,
    AtomicUMax = 239,
    AtomicAnd = 240,
    AtomicOr = 241,
    AtomicXor = 242,
    Phi = 245,
    LoopMerge = 246,
    SelectionMerge = 247,
    Label = 248,
    Branch = 249,
    BranchConditional = 250,
    Switch = 251,
    Return = 253,
    ReturnValue = 254,
    Unreachable = 255,
    GroupNonUniformElect = 333,
    GroupNonUniformAll = 334,
    GroupNonUniformAny = 335,
    GroupNonUniformBroadcastFirst = 338,
    GroupNonUniformBallot = 339,
    GroupNonUniformShuffle = 345,
    GroupNonUniformIAdd = 349,
    GroupNonUniformFAdd = 350,
    GroupNonUniformIMul = 351,
    GroupNonUniformFMul = 352,
    GroupNonUniformSMin = 353,
    GroupNonUniformUMin = 354,
    GroupNonUniformFMin = 355,
    GroupNonUniformSMax = 356,
    GroupNonUniformUMax = 357,
    GroupNonUniformFMax = 358,
    GroupNonUniformBitwiseAnd = 359,
    GroupNonUniformBitwiseOr = 360,
    GroupNonUniformBitwiseXor = 361,
    DemoteToHelperInvocation = 5380,  // SPV_EXT_demote_to_helper_invocation(SPIR-V 1.6에서 핵심)
};

// GLSL.std.450 확장 명령 번호(Khronos "GLSL.std.450" 사양). 수학 내장 함수(WI-15.005, METAL-DESIGN §5.6)
enum class GlslOp : uint32_t {
    Round = 1,
    RoundEven = 2,  // Metal rint(짝수 쪽 반올림, MPS lanczosHorizontalScale, WI-20.007)
    Trunc = 3,
    FAbs = 4,
    SAbs = 5,
    FSign = 6,
    Floor = 8,
    Ceil = 9,
    Fract = 10,
    Sin = 13,
    Cos = 14,
    Tan = 15,
    Asin = 16,
    Acos = 17,
    Atan = 18,
    Sinh = 19,
    Cosh = 20,
    Tanh = 21,
    Asinh = 22,
    Acosh = 23,
    Atanh = 24,
    Atan2 = 25,
    Pow = 26,
    Exp = 27,
    Log = 28,
    Exp2 = 29,
    Log2 = 30,
    Sqrt = 31,
    InverseSqrt = 32,
    FMin = 37,
    UnpackHalf2x16 = 62,  // 테셀레이션 계수(half 두 개, WI-32.006)
    UMin = 38,
    SMin = 39,
    FMax = 40,
    UMax = 41,
    SMax = 42,
    FClamp = 43,
    UClamp = 44,
    SClamp = 45,
    FMix = 46,
    PackSnorm4x8 = 54,
    PackUnorm4x8 = 55,
    PackSnorm2x16 = 56,
    PackUnorm2x16 = 57,
    UnpackSnorm2x16 = 60,
    UnpackUnorm2x16 = 61,
    UnpackSnorm4x8 = 63,
    UnpackUnorm4x8 = 64,
    Step = 48,
    SmoothStep = 49,
    Fma = 50,
    FindILsb = 73,
    FindUMsb = 75,
};

// §3.31 Capability
enum class Capability : uint32_t {
    Shader = 1,
    Float16 = 9,
    Float64 = 10,
    Int64 = 11,
    Int16 = 22,
    Int8 = 39,
    SampleRateShading = 35,  // Sample 장식(조각 입력 air.sample, WI-15.004)
    // 정점 함수가 층·뷰포트 번호를 정함(WI-32.006, SPIR-V 1.5 핵심, Vulkan 1.2 shaderOutputLayer·shaderOutputViewportIndex)
    Tessellation = 3,  // WI-32.006
    ShaderLayer = 69,
    ShaderViewportIndex = 70,
    DrawParameters = 4427,   // BaseVertex·BaseInstance 내장 변수(SPIR-V 1.3부터 핵심)
    // 텍스처(WI-15.005)
    MinLod = 42,
    ImageCubeArray = 34,
    Sampled1D = 43,
    Image1D = 44,
    SampledCubeArray = 45,
    SampledBuffer = 46,  // texture_buffer(WI-30.006)
    ImageBuffer = 47,
    // argument buffer(WI-30.009, SPIR-V 1.5부터 핵심)
    ShaderNonUniform = 5301,
    RuntimeDescriptorArray = 5302,
    SampledImageArrayNonUniformIndexing = 5307,
    StorageImageArrayNonUniformIndexing = 5309,
    UniformTexelBufferArrayNonUniformIndexing = 5311,
    StorageTexelBufferArrayNonUniformIndexing = 5312,
    PhysicalStorageBufferAddresses = 5347,
    ImageQuery = 50,
    StorageImageReadWithoutFormat = 55,
    StorageImageWriteWithoutFormat = 56,
    DemoteToHelperInvocation = 5379,  // discard_fragment
    // SIMD 그룹·quad(WI-27.003, SPIR-V 1.3부터 핵심)
    GroupNonUniform = 61,
    GroupNonUniformVote = 62,
    GroupNonUniformArithmetic = 63,
    GroupNonUniformBallot = 64,
    GroupNonUniformShuffle = 65,
    GroupNonUniformClustered = 67,
};

// §3.8 Dim, §3.11 Image Format, §3.14 Image Operands
enum class Dim : uint32_t { Dim1D = 0, Dim2D = 1, Dim3D = 2, Cube = 3, Buffer = 5 };
inline constexpr uint32_t kImageFormatUnknown = 0;
inline constexpr uint32_t kImageOperandBias = 0x1;
inline constexpr uint32_t kImageOperandLod = 0x2;
inline constexpr uint32_t kImageOperandGrad = 0x4;
inline constexpr uint32_t kImageOperandConstOffset = 0x8;
inline constexpr uint32_t kImageOperandSample = 0x40;
inline constexpr uint32_t kImageOperandMinLod = 0x80;

inline constexpr uint32_t kMemoryAccessAligned = 0x2;  // §3.26, 뒤에 정렬 바이트 수

// §3.4 Addressing Model, §3.5 Memory Model
enum class AddressingModel : uint32_t {
    Logical = 0,
    PhysicalStorageBuffer64 = 5348,  // argument buffer의 버퍼 포인터(WI-30.009)
};
enum class MemoryModel : uint32_t {
    GLSL450 = 1,
};

// §3.3 Execution Model, §3.6 Execution Mode
enum class ExecutionModel : uint32_t {
    Vertex = 0,
    TessellationControl = 1,     // WI-32.006
    TessellationEvaluation = 2,  // 테셀레이션 뒤 정점 함수(WI-32.006)
    Fragment = 4,
    GLCompute = 5,
};
enum class ExecutionMode : uint32_t {
    DepthReplacing = 12,  // 조각 함수의 [[depth]] 출력(WI-29.010b)
    OriginUpperLeft = 7,  // Vulkan 조각 셰이더의 필수 모드(Metal [[position]]도 왼쪽 위가 원점)
    LocalSize = 17,
    // 테셀레이션(WI-32.006)
    SpacingEqual = 1,
    OutputVertices = 26,
    SpacingFractionalEven = 2,
    SpacingFractionalOdd = 3,
    VertexOrderCw = 4,
    VertexOrderCcw = 5,
    Triangles = 22,
    Quads = 24,
};

// §3.24 Function Control
inline constexpr uint32_t kFunctionControlNone = 0;

// §3.7 Storage Class
enum class StorageClass : uint32_t {
    UniformConstant = 0,  // 이미지·샘플러 변수
    Input = 1,
    Output = 3,
    Workgroup = 4,
    Private = 6,   // 셰이더 안의 상수 배열(WI-29.010b)
    Function = 7,  // 지역 변수(WI-17.002)
    PushConstant = 9,  // 격자 크기(WI-29.010)
    StorageBuffer = 12,
    PhysicalStorageBuffer = 5349,  // WI-30.009
};

// §3.20 Decoration
enum class Decoration : uint32_t {
    SpecId = 1,
    Block = 2,
    ArrayStride = 6,
    BuiltIn = 11,
    NoPerspective = 13,
    Flat = 14,
    Patch = 15,  // 패치마다 하나인 테셀레이션 입출력(WI-32.006)
    Centroid = 16,
    Sample = 17,
    NonWritable = 24,
    NonReadable = 25,
    Location = 30,
    Index = 32,
    Binding = 33,
    DescriptorSet = 34,
    Offset = 35,
    NonUniform = 5300,  // WI-30.009
};

// §3.21 BuiltIn
enum class BuiltIn : uint32_t {
    Position = 0,
    PointSize = 1,
    PrimitiveId = 7,     // WI-32.006
    InvocationId = 8,    // WI-32.006
    Layer = 9,           // WI-32.006
    ViewportIndex = 10,  // WI-32.006
    TessLevelOuter = 11,
    TessLevelInner = 12,
    TessCoord = 13,
    FragCoord = 15,
    PointCoord = 16,
    FrontFacing = 17,
    SampleId = 18,    // WI-30.007
    SampleMask = 20,
    FragDepth = 22,
    NumWorkgroups = 24,
    WorkgroupSize = 25,
    WorkgroupId = 26,
    LocalInvocationId = 27,
    GlobalInvocationId = 28,
    LocalInvocationIndex = 29,
    SubgroupSize = 36,
    NumSubgroups = 38,
    SubgroupId = 40,
    SubgroupLocalInvocationId = 41,
    VertexIndex = 42,
    InstanceIndex = 43,
    BaseVertex = 4424,
    BaseInstance = 4425,
};

// §3.27 Scope, §3.25 Memory Semantics
enum class Scope : uint32_t {
    Device = 1,
    Workgroup = 2,
    Subgroup = 3,
};
// §3.28 Group Operation
enum class GroupOperation : uint32_t { Reduce = 0, InclusiveScan = 1, ExclusiveScan = 2, ClusteredReduce = 3 };
// Metal의 원자 연산은 relaxed만 있다(memory_order_relaxed). SPIR-V에서는 의미 0(None).
inline constexpr uint32_t kSemanticsRelaxed = 0x0;
inline constexpr uint32_t kSemanticsAcquireRelease = 0x8;
inline constexpr uint32_t kSemanticsUniformMemory = 0x40;
inline constexpr uint32_t kSemanticsWorkgroupMemory = 0x100;
inline constexpr uint32_t kSemanticsImageMemory = 0x800;

}  // namespace vvair2spv::spv
