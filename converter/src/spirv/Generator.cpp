// 내부 표현 → SPIR-V 모듈 (P12, WI-12.004, 제어 흐름 WI-12.005, 정점·조각 WI-15.004).
//
// 정점·조각(METAL-DESIGN §5.5): 인자는 Input 변수(내장 변수, [[stage_in]] 속성, 조각 입력), 반환값은 Output 변수
// (구조체면 필드마다)다. 버퍼는 단계별 descriptor set(정점 0, 조각 1)의 binding n이다. 정점 출력과 조각 입력은 AIR의
// varying 이름으로 잇고, Location은 정점 출력 순서다(조각 변환 때 정점 결과의 varyings를 받는다).
//
// 대응 근거는 공개 LLVM 언어 참조(명령 의미)와 SPIR-V 사양(§3.52 명령). 정수 형식은 부호 없는 OpTypeInt(signedness 0)
// 하나로 두고 부호는 명령(OpSDiv, OpSConvert 등)으로 나타낸다. LLVM 정수는 부호가 없고 명령이 부호를 정하기 때문이다.
#include "spirv/Generator.hpp"

#include "spirv/SpirvWriter.hpp"
#include "spirv/Cfg.hpp"
#include "spirv/Inline.hpp"
#include "spirv/Structurizer.hpp"

#include "ir/Layout.hpp"

#include <algorithm>
#include <cmath>
#include <cstring>
#include <map>
#include <set>
#include <stdexcept>
#include <tuple>

namespace vvair2spv::spv {

namespace {

// 생성 중 오류. generate()가 받아 결과로 바꾼다(밖으로 나가지 않음).
struct GenerateError {
    GenerateStatus status;
    std::string message;
};

[[noreturn]] void notImplemented(const std::string &what, const char *workItem)
{
    throw GenerateError{GenerateStatus::NotImplemented, what + " is not supported yet (" + workItem + ")"};
}

[[noreturn]] void unsupported(const std::string &what)
{
    throw GenerateError{GenerateStatus::Unsupported, what + " is not supported"};
}

[[noreturn]] void unsupported(const std::string &what, const std::string &hint)
{
    throw GenerateError{GenerateStatus::Unsupported, what + " is not supported (" + hint + ")"};
}

// threadgroup 크기는 dispatch 때 정해지므로(METAL-DESIGN §5.3) specialization constant로 둔다(SpecId 0·1·2, 기본 1).
// WorkgroupSize 내장 변수를 꾸민 spec 상수가 LocalSize 실행 모드를 대신한다(SPIR-V §3.21 WorkgroupSize).
constexpr uint32_t kDefaultLocalSize = 1;
constexpr uint32_t kLocalSizeSpecIdX = 0;
// [[threadgroup(n)]] 메모리의 길이(32비트 워드 수)는 SpecId kThreadgroupSpecIdBase + n. 기본 1워드.
constexpr uint32_t kThreadgroupSpecIdBase = 100;
constexpr uint32_t kDefaultThreadgroupWords = 1;
// 버퍼의 descriptor set: compute와 정점 0, 조각 1(METAL-DESIGN §5.3·§5.5).
constexpr uint32_t kComputeDescriptorSet = 0;
constexpr uint32_t kVertexDescriptorSet = 0;
constexpr uint32_t kFragmentDescriptorSet = 1;
// [[attribute(n)]]·[[color(n)]] 번호 상한(마스크 비트 수)
constexpr uint32_t kMaxInterfaceSlots = 31;
constexpr uint32_t kWordBytes = 4;
// 지역 변수(alloca) 하나의 최대 워드 수(16 KB). 셰이더의 지역 배열은 보통 수십 워드다. 더 크면 레지스터·스택 압박이 커서 받지 않는다.
constexpr uint64_t kMaxLocalWords = 4096;

// 포인터가 가리키는 메모리. 버퍼 하나 또는 threadgroup 메모리 하나다.
struct PointerBase {
    StorageClass storage = StorageClass::StorageBuffer;
    uint32_t variable = 0;
    std::string name;  // 오류 메시지용(인자 이름)
};

// 바이트 오프셋. 상수면 바로 계산하고, 아니면 SPIR-V uint 값의 id다.
struct Offset {
    bool isConstant = true;
    uint64_t constant = 0;
    uint32_t id = 0;
};

struct PointerValue {
    uint32_t base = 0;  // mBases 번호
    Offset offset;
};

// 입구 블록에서 읽을 인자 값. compute 내장 변수는 uvec3에서 꺼내고(direct = false, variable 0이면 threadgroup 크기 spec 상수),
// 정점·조각 입력은 변수를 그대로 읽는다(direct = true).
struct PendingLoad {
    uint32_t argument = 0;
    uint32_t variable = 0;
    bool direct = false;
    bool narrow = false;  // direct일 때 변수는 uint이고 값은 인자 형식(ushort)으로 좁힌다(WI-16.003)
    // quad 내장 인자(WI-27.003): 읽은 uint에서 값을 만든다. 0 없음, 1 & 3(quad 안 번호), 2 >> 2(quad 번호),
    // 3 threadgroup 크기 곱 >> 2(quad 수, variable 0)
    uint32_t derive = 0;
};

class Generator {
public:
    // 구조화가 함수를 고쳐 쓰므로(블록 추가) 모듈을 복사해 둔다.
    Generator(const ir::Module &module, const GenerateOptions &options)
        : mModule(module), mFunction(mModule.kernel), mOptions(options)
    {
    }

    std::vector<uint32_t> run();
    uint32_t bufferMask() const { return mBufferMask; }
    uint32_t threadgroupMask() const { return mThreadgroupMask; }
    const std::vector<std::string> &varyings() const { return mVaryings; }
    const std::vector<Binding> &bindings() const { return mBindings; }
    uint32_t vertexInputMask() const { return mVertexInputMask; }
    uint32_t renderTargetMask() const { return mRenderTargetMask; }

private:
    uint32_t type(ir::TypeId id);
    uint32_t scalarType(ir::TypeKind kind, uint32_t bits);
    uint32_t constant(uint32_t index);
    uint32_t scalarIntConstant(ir::TypeId typeId, uint64_t value);
    uint32_t splatConstant(ir::TypeId typeId, uint64_t intValue, double floatValue);
    uint32_t boolConstant(ir::TypeId typeId, bool value);
    uint32_t uintConstant32(uint32_t value);
    uint32_t value(const ir::ValueRef &ref);
    void emitInstruction(const ir::Instruction &instruction, uint32_t index);
    void emitBinary(const ir::Instruction &instruction, uint32_t result);
    void emitCompare(const ir::Instruction &instruction, uint32_t result);
    void emitConversion(const ir::Instruction &instruction, uint32_t result);
    const ir::Type &irType(ir::TypeId id) const { return mModule.types.at(id); }
    ir::TypeId operandType(const ir::ValueRef &ref) const;
    const ir::Type &scalarOf(ir::TypeId id) const;
    bool isBoolTyped(ir::TypeId id) const { return scalarOf(id).kind == ir::TypeKind::Bool; }
    void op(Op opcode, std::initializer_list<uint32_t> operands) { mWriter.emit(Section::Functions, opcode, operands); }

    void emitBranch(const ir::Instruction &instruction);
    void emitSwitch(const ir::Instruction &instruction);

    // 커널 인자(WI-12.006)
    void setupArguments();
    void emitArgumentLoads();
    uint32_t wordType() { return scalarType(ir::TypeKind::Int, 32); }
    uint32_t uintId(uint64_t value);
    uint32_t pointerType(StorageClass storage, uint32_t pointee);
    uint32_t builtinInput(BuiltIn builtIn);
    uint32_t workgroupSize();
    void decorate(uint32_t target, Decoration decoration, std::initializer_list<uint32_t> extra = {});
    // 메모리(WI-12.006)
    PointerValue pointerOf(const ir::ValueRef &ref);
    uint32_t offsetId(const Offset &offset);
    Offset addOffsets(const Offset &a, const Offset &b);
    Offset scaledIndex(const ir::ValueRef &index, uint64_t scale);
    void emitGetElementPtr(const ir::Instruction &instruction, uint32_t index);
    uint32_t wordPointer(const PointerValue &pointer, uint32_t wordIndex);
    uint32_t wordIndexAt(const PointerValue &pointer, uint32_t extraWords);
    void emitLoad(const ir::Instruction &instruction, uint32_t result);
    void emitNarrowLoad(const ir::Instruction &instruction, uint32_t result);
    void emitNarrowStore(const ir::Instruction &instruction);
    void emitStore(const ir::Instruction &instruction);
    void emitCall(const ir::Instruction &instruction, uint32_t index);
    bool emitAtomic(const ir::Instruction &instruction, uint32_t result);
    bool emitSimd(const ir::Instruction &instruction, uint32_t result);
    uint32_t subgroupBuiltinVariable(BuiltIn builtIn);
    uint32_t loadSubgroupBuiltin(BuiltIn builtIn);
    uint32_t subgroupShuffle(uint32_t valueType, uint32_t value, uint32_t index);
    uint32_t atomicWordPointer(const ir::ValueRef &ref, const std::string &call, Scope &scope);
    uint32_t atomicFloatHelper(uint32_t base, bool subtract);
    uint32_t threadgroupGlobalBase(uint32_t constantIndex);
    void emitConvert(const ir::Instruction &instruction, uint32_t result);
    // 정점·조각(WI-15.004)
    bool graphics() const { return mFunction.stage != ir::Stage::Kernel; }
    uint32_t interfaceVariable(StorageClass storage, ir::TypeId type);
    uint32_t builtinInputVariable(BuiltIn builtIn, ir::TypeId typeId);
    std::map<BuiltIn, std::pair<uint32_t, ir::TypeId>> mGraphicsBuiltins;
    void setupGraphicsInput(uint32_t index);
    void setupOutputs();
    void emitOutputStores(const ir::ValueRef &returned);
    // 텍스처·샘플러·수학·조각 전용(WI-15.005, METAL-DESIGN §5.6)
    // 텍스처 원소 종류(WI-16.003): float·half는 float 이미지, uint·ushort는 부호 없는 정수, int·short는 부호 있는 정수 이미지.
    enum class TexelKind { Float, Uint, Int };
    struct TextureVariable {
        uint32_t variable = 0;
        uint32_t imageType = 0;
        bool storage = false;  // write·read_write → storage image
        Dim dim = Dim::Dim2D;
        bool arrayed = false;
        TexelKind texel = TexelKind::Float;
        bool depth = false;  // depth2d·depth2d_array(WI-27.008): OpTypeImage Depth 1, 값은 float 하나
    };
    uint32_t signedIntType();
    uint32_t texelVectorType(TexelKind texel);
    uint32_t texelResult(const TextureVariable &texture, ir::TypeId pairType, uint32_t raw, const std::string &call);
    uint32_t descriptorSet() const;
    void setupTexture(uint32_t index);
    void setupSampler(uint32_t index);
    uint32_t glsl();
    uint32_t samplerType();
    uint32_t constantSampler(uint32_t constantIndex);
    const TextureVariable &textureOf(const ir::ValueRef &ref, const char *call);
    uint32_t loadSampler(const ir::ValueRef &ref, const char *call);
    bool isZeroConstant(const ir::ValueRef &ref) const;
    bool isOddWidthInt(ir::TypeId typeId) const;
    // AIR v28 읽기 형식(@air.get_read_sampler 샘플러와 오프셋 인자)을 v27 인자 배치로 맞춘다(WI-28.008).
    std::vector<ir::ValueRef> readOperands(const ir::Instruction &in, size_t legacyCount, size_t samplerAt, size_t offsetAt) const;
    bool isReadSampler(const ir::ValueRef &ref) const;
    bool constantBool(const ir::ValueRef &ref, const std::string &call) const;
    uint32_t toUint32(const ir::ValueRef &ref);
    void emitSample(const ir::Instruction &in, uint32_t index, Dim dim, bool arrayed);
    void emitTextureRead(const ir::Instruction &in, uint32_t index);
    void emitSampleGrad(const ir::Instruction &in, uint32_t index);
    void emitDepthSample(const ir::Instruction &in, uint32_t index, bool compare, bool arrayed);
    void emitDepthRead(const ir::Instruction &in, uint32_t index);
    uint32_t sampledImage(const TextureVariable &texture, const ir::ValueRef &samplerRef, const std::string &call);
    void emitTextureWrite(const ir::Instruction &in);
    void emitTextureQuery(const ir::Instruction &in, uint32_t result, const std::string &what);
    bool emitMath(const ir::Instruction &in, uint32_t result, const std::string &name);
    bool emitIntegerMath(const ir::Instruction &in, uint32_t result, const std::string &name);
    bool emitPack(const ir::Instruction &in, uint32_t result);
    uint32_t wordCountOf(ir::TypeId type, const std::string &context);
    std::string typeName(ir::TypeId type) const;

    ir::Module mModule;
    ir::Function &mFunction;
    GenerateOptions mOptions;
    std::vector<uint32_t> mOutputVariables;  // ir::Function::outputs 순서
    std::vector<std::string> mVaryings;
    uint32_t mVertexInputMask = 0;
    uint32_t mRenderTargetMask = 0;
    uint32_t mNextFragmentLocation = 0;  // 링크 목록 없이 조각 입력에 줄 다음 Location
    std::map<uint32_t, TextureVariable> mTextures;   // 인자 번호 → 텍스처 변수
    std::map<uint32_t, uint32_t> mSamplers;          // 인자 번호 → 샘플러 변수
    std::map<uint32_t, uint32_t> mConstantSamplers;  // 상수 번호 → 상수 샘플러 변수
    std::map<uint32_t, uint32_t> mPairValues;        // {값, i8}을 돌려주는 텍스처 호출의 명령 번호 → 값 id
    std::map<std::tuple<uint32_t, uint32_t, uint32_t, uint32_t>, uint32_t> mImageTypes;  // (dim, arrayed, sampled, texel) → OpTypeImage
    uint32_t mSignedInt = 0;
    std::map<TexelKind, uint32_t> mTexelVectors;
    std::map<uint32_t, uint32_t> mSampledImageTypes;  // OpTypeImage → OpTypeSampledImage
    std::vector<Binding> mBindings;
    uint32_t mSamplerType = 0;
    uint32_t mGlsl = 0;
    bool mDemote = false;
    ir::TypeId mFloat = 0;
    ir::TypeId mFloat2 = 0;
    ir::TypeId mFloat4 = 0;
    StructureResult mStructure;
    std::vector<uint32_t> mLabels;   // 블록 → label id
    std::map<uint32_t, uint32_t> mGlobalBase;  // threadgroup 전역 변수의 상수 번호 → mBases 번호(WI-27.002)
    std::map<std::pair<uint32_t, bool>, uint32_t> mAtomicFloatHelpers;  // (mBases 번호, 빼기) → 보조 함수 id
    uint32_t mAtomicHelperType = 0;
    std::map<BuiltIn, uint32_t> mSubgroupBuiltins;  // SIMD 내장 변수(Input uint, WI-27.003)  // 보조 함수 형식 uint(uint, uint). 같은 형식은 한 번만 선언할 수 있다
    std::vector<uint8_t> mEmitted;   // 블록을 내보내는지(입구에서 도달 가능한지)
    uint32_t mCurrentBlock = 0;
    SpirvWriter mWriter;
    std::set<Capability> mCapabilities{Capability::Shader};
    std::map<ir::TypeId, uint32_t> mTypes;
    // 스칼라 형식은 (종류, 비트 수)로 한 번만 선언한다. 같은 스칼라 형식을 두 번 선언하면 SPIR-V 검증 오류다(§2.8).
    std::map<std::pair<ir::TypeKind, uint32_t>, uint32_t> mScalarTypes;
    std::map<uint32_t, uint32_t> mConstants;
    std::map<std::pair<ir::TypeId, uint64_t>, uint32_t> mScalarConstants;
    std::map<std::pair<ir::TypeId, int>, uint32_t> mBoolConstants;
    std::vector<uint32_t> mResults;  // 명령 번호 → 결과 id(0이면 결과 없음). phi가 뒤의 값을 가리킬 수 있어 미리 정한다
    std::vector<PointerBase> mBases;
    std::vector<uint32_t> mLocalVariables;  // 입구 블록 맨 앞에 둘 Function 변수 id(alloca, WI-17.002)
    std::map<uint32_t, uint32_t> mAllocaBase;  // alloca 명령 번호 → mBases 번호
    std::map<uint32_t, uint32_t> mLocalVariableTypes;  // Function 변수 id → 포인터 형식 id
    void setupLocalVariables();
    std::map<uint32_t, uint32_t> mArgumentBase;       // 인자 번호 → mBases 번호(버퍼·threadgroup 인자)
    std::vector<uint32_t> mArgumentValues;            // 인자 번호 → 값 id(내장 변수 인자)
    std::map<uint32_t, PointerValue> mPointers;       // 명령 번호 → 포인터(getelementptr 결과)
    std::vector<uint32_t> mInterface;                 // 진입점 interface의 전역 변수(SPIR-V 1.4부터 모두 나열)
    std::map<BuiltIn, uint32_t> mBuiltinInputs;       // 내장 변수 Input 변수
    std::vector<PendingLoad> mPendingArgumentLoads;  // 입구 블록에서 읽음
    std::map<uint64_t, uint32_t> mUintConstants;
    std::map<std::pair<StorageClass, uint32_t>, uint32_t> mPointerTypes;
    uint32_t mWorkgroupSize = 0;
    uint32_t mBufferStruct = 0;  // { uint words[]; } Block
    uint32_t mBufferMask = 0;       // 선언한 [[buffer(n)]] 번호(비트 n)
    uint32_t mThreadgroupMask = 0;  // 선언한 [[threadgroup(n)]] 번호(비트 n)
    // 생성 중에 형식 표를 늘리면 다른 형식 참조가 무효가 될 수 있어, 쓰는 uint 형식을 처음에 한 번 등록한다.
    ir::TypeId mUint = 0;
    ir::TypeId mUint2 = 0;
    ir::TypeId mUint3 = 0;
};

ir::TypeId Generator::operandType(const ir::ValueRef &ref) const
{
    switch (ref.kind) {
    case ir::ValueKind::Constant: return mModule.constants.at(ref.index).type;
    case ir::ValueKind::Instruction: return mFunction.instructions.at(ref.index).type;
    case ir::ValueKind::Argument: return mFunction.arguments.at(ref.index).type;
    case ir::ValueKind::None: break;
    }
    unsupported("operand kind");
}

const ir::Type &Generator::scalarOf(ir::TypeId id) const
{
    const ir::Type &t = irType(id);
    return t.kind == ir::TypeKind::Vector ? irType(t.element) : t;
}

uint32_t Generator::type(ir::TypeId id)
{
    const auto found = mTypes.find(id);
    if (found != mTypes.end()) {
        return found->second;
    }
    const ir::Type &t = irType(id);
    uint32_t result = 0;
    switch (t.kind) {
    case ir::TypeKind::Void:
    case ir::TypeKind::Bool:
    case ir::TypeKind::Int:
    case ir::TypeKind::Float:
        result = scalarType(t.kind, t.bits);
        break;
    case ir::TypeKind::Vector: {
        // Shader 기능에서 벡터 원소 수는 2·3·4만 된다(§2.16.1, Vector16 기능은 쓰지 않음).
        if (t.count < 2 || t.count > 4) {
            unsupported("vector of " + std::to_string(t.count) + " elements");
        }
        const uint32_t element = type(t.element);
        result = mWriter.newId();
        mWriter.emit(Section::TypesConstantsGlobals, Op::TypeVector, {result, element, static_cast<uint32_t>(t.count)});
        break;
    }
    case ir::TypeKind::Array: {
        if (t.count == 0 || t.count > UINT32_MAX) {
            unsupported("array of " + std::to_string(t.count) + " elements");
        }
        const uint32_t element = type(t.element);
        const uint32_t length = uintConstant32(static_cast<uint32_t>(t.count));
        result = mWriter.newId();
        mWriter.emit(Section::TypesConstantsGlobals, Op::TypeArray, {result, element, length});
        break;
    }
    case ir::TypeKind::Struct: {
        std::vector<uint32_t> operands;
        for (ir::TypeId field : t.fields) {
            operands.push_back(type(field));
        }
        result = mWriter.newId();
        std::vector<uint32_t> all = {result};
        all.insert(all.end(), operands.begin(), operands.end());
        mWriter.emitWords(Section::TypesConstantsGlobals, Op::TypeStruct, all);
        break;
    }
    case ir::TypeKind::Pointer:
        notImplemented("pointer types", "WI-12.006");
    case ir::TypeKind::Label:
    case ir::TypeKind::Unsupported:
        unsupported("type " + (t.name.empty() ? std::string("label") : t.name));
    }
    mTypes[id] = result;
    return result;
}

uint32_t Generator::scalarType(ir::TypeKind kind, uint32_t bits)
{
    const auto key = std::make_pair(kind, kind == ir::TypeKind::Int || kind == ir::TypeKind::Float ? bits : 0u);
    const auto found = mScalarTypes.find(key);
    if (found != mScalarTypes.end()) {
        return found->second;
    }
    const uint32_t result = mWriter.newId();
    switch (kind) {
    case ir::TypeKind::Void:
        mWriter.emit(Section::TypesConstantsGlobals, Op::TypeVoid, {result});
        break;
    case ir::TypeKind::Bool:
        mWriter.emit(Section::TypesConstantsGlobals, Op::TypeBool, {result});
        break;
    case ir::TypeKind::Int:
        if (bits == 8) {
            mCapabilities.insert(Capability::Int8);
        } else if (bits == 16) {
            mCapabilities.insert(Capability::Int16);
        } else if (bits == 64) {
            mCapabilities.insert(Capability::Int64);
        } else if (bits != 32) {
            unsupported("integer type i" + std::to_string(bits));
        }
        mWriter.emit(Section::TypesConstantsGlobals, Op::TypeInt, {result, bits, 0});
        break;
    case ir::TypeKind::Float:
        if (bits == 16) {
            mCapabilities.insert(Capability::Float16);
        } else if (bits == 64) {
            mCapabilities.insert(Capability::Float64);
        } else if (bits != 32) {
            unsupported("floating-point type of " + std::to_string(bits) + " bits");
        }
        mWriter.emit(Section::TypesConstantsGlobals, Op::TypeFloat, {result, bits});
        break;
    default:
        unsupported("scalar type");
    }
    mScalarTypes[key] = result;
    return result;
}

uint32_t Generator::uintConstant32(uint32_t value)
{
    const uint32_t result = mWriter.newId();
    mWriter.emit(Section::TypesConstantsGlobals, Op::Constant, {scalarType(ir::TypeKind::Int, 32), result, value});
    return result;
}

uint16_t halfBits(double value)
{
    // binary64 → binary16: 부호, 지수(바이어스 15), 가수 10비트. 가장 가까운 짝수로 반올림하고 넘치면 무한대.
    uint64_t bits = 0;
    std::memcpy(&bits, &value, sizeof bits);
    const uint16_t sign = static_cast<uint16_t>((bits >> 48) & 0x8000);
    if (std::isnan(value)) {
        return static_cast<uint16_t>(sign | 0x7E00);
    }
    const double magnitude = std::fabs(value);
    if (magnitude == 0.0) {
        return sign;
    }
    if (magnitude >= 65520.0) {  // 65504보다 크고 반올림하면 넘침
        return static_cast<uint16_t>(sign | 0x7C00);
    }
    int exponent = 0;
    std::frexp(magnitude, &exponent);  // magnitude = m * 2^exponent, m ∈ [0.5, 1)
    int halfExponent = exponent - 1 + 15;
    if (halfExponent <= 0) {
        // 비정규수: 2^-24 단위로 반올림
        const double scaled = std::nearbyint(magnitude * 16777216.0);
        return static_cast<uint16_t>(sign | static_cast<uint16_t>(scaled));
    }
    double mantissa = std::nearbyint((magnitude / std::ldexp(1.0, exponent - 1) - 1.0) * 1024.0);
    if (mantissa >= 1024.0) {
        mantissa = 0;
        ++halfExponent;
    }
    if (halfExponent >= 31) {
        return static_cast<uint16_t>(sign | 0x7C00);
    }
    return static_cast<uint16_t>(sign | (halfExponent << 10) | static_cast<uint16_t>(mantissa));
}

uint32_t Generator::constant(uint32_t index)
{
    const auto found = mConstants.find(index);
    if (found != mConstants.end()) {
        return found->second;
    }
    const ir::Constant &c = mModule.constants.at(index);
    if (c.kind == ir::ConstantKind::Global) {
        // 전역 변수는 상수 샘플러(loadSampler)로만 쓴다. 상수 배열 등의 읽기는 아직 없다.
        unsupported("use of global variable '" + c.text + "'");
    }
    const ir::Type &t = irType(c.type);
    const uint32_t typeId = type(c.type);
    uint32_t result = 0;
    switch (c.kind) {
    case ir::ConstantKind::Int:
        if (t.kind == ir::TypeKind::Bool) {
            result = boolConstant(c.type, c.intBits != 0);
        } else {
            result = scalarIntConstant(c.type, c.intBits);
        }
        break;
    case ir::ConstantKind::Float: {
        result = mWriter.newId();
        if (t.bits == 64) {
            uint64_t bits = 0;
            std::memcpy(&bits, &c.floatValue, sizeof bits);
            mWriter.emit(Section::TypesConstantsGlobals, Op::Constant,
                         {typeId, result, static_cast<uint32_t>(bits), static_cast<uint32_t>(bits >> 32)});
        } else if (t.bits == 32) {
            const float single = static_cast<float>(c.floatValue);
            uint32_t bits = 0;
            std::memcpy(&bits, &single, sizeof bits);
            mWriter.emit(Section::TypesConstantsGlobals, Op::Constant, {typeId, result, bits});
        } else {
            mWriter.emit(Section::TypesConstantsGlobals, Op::Constant, {typeId, result, halfBits(c.floatValue)});
        }
        break;
    }
    case ir::ConstantKind::Undef:
    case ir::ConstantKind::Poison:
        // poison도 undef로 둔다. 둘 다 "아무 값이나 되는" 값이고 SPIR-V에는 OpUndef만 있다.
        result = mWriter.newId();
        mWriter.emit(Section::TypesConstantsGlobals, Op::Undef, {typeId, result});
        break;
    case ir::ConstantKind::ZeroAggregate:
    case ir::ConstantKind::Null:
        result = mWriter.newId();
        mWriter.emit(Section::TypesConstantsGlobals, Op::ConstantNull, {typeId, result});
        break;
    case ir::ConstantKind::Aggregate: {
        // 원소 형식이 집합 형식과 맞는지 본다. 망가진 비트코드에서 맞지 않는 상수가 나올 수 있고(무작위 입력 시험,
        // WI-15.005), 그대로 옮기면 잘못된 SPIR-V가 된다(REQ-101 v2.9).
        const size_t expectedCount = t.kind == ir::TypeKind::Struct ? t.fields.size() : static_cast<size_t>(t.count);
        if ((t.kind != ir::TypeKind::Vector && t.kind != ir::TypeKind::Array && t.kind != ir::TypeKind::Struct) ||
            c.elements.size() != expectedCount) {
            unsupported("malformed aggregate constant of type " + typeName(c.type));
        }
        for (size_t k = 0; k < c.elements.size(); ++k) {
            const ir::TypeId elementType = t.kind == ir::TypeKind::Struct ? t.fields[k] : t.element;
            if (mModule.constants.at(c.elements[k]).type != elementType) {
                unsupported("malformed aggregate constant of type " + typeName(c.type));
            }
        }
        std::vector<uint32_t> operands = {typeId, 0};
        for (uint32_t element : c.elements) {
            operands.push_back(constant(element));
        }
        result = mWriter.newId();
        operands[1] = result;
        mWriter.emitWords(Section::TypesConstantsGlobals, Op::ConstantComposite, operands);
        break;
    }
    case ir::ConstantKind::Global:
    case ir::ConstantKind::Unsupported:
        unsupported("constant " + c.text);
    }
    mConstants[index] = result;
    return result;
}

uint32_t Generator::scalarIntConstant(ir::TypeId typeId, uint64_t value)
{
    const auto key = std::make_pair(typeId, value);
    const auto found = mScalarConstants.find(key);
    if (found != mScalarConstants.end()) {
        return found->second;
    }
    const ir::Type &t = irType(typeId);
    const uint32_t typeSpv = type(typeId);
    const uint32_t result = mWriter.newId();
    if (t.bits == 64) {
        mWriter.emit(Section::TypesConstantsGlobals, Op::Constant,
                     {typeSpv, result, static_cast<uint32_t>(value), static_cast<uint32_t>(value >> 32)});
    } else {
        // 32비트보다 좁은 부호 없는 정수는 상위 비트를 0으로 둔다(§2.2.1 리터럴).
        const uint64_t mask = t.bits >= 32 ? 0xFFFFFFFFull : ((1ull << t.bits) - 1);
        mWriter.emit(Section::TypesConstantsGlobals, Op::Constant, {typeSpv, result, static_cast<uint32_t>(value & mask)});
    }
    mScalarConstants[key] = result;
    return result;
}

uint32_t Generator::boolConstant(ir::TypeId typeId, bool value)
{
    const auto key = std::make_pair(typeId, value ? 1 : 0);
    const auto found = mBoolConstants.find(key);
    if (found != mBoolConstants.end()) {
        return found->second;
    }
    const ir::Type &t = irType(typeId);
    uint32_t result = 0;
    if (t.kind == ir::TypeKind::Vector) {
        const uint32_t element = boolConstant(t.element, value);
        std::vector<uint32_t> operands = {type(typeId), 0};
        operands.insert(operands.end(), t.count, element);
        result = mWriter.newId();
        operands[1] = result;
        mWriter.emitWords(Section::TypesConstantsGlobals, Op::ConstantComposite, operands);
    } else {
        result = mWriter.newId();
        mWriter.emit(Section::TypesConstantsGlobals, value ? Op::ConstantTrue : Op::ConstantFalse, {type(typeId), result});
    }
    mBoolConstants[key] = result;
    return result;
}

// 같은 값을 모든 원소에 담은 상수(스칼라면 그 값). 정수 형식이면 intValue, 실수면 floatValue를 쓴다.
uint32_t Generator::splatConstant(ir::TypeId typeId, uint64_t intValue, double floatValue)
{
    const ir::Type &t = irType(typeId);
    if (t.kind == ir::TypeKind::Vector) {
        const uint32_t element = splatConstant(t.element, intValue, floatValue);
        std::vector<uint32_t> operands = {type(typeId), 0};
        operands.insert(operands.end(), t.count, element);
        const uint32_t result = mWriter.newId();
        operands[1] = result;
        mWriter.emitWords(Section::TypesConstantsGlobals, Op::ConstantComposite, operands);
        return result;
    }
    if (t.kind == ir::TypeKind::Float) {
        // 합성 상수는 표에 없으므로 바로 기록한다(같은 값이 여러 번 생길 수 있으나 의미는 같다).
        const uint32_t result = mWriter.newId();
        if (t.bits == 64) {
            uint64_t bits = 0;
            std::memcpy(&bits, &floatValue, sizeof bits);
            mWriter.emit(Section::TypesConstantsGlobals, Op::Constant,
                         {type(typeId), result, static_cast<uint32_t>(bits), static_cast<uint32_t>(bits >> 32)});
        } else if (t.bits == 32) {
            const float single = static_cast<float>(floatValue);
            uint32_t bits = 0;
            std::memcpy(&bits, &single, sizeof bits);
            mWriter.emit(Section::TypesConstantsGlobals, Op::Constant, {type(typeId), result, bits});
        } else {
            mWriter.emit(Section::TypesConstantsGlobals, Op::Constant, {type(typeId), result, halfBits(floatValue)});
        }
        return result;
    }
    return scalarIntConstant(typeId, intValue);
}

uint32_t Generator::value(const ir::ValueRef &ref)
{
    switch (ref.kind) {
    case ir::ValueKind::Constant:
        return constant(ref.index);
    case ir::ValueKind::Instruction: {
        if (mPairValues.count(ref.index) != 0) {
            unsupported("use of a whole texture call result (only extractvalue is supported)");
        }
        const uint32_t id = ref.index < mResults.size() ? mResults[ref.index] : 0;
        if (id == 0) {
            unsupported("use of a value without a result");
        }
        return id;
    }
    case ir::ValueKind::Argument: {
        const uint32_t id = ref.index < mArgumentValues.size() ? mArgumentValues[ref.index] : 0;
        if (id == 0) {
            unsupported("use of buffer argument '" + mFunction.arguments.at(ref.index).name + "' as a value");
        }
        return id;
    }
    case ir::ValueKind::None:
        break;
    }
    unsupported("operand kind");
}

void Generator::emitBinary(const ir::Instruction &in, uint32_t result)
{
    const uint32_t resultType = type(in.type);
    const uint32_t a = value(in.operands.at(0));
    const uint32_t b = value(in.operands.at(1));
    const bool isBool = isBoolTyped(in.type);
    Op opcode = Op::IAdd;
    switch (in.opcode) {
    case ir::Opcode::Add: opcode = Op::IAdd; break;
    case ir::Opcode::Sub: opcode = Op::ISub; break;
    case ir::Opcode::Mul: opcode = Op::IMul; break;
    case ir::Opcode::UDiv: opcode = Op::UDiv; break;
    case ir::Opcode::SDiv: opcode = Op::SDiv; break;
    case ir::Opcode::URem: opcode = Op::UMod; break;
    case ir::Opcode::SRem: opcode = Op::SRem; break;  // 둘 다 나눠지는 수의 부호를 따른다
    case ir::Opcode::Shl: opcode = Op::ShiftLeftLogical; break;
    case ir::Opcode::LShr: opcode = Op::ShiftRightLogical; break;
    case ir::Opcode::AShr: opcode = Op::ShiftRightArithmetic; break;
    case ir::Opcode::And: opcode = isBool ? Op::LogicalAnd : Op::BitwiseAnd; break;
    case ir::Opcode::Or: opcode = isBool ? Op::LogicalOr : Op::BitwiseOr; break;
    case ir::Opcode::Xor: opcode = isBool ? Op::LogicalNotEqual : Op::BitwiseXor; break;
    case ir::Opcode::FAdd: opcode = Op::FAdd; break;
    case ir::Opcode::FSub: opcode = Op::FSub; break;
    case ir::Opcode::FMul: opcode = Op::FMul; break;
    case ir::Opcode::FDiv: opcode = Op::FDiv; break;
    case ir::Opcode::FRem: opcode = Op::FRem; break;  // LLVM frem과 OpFRem 모두 나눠지는 수의 부호
    default: unsupported(in.opcodeName);
    }
    const bool logical = in.opcode == ir::Opcode::And || in.opcode == ir::Opcode::Or || in.opcode == ir::Opcode::Xor;
    if (isBool && !logical) {
        unsupported(in.opcodeName + " on i1");
    }
    op(opcode, {resultType, result, a, b});
}

void Generator::emitCompare(const ir::Instruction &in, uint32_t result)
{
    const uint32_t resultType = type(in.type);
    const uint32_t a = value(in.operands.at(0));
    const uint32_t b = value(in.operands.at(1));
    using P = ir::Predicate;
    if (in.opcode == ir::Opcode::ICmp) {
        if (isBoolTyped(operandType(in.operands.at(0)))) {
            // i1 비교는 논리 명령으로(정수 비교 명령은 bool을 받지 않음)
            if (in.predicate == P::IcmpEq || in.predicate == P::IcmpNe) {
                op(in.predicate == P::IcmpEq ? Op::LogicalEqual : Op::LogicalNotEqual, {resultType, result, a, b});
                return;
            }
            unsupported("ordered icmp on i1");
        }
        Op opcode = Op::IEqual;
        switch (in.predicate) {
        case P::IcmpEq: opcode = Op::IEqual; break;
        case P::IcmpNe: opcode = Op::INotEqual; break;
        case P::IcmpUgt: opcode = Op::UGreaterThan; break;
        case P::IcmpUge: opcode = Op::UGreaterThanEqual; break;
        case P::IcmpUlt: opcode = Op::ULessThan; break;
        case P::IcmpUle: opcode = Op::ULessThanEqual; break;
        case P::IcmpSgt: opcode = Op::SGreaterThan; break;
        case P::IcmpSge: opcode = Op::SGreaterThanEqual; break;
        case P::IcmpSlt: opcode = Op::SLessThan; break;
        case P::IcmpSle: opcode = Op::SLessThanEqual; break;
        default: unsupported("icmp predicate " + std::to_string(static_cast<uint32_t>(in.predicate)));
        }
        op(opcode, {resultType, result, a, b});
        return;
    }
    // fcmp: false·true는 상수, ord·uno는 NaN 검사로 만든다(OpOrdered·OpUnordered는 Kernel 기능 전용).
    switch (in.predicate) {
    case P::FcmpFalse:
    case P::FcmpTrue: {
        // 결과 id를 상수와 같게 쓸 수 없으므로, 상수를 고른 OpSelect로 결과를 만든다.
        const uint32_t constantValue = boolConstant(in.type, in.predicate == P::FcmpTrue);
        op(Op::Select, {resultType, result, constantValue, constantValue, constantValue});
        return;
    }
    case P::FcmpOrd:
    case P::FcmpUno: {
        const uint32_t nanA = mWriter.newId();
        const uint32_t nanB = mWriter.newId();
        op(Op::IsNan, {resultType, nanA, a});
        op(Op::IsNan, {resultType, nanB, b});
        if (in.predicate == P::FcmpUno) {
            op(Op::LogicalOr, {resultType, result, nanA, nanB});
        } else {
            const uint32_t either = mWriter.newId();
            op(Op::LogicalOr, {resultType, either, nanA, nanB});
            op(Op::LogicalNot, {resultType, result, either});
        }
        return;
    }
    default:
        break;
    }
    Op opcode = Op::FOrdEqual;
    switch (in.predicate) {
    case P::FcmpOeq: opcode = Op::FOrdEqual; break;
    case P::FcmpOgt: opcode = Op::FOrdGreaterThan; break;
    case P::FcmpOge: opcode = Op::FOrdGreaterThanEqual; break;
    case P::FcmpOlt: opcode = Op::FOrdLessThan; break;
    case P::FcmpOle: opcode = Op::FOrdLessThanEqual; break;
    case P::FcmpOne: opcode = Op::FOrdNotEqual; break;
    case P::FcmpUeq: opcode = Op::FUnordEqual; break;
    case P::FcmpUgt: opcode = Op::FUnordGreaterThan; break;
    case P::FcmpUge: opcode = Op::FUnordGreaterThanEqual; break;
    case P::FcmpUlt: opcode = Op::FUnordLessThan; break;
    case P::FcmpUle: opcode = Op::FUnordLessThanEqual; break;
    case P::FcmpUne: opcode = Op::FUnordNotEqual; break;
    default: unsupported("fcmp predicate " + std::to_string(static_cast<uint32_t>(in.predicate)));
    }
    op(opcode, {resultType, result, a, b});
}

// SPIR-V에 없는 너비의 정수(i3·i4 등)인지. macOS 13 컴파일러가 switch (a & 15)를 trunc i32 → i4, switch i4로 만든다
// (WI-28.009, METAL-ANALYSIS MA-124).
bool Generator::isOddWidthInt(ir::TypeId typeId) const
{
    const ir::Type &t = irType(typeId);
    return t.kind == ir::TypeKind::Int && t.bits > 1 && t.bits < 32 && t.bits != 8 && t.bits != 16;
}

void Generator::emitConversion(const ir::Instruction &in, uint32_t result)
{
    if (in.opcode == ir::Opcode::Trunc && isOddWidthInt(in.type)) {
        // 같은 너비의 정수 형식 대신 원래 형식(32비트 이하)에 낮은 비트만 남긴다. 이 값은 switch 선택 값으로만 쓸 수 있다
        // (다른 명령은 형식을 만들다 i<n>을 받지 않는 기능으로 끝남). switch는 경우 값도 같은 너비로 잘라 비교한다.
        const ir::TypeId sourceTypeId = operandType(in.operands.at(0));
        const ir::Type &source = irType(sourceTypeId);
        if (source.kind != ir::TypeKind::Int || source.bits > 32) {
            unsupported("trunc to i" + std::to_string(irType(in.type).bits) + " from a value wider than 32 bits");
        }
        const uint64_t mask = (uint64_t{1} << irType(in.type).bits) - 1;
        op(Op::BitwiseAnd, {type(sourceTypeId), result, value(in.operands[0]), splatConstant(sourceTypeId, mask, 0)});
        return;
    }
    const uint32_t resultType = type(in.type);
    const ir::TypeId sourceTypeId = operandType(in.operands.at(0));
    const uint32_t source = value(in.operands.at(0));
    const bool fromBool = isBoolTyped(sourceTypeId);
    const bool toBool = isBoolTyped(in.type);
    switch (in.opcode) {
    case ir::Opcode::ZExt:
    case ir::Opcode::SExt:
        if (fromBool) {
            // i1 → 정수: 참이면 1(zext) 또는 모든 비트 1(sext)
            const uint64_t ones = in.opcode == ir::Opcode::ZExt ? 1 : ~0ull;
            op(Op::Select, {resultType, result, source, splatConstant(in.type, ones, 0), splatConstant(in.type, 0, 0)});
        } else {
            op(in.opcode == ir::Opcode::ZExt ? Op::UConvert : Op::SConvert, {resultType, result, source});
        }
        return;
    case ir::Opcode::Trunc:
        if (toBool) {
            // 정수 → i1: 가장 낮은 비트
            const uint32_t sourceType = type(sourceTypeId);
            const uint32_t low = mWriter.newId();
            op(Op::BitwiseAnd, {sourceType, low, source, splatConstant(sourceTypeId, 1, 0)});
            op(Op::INotEqual, {resultType, result, low, splatConstant(sourceTypeId, 0, 0)});
        } else {
            op(Op::UConvert, {resultType, result, source});
        }
        return;
    case ir::Opcode::UIToFP:
    case ir::Opcode::SIToFP:
        if (fromBool) {
            const double one = in.opcode == ir::Opcode::UIToFP ? 1.0 : -1.0;
            op(Op::Select, {resultType, result, source, splatConstant(in.type, 0, one), splatConstant(in.type, 0, 0.0)});
        } else {
            op(in.opcode == ir::Opcode::UIToFP ? Op::ConvertUToF : Op::ConvertSToF, {resultType, result, source});
        }
        return;
    case ir::Opcode::FPToUI:
    case ir::Opcode::FPToSI:
        if (toBool) {
            unsupported(in.opcodeName + " to i1");
        }
        op(in.opcode == ir::Opcode::FPToUI ? Op::ConvertFToU : Op::ConvertFToS, {resultType, result, source});
        return;
    case ir::Opcode::FPExt:
    case ir::Opcode::FPTrunc:
        op(Op::FConvert, {resultType, result, source});
        return;
    case ir::Opcode::BitCast:
        if (fromBool || toBool) {
            unsupported("bitcast involving i1");
        }
        op(Op::Bitcast, {resultType, result, source});
        return;
    default:
        unsupported(in.opcodeName);
    }
}

void Generator::emitInstruction(const ir::Instruction &in, uint32_t index)
{
    const uint32_t result = mResults.at(index);
    switch (in.opcode) {
    case ir::Opcode::Add: case ir::Opcode::Sub: case ir::Opcode::Mul: case ir::Opcode::UDiv: case ir::Opcode::SDiv:
    case ir::Opcode::URem: case ir::Opcode::SRem: case ir::Opcode::Shl: case ir::Opcode::LShr: case ir::Opcode::AShr:
    case ir::Opcode::And: case ir::Opcode::Or: case ir::Opcode::Xor: case ir::Opcode::FAdd: case ir::Opcode::FSub:
    case ir::Opcode::FMul: case ir::Opcode::FDiv: case ir::Opcode::FRem:
        emitBinary(in, result);
        break;
    case ir::Opcode::FNeg:
        op(Op::FNegate, {type(in.type), result, value(in.operands.at(0))});
        break;
    case ir::Opcode::Freeze:
        // Metal 컴파일러가 shuffle 레인 번호 계산 뒤에 남긴다(WI-27.003). 우리 값에는 poison이 없어 그대로 넘긴다.
        if (irType(in.type).kind == ir::TypeKind::Pointer) {
            mPointers[index] = pointerOf(in.operands.at(0));
            break;
        }
        op(Op::CopyObject, {type(in.type), result, value(in.operands.at(0))});
        break;
    case ir::Opcode::ICmp:
    case ir::Opcode::FCmp:
        emitCompare(in, result);
        break;
    case ir::Opcode::Select:
        if (irType(in.type).kind == ir::TypeKind::Pointer) {
            unsupported("select of pointers");
        }
        op(Op::Select, {type(in.type), result, value(in.operands.at(0)), value(in.operands.at(1)), value(in.operands.at(2))});
        break;
    case ir::Opcode::ZExt: case ir::Opcode::SExt: case ir::Opcode::Trunc: case ir::Opcode::FPToUI: case ir::Opcode::FPToSI:
    case ir::Opcode::UIToFP: case ir::Opcode::SIToFP: case ir::Opcode::FPExt: case ir::Opcode::FPTrunc: case ir::Opcode::BitCast:
        if (in.opcode == ir::Opcode::BitCast && irType(in.type).kind == ir::TypeKind::Pointer) {
            // 같은 주소 공간의 포인터 bitcast(불투명 포인터에서는 아무 일도 하지 않음, QuartzCore 정점 함수, WI-16.003):
            // 기준 메모리와 오프셋을 그대로 넘긴다.
            if (irType(operandType(in.operands.at(0))).addressSpace != irType(in.type).addressSpace) {
                unsupported("bitcast between pointer address spaces");
            }
            mPointers[index] = pointerOf(in.operands[0]);
            break;
        }
        emitConversion(in, result);
        break;
    case ir::Opcode::ExtractElement: {
        const ir::ValueRef &indexRef = in.operands.at(1);
        if (indexRef.kind == ir::ValueKind::Constant && mModule.constants.at(indexRef.index).kind == ir::ConstantKind::Int) {
            const uint64_t lane = mModule.constants.at(indexRef.index).intBits;
            op(Op::CompositeExtract, {type(in.type), result, value(in.operands.at(0)), static_cast<uint32_t>(lane)});
        } else {
            op(Op::VectorExtractDynamic, {type(in.type), result, value(in.operands.at(0)), value(indexRef)});
        }
        break;
    }
    case ir::Opcode::InsertElement: {
        const ir::ValueRef &indexRef = in.operands.at(2);
        if (indexRef.kind == ir::ValueKind::Constant && mModule.constants.at(indexRef.index).kind == ir::ConstantKind::Int) {
            const uint64_t lane = mModule.constants.at(indexRef.index).intBits;
            op(Op::CompositeInsert,
               {type(in.type), result, value(in.operands.at(1)), value(in.operands.at(0)), static_cast<uint32_t>(lane)});
        } else {
            op(Op::VectorInsertDynamic,
               {type(in.type), result, value(in.operands.at(0)), value(in.operands.at(1)), value(indexRef)});
        }
        break;
    }
    case ir::Opcode::ShuffleVector: {
        std::vector<uint32_t> operands = {type(in.type), result, value(in.operands.at(0)), value(in.operands.at(1))};
        operands.insert(operands.end(), in.indices.begin(), in.indices.end());
        mWriter.emitWords(Section::Functions, Op::VectorShuffle, operands);
        break;
    }
    case ir::Opcode::ExtractValue: {
        const ir::ValueRef &source = in.operands.at(0);
        if (source.kind == ir::ValueKind::Instruction && mPairValues.count(source.index) != 0) {
            // 텍스처 호출의 {값, 상주 여부}. 상주 여부(sparse)는 늘 1(상주)이다.
            if (in.indices == std::vector<uint32_t>{0}) {
                op(Op::CopyObject, {type(in.type), result, mPairValues.at(source.index)});
            } else if (in.indices == std::vector<uint32_t>{1}) {
                op(Op::CopyObject, {type(in.type), result, scalarIntConstant(in.type, 1)});
            } else {
                unsupported("extractvalue from a texture call result");
            }
            break;
        }
        std::vector<uint32_t> operands = {type(in.type), result, value(source)};
        operands.insert(operands.end(), in.indices.begin(), in.indices.end());
        mWriter.emitWords(Section::Functions, Op::CompositeExtract, operands);
        break;
    }
    case ir::Opcode::InsertValue: {
        std::vector<uint32_t> operands = {type(in.type), result, value(in.operands.at(1)), value(in.operands.at(0))};
        operands.insert(operands.end(), in.indices.begin(), in.indices.end());
        mWriter.emitWords(Section::Functions, Op::CompositeInsert, operands);
        break;
    }
    case ir::Opcode::Ret:
        if (!in.operands.empty()) {
            if (!graphics()) {
                unsupported("ret with a value");
            }
            emitOutputStores(in.operands[0]);
        } else if (graphics() && !mFunction.outputs.empty()) {
            unsupported("ret without a value from a function with outputs");
        }
        op(Op::Return, {});
        break;
    case ir::Opcode::Phi: {
        if (irType(in.type).kind == ir::TypeKind::Pointer) {
            unsupported("phi of pointers");
        }
        // 도달할 수 없는 블록에서 오는 값은 뺀다(그 블록은 내보내지 않음).
        std::vector<uint32_t> operands = {type(in.type), result};
        for (size_t i = 0; i < in.operands.size(); ++i) {
            const uint32_t from = in.blocks.at(i);
            if (mEmitted.at(from) != 0) {
                operands.push_back(value(in.operands[i]));
                operands.push_back(mLabels.at(from));
            }
        }
        mWriter.emitWords(Section::Functions, Op::Phi, operands);
        break;
    }
    case ir::Opcode::Br:
    case ir::Opcode::Switch:
        emitBranch(in);
        break;
    case ir::Opcode::Unreachable:
        op(Op::Unreachable, {});
        break;
    case ir::Opcode::Load:
        emitLoad(in, result);
        break;
    case ir::Opcode::Store:
        emitStore(in);
        break;
    case ir::Opcode::GetElementPtr:
        emitGetElementPtr(in, index);
        break;
    case ir::Opcode::Alloca:
        mPointers[index] = {mAllocaBase.at(index), {}};  // 변수는 setupLocalVariables가 만들었다
        break;
    case ir::Opcode::Call:
        emitCall(in, index);
        break;
    case ir::Opcode::Unsupported:
        unsupported("instruction '" + in.opcodeName + "'");
    }
}

// 분기 앞에 구조화 정보에 따라 합류 명령을 둔다(§2.11: 합류 명령은 머리 블록의 분기 바로 앞).
void Generator::emitBranch(const ir::Instruction &in)
{
    const BlockStructure &structure = mStructure.blocks.at(mCurrentBlock);
    constexpr uint32_t kControlNone = 0;
    if (structure.kind == MergeKind::Loop) {
        op(Op::LoopMerge, {mLabels.at(structure.mergeBlock), mLabels.at(structure.continueBlock), kControlNone});
    } else if (structure.kind == MergeKind::Selection) {
        op(Op::SelectionMerge, {mLabels.at(structure.mergeBlock), kControlNone});
    }
    if (in.opcode == ir::Opcode::Switch) {
        emitSwitch(in);
    } else if (in.blocks.size() == 1) {
        op(Op::Branch, {mLabels.at(in.blocks[0])});
    } else if (in.blocks.size() == 2 && in.operands.size() == 1) {
        op(Op::BranchConditional, {value(in.operands[0]), mLabels.at(in.blocks[0]), mLabels.at(in.blocks[1])});
    } else {
        unsupported("br with " + std::to_string(in.blocks.size()) + " targets");
    }
}

// OpSwitch 선택 값 기본 [경우 값 대상]... 경우 값 리터럴은 선택 값 형식의 너비를 따른다(32비트 이하는 한 단어, 64비트는
// 낮은 단어가 먼저, SPIR-V §2.2.1). 정수 형식은 부호 없음으로 내보내므로 너비 밖의 비트는 0이다.
void Generator::emitSwitch(const ir::Instruction &in)
{
    const ir::Type &selectorType = irType(operandType(in.operands.at(0)));
    if (selectorType.kind != ir::TypeKind::Int) {
        unsupported("switch on a non-integer value");
    }
    const uint32_t bits = selectorType.bits;
    // 홀수 너비 선택 값은 emitConversion이 원래 정수 형식(32비트 이하)에 낮은 비트만 남긴 값이다. 경우 값 리터럴도 그 너비로
    // 잘라(부호 있는 i4 -4 → 12) 32비트 한 단어로 쓴다.
    if (isOddWidthInt(operandType(in.operands[0])) &&
        (in.operands[0].kind != ir::ValueKind::Instruction || mFunction.instructions.at(in.operands[0].index).opcode != ir::Opcode::Trunc)) {
        unsupported("switch on an i" + std::to_string(bits) + " value that is not a trunc result");
    }
    std::vector<uint32_t> operands = {value(in.operands[0]), mLabels.at(in.blocks.at(0))};
    for (size_t i = 1; i < in.operands.size(); ++i) {
        const ir::ValueRef &caseValue = in.operands[i];
        if (caseValue.kind != ir::ValueKind::Constant || mModule.constants.at(caseValue.index).kind != ir::ConstantKind::Int) {
            unsupported("switch case value that is not an integer constant");
        }
        const uint64_t literal = mModule.constants[caseValue.index].intBits & (bits >= 64 ? ~0ull : ((1ull << bits) - 1));
        operands.push_back(static_cast<uint32_t>(literal));
        if (bits > 32) {
            operands.push_back(static_cast<uint32_t>(literal >> 32));
        }
        operands.push_back(mLabels.at(in.blocks.at(i)));
    }
    mWriter.emitWords(Section::Functions, Op::Switch, operands);
}

// ---------------------------------------------------------------- 커널 인자 (WI-12.006)

uint32_t Generator::uintId(uint64_t value)
{
    const uint64_t key = value & 0xFFFFFFFFull;
    const auto found = mUintConstants.find(key);
    if (found != mUintConstants.end()) {
        return found->second;
    }
    const uint32_t result = mWriter.newId();
    mWriter.emit(Section::TypesConstantsGlobals, Op::Constant, {wordType(), result, static_cast<uint32_t>(key)});
    mUintConstants[key] = result;
    return result;
}

uint32_t Generator::pointerType(StorageClass storage, uint32_t pointee)
{
    const auto key = std::make_pair(storage, pointee);
    const auto found = mPointerTypes.find(key);
    if (found != mPointerTypes.end()) {
        return found->second;
    }
    const uint32_t result = mWriter.newId();
    mWriter.emit(Section::TypesConstantsGlobals, Op::TypePointer, {result, static_cast<uint32_t>(storage), pointee});
    mPointerTypes[key] = result;
    return result;
}

void Generator::decorate(uint32_t target, Decoration decoration, std::initializer_list<uint32_t> extra)
{
    std::vector<uint32_t> operands = {target, static_cast<uint32_t>(decoration)};
    operands.insert(operands.end(), extra.begin(), extra.end());
    mWriter.emitWords(Section::Annotations, Op::Decorate, operands);
}

uint32_t Generator::builtinInput(BuiltIn builtIn)
{
    const auto found = mBuiltinInputs.find(builtIn);
    if (found != mBuiltinInputs.end()) {
        return found->second;
    }
    const uint32_t vectorType = type(mUint3);
    const uint32_t variable = mWriter.newId();
    mWriter.emit(Section::TypesConstantsGlobals, Op::Variable,
                 {pointerType(StorageClass::Input, vectorType), variable, static_cast<uint32_t>(StorageClass::Input)});
    decorate(variable, Decoration::BuiltIn, {static_cast<uint32_t>(builtIn)});
    mInterface.push_back(variable);
    mBuiltinInputs[builtIn] = variable;
    return variable;
}

// SpecId 0·1·2의 uint 세 개를 묶은 spec 상수 합성. WorkgroupSize 내장 변수로 꾸민다.
uint32_t Generator::workgroupSize()
{
    if (mWorkgroupSize != 0) {
        return mWorkgroupSize;
    }
    const uint32_t vectorType = type(mUint3);
    std::vector<uint32_t> composite = {vectorType, 0};
    for (uint32_t axis = 0; axis < 3; ++axis) {
        const uint32_t component = mWriter.newId();
        mWriter.emit(Section::TypesConstantsGlobals, Op::SpecConstant, {wordType(), component, kDefaultLocalSize});
        decorate(component, Decoration::SpecId, {kLocalSizeSpecIdX + axis});
        composite.push_back(component);
    }
    mWorkgroupSize = mWriter.newId();
    composite[1] = mWorkgroupSize;
    mWriter.emitWords(Section::TypesConstantsGlobals, Op::SpecConstantComposite, composite);
    decorate(mWorkgroupSize, Decoration::BuiltIn, {static_cast<uint32_t>(BuiltIn::WorkgroupSize)});
    return mWorkgroupSize;
}

// 인자마다 SPIR-V 전역 변수를 만든다. 대응은 METAL-DESIGN §5.3 표.
void Generator::setupArguments()
{
    if (!graphics()) {
        workgroupSize();  // 인자가 없어도 threadgroup 크기는 spec 상수로 바꿀 수 있어야 한다
    }
    const uint32_t descriptorSet = mFunction.stage == ir::Stage::Fragment ? kFragmentDescriptorSet
                                   : mFunction.stage == ir::Stage::Vertex ? kVertexDescriptorSet
                                                                          : kComputeDescriptorSet;
    mArgumentValues.assign(mFunction.arguments.size(), 0);
    std::set<uint32_t> bindings;
    std::set<uint32_t> threadgroupSlots;
    for (uint32_t i = 0; i < mFunction.arguments.size(); ++i) {
        const ir::Argument &arg = mFunction.arguments[i];
        const std::string label = std::string(graphics() ? "argument '" : "kernel argument '") + arg.name + "'";
        switch (arg.role) {
        case ir::ArgumentRole::Buffer: {
            if (irType(arg.type).kind != ir::TypeKind::Pointer || !arg.locationIndex) {
                unsupported(label + " (buffer without a pointer type or location)");
            }
            const uint32_t slot = *arg.locationIndex;
            if (slot >= kMaxArgumentSlots) {
                unsupported(label + " (index " + std::to_string(slot) + ", the limit is " + std::to_string(kMaxArgumentSlots) + ")");
            }
            PointerBase base;
            base.name = arg.name;
            if (arg.addressSpace == 1 || arg.addressSpace == 2) {
                if (!bindings.insert(slot).second) {
                    unsupported(label + " (buffer index " + std::to_string(slot) + " used twice)");
                }
                mBufferMask |= 1u << slot;
                if (mBufferStruct == 0) {
                    const uint32_t runtimeArray = mWriter.newId();
                    mWriter.emit(Section::TypesConstantsGlobals, Op::TypeRuntimeArray, {runtimeArray, wordType()});
                    decorate(runtimeArray, Decoration::ArrayStride, {kWordBytes});
                    mBufferStruct = mWriter.newId();
                    mWriter.emit(Section::TypesConstantsGlobals, Op::TypeStruct, {mBufferStruct, runtimeArray});
                    decorate(mBufferStruct, Decoration::Block);
                    mWriter.emit(Section::Annotations, Op::MemberDecorate,
                                 {mBufferStruct, 0, static_cast<uint32_t>(Decoration::Offset), 0});
                }
                base.storage = StorageClass::StorageBuffer;
                base.variable = mWriter.newId();
                mWriter.emit(Section::TypesConstantsGlobals, Op::Variable,
                             {pointerType(StorageClass::StorageBuffer, mBufferStruct), base.variable,
                              static_cast<uint32_t>(StorageClass::StorageBuffer)});
                decorate(base.variable, Decoration::DescriptorSet, {descriptorSet});
                decorate(base.variable, Decoration::Binding, {slot});
                Binding binding;
                binding.binding = slot;
                binding.kind = BindingKind::Buffer;
                binding.index = slot;
                mBindings.push_back(binding);
                // constant 주소 공간은 늘 읽기 전용이다. 정점·조각에서는 읽기만 하는 장치 버퍼도 NonWritable로 꾸민다
                // (Vulkan: vertexPipelineStoresAndAtomics·fragmentStoresAndAtomics 없이 쓰려면 필요).
                if (arg.addressSpace == 2 || (graphics() && arg.access == ir::Access::Read)) {
                    decorate(base.variable, Decoration::NonWritable);
                }
            } else if (arg.addressSpace == 3 && !graphics()) {
                if (!threadgroupSlots.insert(slot).second) {
                    unsupported(label + " (threadgroup index " + std::to_string(slot) + " used twice)");
                }
                mThreadgroupMask |= 1u << slot;
                const uint32_t length = mWriter.newId();
                mWriter.emit(Section::TypesConstantsGlobals, Op::SpecConstant, {wordType(), length, kDefaultThreadgroupWords});
                decorate(length, Decoration::SpecId, {kThreadgroupSpecIdBase + slot});
                const uint32_t arrayType = mWriter.newId();
                mWriter.emit(Section::TypesConstantsGlobals, Op::TypeArray, {arrayType, wordType(), length});
                base.storage = StorageClass::Workgroup;
                base.variable = mWriter.newId();
                mWriter.emit(Section::TypesConstantsGlobals, Op::Variable,
                             {pointerType(StorageClass::Workgroup, arrayType), base.variable,
                              static_cast<uint32_t>(StorageClass::Workgroup)});
            } else {
                unsupported(label + " (address space " + std::to_string(arg.addressSpace) + ")");
            }
            mInterface.push_back(base.variable);
            mBases.push_back(base);
            mArgumentBase[i] = static_cast<uint32_t>(mBases.size() - 1);
            break;
        }
        case ir::ArgumentRole::ThreadPositionInGrid:
        case ir::ArgumentRole::ThreadPositionInThreadgroup:
        case ir::ArgumentRole::ThreadgroupPositionInGrid:
        case ir::ArgumentRole::ThreadgroupsPerGrid:
        case ir::ArgumentRole::ThreadsPerThreadgroup: {
            if (graphics()) {
                unsupported(label + " (" + ir::roleName(arg.role) + " outside a kernel)");
            }
            const BuiltIn builtIn = arg.role == ir::ArgumentRole::ThreadPositionInGrid          ? BuiltIn::GlobalInvocationId
                                    : arg.role == ir::ArgumentRole::ThreadPositionInThreadgroup ? BuiltIn::LocalInvocationId
                                    : arg.role == ir::ArgumentRole::ThreadgroupsPerGrid         ? BuiltIn::NumWorkgroups
                                                                                                : BuiltIn::WorkgroupId;
            // threads_per_threadgroup은 변수 없이 spec 상수에서 꺼낸다
            const uint32_t variable = arg.role == ir::ArgumentRole::ThreadsPerThreadgroup ? 0 : builtinInput(builtIn);
            mPendingArgumentLoads.push_back({i, variable, false, false});
            break;
        }
        case ir::ArgumentRole::ThreadIndexInThreadgroup: {
            // Metal thread_index_in_threadgroup = Vulkan LocalInvocationIndex(threadgroup 안의 1차원 번호, WI-16.003)
            if (graphics()) {
                unsupported(label + " (" + ir::roleName(arg.role) + " outside a kernel)");
            }
            const ir::Type &t = irType(arg.type);
            if (t.kind != ir::TypeKind::Int || (t.bits != 32 && t.bits != 16)) {
                unsupported(label + " of type " + typeName(arg.type), "expected uint or ushort");
            }
            // quadgroup_index_in_threadgroup(WI-27.003)도 같은 내장 변수를 쓰므로 하나만 만든다
            const uint32_t variable = subgroupBuiltinVariable(BuiltIn::LocalInvocationIndex);
            mPendingArgumentLoads.push_back({i, variable, true, t.bits == 16});
            break;
        }
        case ir::ArgumentRole::ThreadIndexInSimdgroup:
        case ir::ArgumentRole::SimdgroupIndexInThreadgroup:
        case ir::ArgumentRole::ThreadsPerSimdgroup:
        case ir::ArgumentRole::SimdgroupsPerThreadgroup:
        case ir::ArgumentRole::ThreadIndexInQuadgroup:
        case ir::ArgumentRole::QuadgroupIndexInThreadgroup:
        case ir::ArgumentRole::QuadgroupsPerThreadgroup: {
            // SIMD 그룹 = Vulkan subgroup(번들이 compute subgroup 크기를 32로 고정, WI-27.003). quad는 연속한 4스레드라
            // subgroup 안 번호 & 3, threadgroup 안 번호 >> 2로 만든다(subgroup 크기가 4의 배수).
            if (graphics()) {
                unsupported(label + " (" + ir::roleName(arg.role) + " outside a kernel)");
            }
            const ir::Type &t = irType(arg.type);
            if (t.kind != ir::TypeKind::Int || (t.bits != 32 && t.bits != 16)) {
                unsupported(label + " of type " + typeName(arg.type), "expected uint or ushort");
            }
            mCapabilities.insert(Capability::GroupNonUniform);
            BuiltIn builtIn = BuiltIn::SubgroupLocalInvocationId;
            uint32_t derive = 0;
            switch (arg.role) {
            case ir::ArgumentRole::SimdgroupIndexInThreadgroup: builtIn = BuiltIn::SubgroupId; break;
            case ir::ArgumentRole::ThreadsPerSimdgroup: builtIn = BuiltIn::SubgroupSize; break;
            case ir::ArgumentRole::SimdgroupsPerThreadgroup: builtIn = BuiltIn::NumSubgroups; break;
            case ir::ArgumentRole::ThreadIndexInQuadgroup: derive = 1; break;
            case ir::ArgumentRole::QuadgroupIndexInThreadgroup: builtIn = BuiltIn::LocalInvocationIndex; derive = 2; break;
            case ir::ArgumentRole::QuadgroupsPerThreadgroup: derive = 3; break;
            default: break;
            }
            uint32_t variable = 0;
            if (derive != 3) {
                variable = subgroupBuiltinVariable(builtIn);
            }
            mPendingArgumentLoads.push_back({i, variable, true, t.bits == 16, derive});
            break;
        }
        case ir::ArgumentRole::VertexId:
        case ir::ArgumentRole::InstanceId:
        case ir::ArgumentRole::BaseVertex:
        case ir::ArgumentRole::BaseInstance:
        case ir::ArgumentRole::VertexInput:
        case ir::ArgumentRole::FragmentPosition:
        case ir::ArgumentRole::FrontFacing:
        case ir::ArgumentRole::PointCoord:
        case ir::ArgumentRole::FragmentInput:
            setupGraphicsInput(i);
            break;
        case ir::ArgumentRole::Texture:
            setupTexture(i);
            break;
        case ir::ArgumentRole::Sampler:
            setupSampler(i);
            break;
        case ir::ArgumentRole::Other:
            unsupported(label + " (" + arg.attribute + ")");
        }
    }
}

// 내장 변수 인자의 값: uvec3에서 인자 형식(uint, uint2, uint3)에 맞게 꺼낸다.
void Generator::emitArgumentLoads()
{
    for (const auto &[index, variable, direct, narrow, derive] : mPendingArgumentLoads) {
        const ir::Argument &arg = mFunction.arguments.at(index);
        if (direct) {
            uint32_t loaded = mWriter.newId();
            const uint32_t uintType = type(mUint);
            if (derive == 3) {
                // quadgroups_per_threadgroup = threadgroup 스레드 수 / 4
                const uint32_t size = workgroupSize();
                uint32_t parts[3];
                for (uint32_t k = 0; k < 3; ++k) {
                    parts[k] = mWriter.newId();
                    op(Op::CompositeExtract, {uintType, parts[k], size, k});
                }
                const uint32_t xy = mWriter.newId();
                op(Op::IMul, {uintType, xy, parts[0], parts[1]});
                const uint32_t xyz = mWriter.newId();
                op(Op::IMul, {uintType, xyz, xy, parts[2]});
                op(Op::ShiftRightLogical, {uintType, loaded, xyz, uintId(2)});
            } else {
                op(Op::Load, {type(narrow || derive != 0 ? mUint : arg.type), loaded, variable});
                if (derive == 1 || derive == 2) {
                    const uint32_t derived = mWriter.newId();
                    op(derive == 1 ? Op::BitwiseAnd : Op::ShiftRightLogical,
                       {uintType, derived, loaded, uintId(derive == 1 ? 3 : 2)});
                    loaded = derived;
                }
            }
            mArgumentValues[index] = loaded;
            if (narrow) {
                const uint32_t narrowed = mWriter.newId();
                op(Op::UConvert, {type(arg.type), narrowed, loaded});
                mArgumentValues[index] = narrowed;
            }
            continue;
        }
        uint32_t vector = mWorkgroupSize;
        const uint32_t uvec3Type = type(mUint3);
        if (variable != 0) {
            vector = mWriter.newId();
            op(Op::Load, {uvec3Type, vector, variable});
        }
        const ir::Type &t = irType(arg.type);
        const uint32_t result = mWriter.newId();
        if (t.kind == ir::TypeKind::Int && t.bits == 32) {
            op(Op::CompositeExtract, {type(arg.type), result, vector, 0});
        } else if (t.kind == ir::TypeKind::Vector && t.count == 2 && irType(t.element).kind == ir::TypeKind::Int &&
                   irType(t.element).bits == 32) {
            op(Op::VectorShuffle, {type(arg.type), result, vector, vector, 0, 1});
        } else if (t.kind == ir::TypeKind::Vector && t.count == 3 && irType(t.element).kind == ir::TypeKind::Int &&
                   irType(t.element).bits == 32) {
            mArgumentValues[index] = vector;
            continue;
        } else if (scalarOf(arg.type).kind == ir::TypeKind::Int && scalarOf(arg.type).bits == 16 &&
                   (t.kind == ir::TypeKind::Int || t.count <= 3)) {
            // ushort·ushort2·ushort3: uint 값을 좁힌다(WI-15.005, SkyLight 계산 함수)
            uint32_t wide = vector;
            if (t.kind == ir::TypeKind::Int) {
                wide = mWriter.newId();
                op(Op::CompositeExtract, {type(mUint), wide, vector, 0});
            } else if (t.count == 2) {
                wide = mWriter.newId();
                op(Op::VectorShuffle, {type(mUint2), wide, vector, vector, 0, 1});
            }
            op(Op::UConvert, {type(arg.type), result, wide});
        } else {
            unsupported("built-in argument '" + arg.name + "' of type " + arg.argTypeName);
        }
        mArgumentValues[index] = result;
    }
}

// ---------------------------------------------------------------- 메모리 (WI-12.006)

PointerValue Generator::pointerOf(const ir::ValueRef &ref)
{
    if (ref.kind == ir::ValueKind::Argument) {
        const auto found = mArgumentBase.find(ref.index);
        if (found == mArgumentBase.end()) {
            unsupported("pointer argument '" + mFunction.arguments.at(ref.index).name + "' without a buffer");
        }
        return {found->second, {}};
    }
    if (ref.kind == ir::ValueKind::Instruction) {
        const auto found = mPointers.find(ref.index);
        if (found != mPointers.end()) {
            return found->second;
        }
        unsupported("pointer from '" + mFunction.instructions.at(ref.index).opcodeName + "'");
    }
    if (ref.kind == ir::ValueKind::Constant && mModule.constants.at(ref.index).kind == ir::ConstantKind::Global &&
        mModule.constants.at(ref.index).addressSpace == 3 && !graphics()) {
        return {threadgroupGlobalBase(ref.index), {}};
    }
    unsupported("constant pointer");
}

uint32_t Generator::offsetId(const Offset &offset)
{
    return offset.isConstant ? uintId(offset.constant) : offset.id;
}

Offset Generator::addOffsets(const Offset &a, const Offset &b)
{
    if (a.isConstant && b.isConstant) {
        return {true, (a.constant + b.constant) & 0xFFFFFFFFull, 0};
    }
    if (a.isConstant && a.constant == 0) {
        return b;
    }
    if (b.isConstant && b.constant == 0) {
        return a;
    }
    const uint32_t sum = mWriter.newId();
    op(Op::IAdd, {wordType(), sum, offsetId(a), offsetId(b)});
    return {false, 0, sum};
}

// 첨자 × 크기를 uint32 오프셋으로. 첨자는 부호 있는 정수(getelementptr 의미)이고 2^32로 나눈 나머지만 쓴다.
Offset Generator::scaledIndex(const ir::ValueRef &index, uint64_t scale)
{
    if (index.kind == ir::ValueKind::Constant) {
        const ir::Constant &c = mModule.constants.at(index.index);
        if (c.kind != ir::ConstantKind::Int) {
            unsupported("getelementptr index constant");
        }
        return {true, (c.intBits * scale) & 0xFFFFFFFFull, 0};
    }
    const ir::Type &t = scalarOf(operandType(index));
    if (t.kind != ir::TypeKind::Int) {
        unsupported("getelementptr index of a non-integer type");
    }
    uint32_t index32 = value(index);
    if (t.bits == 64) {
        const uint32_t truncated = mWriter.newId();
        op(Op::UConvert, {wordType(), truncated, index32});
        index32 = truncated;
    } else if (t.bits < 32) {
        const uint32_t extended = mWriter.newId();
        op(Op::SConvert, {wordType(), extended, index32});
        index32 = extended;
    }
    if (scale == 1) {
        return {false, 0, index32};
    }
    const uint32_t product = mWriter.newId();
    op(Op::IMul, {wordType(), product, index32, uintId(scale)});
    return {false, 0, product};
}

void Generator::emitGetElementPtr(const ir::Instruction &in, uint32_t index)
{
    PointerValue pointer = pointerOf(in.operands.at(0));
    const std::optional<ir::Layout> source = ir::layoutOf(mModule, in.sourceElementType);
    if (!source) {
        unsupported("getelementptr over a type without a layout");
    }
    pointer.offset = addOffsets(pointer.offset, scaledIndex(in.operands.at(1), source->size));
    ir::TypeId current = in.sourceElementType;
    for (size_t i = 2; i < in.operands.size(); ++i) {
        const ir::Type &t = irType(current);
        if (t.kind == ir::TypeKind::Struct) {
            const ir::ValueRef &field = in.operands[i];
            if (field.kind != ir::ValueKind::Constant) {
                unsupported("getelementptr with a variable struct field index");
            }
            const uint64_t fieldIndex = mModule.constants.at(field.index).intBits;
            const std::optional<ir::Layout> layout = ir::layoutOf(mModule, current);
            if (!layout || fieldIndex >= t.fields.size()) {
                unsupported("getelementptr struct field " + std::to_string(fieldIndex));
            }
            pointer.offset = addOffsets(pointer.offset, {true, layout->fieldOffsets[fieldIndex], 0});
            current = t.fields[fieldIndex];
        } else if (t.kind == ir::TypeKind::Array || t.kind == ir::TypeKind::Vector) {
            const std::optional<ir::Layout> element = ir::layoutOf(mModule, t.element);
            if (!element) {
                unsupported("getelementptr over an element without a layout");
            }
            // 벡터 원소 간격은 원소 크기다(벡터 전체의 정렬 올림과 무관).
            pointer.offset = addOffsets(pointer.offset, scaledIndex(in.operands[i], element->size));
            current = t.element;
        } else {
            unsupported("getelementptr into a scalar");
        }
    }
    mPointers[index] = pointer;
}

// 32비트 워드 단위로만 읽고 쓴다. 32비트 스칼라, 64비트 스칼라(워드 2개), 32비트 원소 벡터(원소마다 워드 1개).
uint32_t Generator::wordCountOf(ir::TypeId typeId, const std::string &context)
{
    const ir::Type &t = irType(typeId);
    if ((t.kind == ir::TypeKind::Int || t.kind == ir::TypeKind::Float) && (t.bits == 32 || t.bits == 64)) {
        return t.bits / 32;
    }
    if (t.kind == ir::TypeKind::Vector) {
        const ir::Type &e = irType(t.element);
        if ((e.kind == ir::TypeKind::Int || e.kind == ir::TypeKind::Float) && e.bits == 32) {
            return static_cast<uint32_t>(t.count);
        }
    }
    unsupported(context + " of " + typeName(typeId), "only 32- and 64-bit scalars and vectors of 32-bit elements");
}

// 오류 메시지용 형식 이름(LLVM 표기와 비슷하게: i8, f16, <2 x f32>, 구조체 이름).
std::string Generator::typeName(ir::TypeId typeId) const
{
    const ir::Type &t = irType(typeId);
    switch (t.kind) {
    case ir::TypeKind::Void: return "void";
    case ir::TypeKind::Bool: return "i1";
    case ir::TypeKind::Int: return "i" + std::to_string(t.bits);
    case ir::TypeKind::Float: return "f" + std::to_string(t.bits);
    case ir::TypeKind::Vector: return "<" + std::to_string(t.count) + " x " + typeName(t.element) + ">";
    case ir::TypeKind::Array: return "[" + std::to_string(t.count) + " x " + typeName(t.element) + "]";
    case ir::TypeKind::Struct: return t.name.empty() ? "struct" : t.name;
    case ir::TypeKind::Pointer: return "ptr addrspace(" + std::to_string(t.addressSpace) + ")";
    case ir::TypeKind::Label: return "label";
    case ir::TypeKind::Unsupported: return t.name;
    }
    return "?";
}

uint32_t Generator::wordIndexAt(const PointerValue &pointer, uint32_t extraWords)
{
    if (pointer.offset.isConstant) {
        if (pointer.offset.constant % kWordBytes != 0) {
            unsupported("memory access at byte offset " + std::to_string(pointer.offset.constant) + " (not 4-byte aligned)");
        }
        return uintId(pointer.offset.constant / kWordBytes + extraWords);
    }
    const uint32_t word = mWriter.newId();
    op(Op::ShiftRightLogical, {wordType(), word, pointer.offset.id, uintId(2)});
    if (extraWords == 0) {
        return word;
    }
    const uint32_t next = mWriter.newId();
    op(Op::IAdd, {wordType(), next, word, uintId(extraWords)});
    return next;
}

// alloca(주소 공간 0, 원소 수 상수)마다 워드 배열 Function 변수를 만든다(WI-17.002). 읽기·쓰기·getelementptr는 버퍼·threadgroup과
// 같은 기준 메모리 + 바이트 오프셋으로 다룬다. 변수 선언은 입구 블록 맨 앞에 둔다(run).
void Generator::setupLocalVariables()
{
    for (const ir::Block &block : mFunction.blocks) {
        for (uint32_t index : block.instructions) {
            const ir::Instruction &in = mFunction.instructions.at(index);
            if (in.opcode != ir::Opcode::Alloca) {
                continue;
            }
            if (irType(in.type).addressSpace != 0) {
                unsupported("alloca in address space " + std::to_string(irType(in.type).addressSpace));
            }
            const ir::ValueRef &count = in.operands.at(0);
            if (count.kind != ir::ValueKind::Constant || mModule.constants.at(count.index).kind != ir::ConstantKind::Int) {
                unsupported("alloca with a variable element count");
            }
            const std::optional<ir::Layout> layout = ir::layoutOf(mModule, in.sourceElementType);
            if (!layout) {
                unsupported("alloca of " + typeName(in.sourceElementType));
            }
            const uint64_t bytes = layout->size * mModule.constants[count.index].intBits;
            const uint64_t words = (bytes + kWordBytes - 1) / kWordBytes;
            if (words == 0 || words > kMaxLocalWords) {
                unsupported("alloca of " + std::to_string(bytes) + " bytes");
            }
            const uint32_t arrayType = mWriter.newId();
            mWriter.emit(Section::TypesConstantsGlobals, Op::TypeArray, {arrayType, wordType(), uintConstant32(static_cast<uint32_t>(words))});
            PointerBase base;
            base.storage = StorageClass::Function;
            base.variable = mWriter.newId();
            base.name = "local";
            mLocalVariables.push_back(base.variable);
            mLocalVariableTypes[base.variable] = pointerType(StorageClass::Function, arrayType);
            mBases.push_back(base);
            mAllocaBase[index] = static_cast<uint32_t>(mBases.size() - 1);
        }
    }
}

// 커널 안에 선언한 threadgroup 변수(`threadgroup T x;`, AIR에서는 주소 공간 3의 전역 변수, WI-27.002)는 워드 배열
// Workgroup 변수로 만든다. 크기는 담는 형식에서 정해지고 [[threadgroup(n)]] 인자와 달리 dispatch에서 바꾸지 않는다.
// 초기값은 없다(Metal도 threadgroup 변수를 초기화하지 않는다).
uint32_t Generator::threadgroupGlobalBase(uint32_t constantIndex)
{
    const auto found = mGlobalBase.find(constantIndex);
    if (found != mGlobalBase.end()) {
        return found->second;
    }
    const ir::Constant &global = mModule.constants.at(constantIndex);
    const std::optional<ir::Layout> layout = ir::layoutOf(mModule, global.valueType);
    if (!layout) {
        unsupported("threadgroup variable '" + global.text + "' of " + typeName(global.valueType));
    }
    const uint64_t words = (layout->size + kWordBytes - 1) / kWordBytes;
    if (words == 0 || words > kMaxLocalWords) {
        unsupported("threadgroup variable '" + global.text + "' of " + std::to_string(layout->size) + " bytes");
    }
    const uint32_t arrayType = mWriter.newId();
    mWriter.emit(Section::TypesConstantsGlobals, Op::TypeArray, {arrayType, wordType(), uintConstant32(static_cast<uint32_t>(words))});
    PointerBase base;
    base.storage = StorageClass::Workgroup;
    base.variable = mWriter.newId();
    base.name = global.text;
    mWriter.emit(Section::TypesConstantsGlobals, Op::Variable,
                 {pointerType(StorageClass::Workgroup, arrayType), base.variable, static_cast<uint32_t>(StorageClass::Workgroup)});
    mInterface.push_back(base.variable);
    mBases.push_back(base);
    const uint32_t index = static_cast<uint32_t>(mBases.size() - 1);
    mGlobalBase[constantIndex] = index;
    return index;
}

uint32_t Generator::wordPointer(const PointerValue &pointer, uint32_t wordIndex)
{
    const PointerBase &base = mBases.at(pointer.base);
    const uint32_t result = mWriter.newId();
    if (base.storage == StorageClass::StorageBuffer) {
        op(Op::AccessChain, {pointerType(StorageClass::StorageBuffer, wordType()), result, base.variable, uintId(0), wordIndex});
    } else {
        // threadgroup·지역 변수: 워드 배열의 원소
        op(Op::AccessChain, {pointerType(base.storage, wordType()), result, base.variable, wordIndex});
    }
    return result;
}

// 8·16비트 원소(스칼라·벡터 4개까지)의 읽기: 원소마다 담긴 워드를 읽어 오른쪽으로 밀고 좁힌다(WI-15.005, SkyLight의
// bool 플래그와 ushort2). 원소는 자기 크기로 정렬되어 있어(AIR datalayout) 워드 경계를 넘지 않는다. 쓰기는 같은 워드의
// 다른 바이트와 겹칠 수 있어(다른 스레드) 아직 받지 않는다.
void Generator::emitNarrowLoad(const ir::Instruction &in, uint32_t result)
{
    const ir::Type &t = irType(in.type);
    const ir::Type &scalar = scalarOf(in.type);
    const uint32_t elementBytes = scalar.bits / 8;
    const uint32_t count = t.kind == ir::TypeKind::Vector ? static_cast<uint32_t>(t.count) : 1;
    if (in.alignment % elementBytes != 0) {
        unsupported("load of " + typeName(in.type) + " with alignment " + std::to_string(in.alignment));
    }
    const PointerValue pointer = pointerOf(in.operands.at(0));
    const uint32_t narrowInt = scalarType(ir::TypeKind::Int, scalar.bits);
    std::vector<uint32_t> elements;
    for (uint32_t k = 0; k < count; ++k) {
        const Offset offset = addOffsets(pointer.offset, {true, k * elementBytes, 0});
        uint32_t wordIndex = 0;
        uint32_t shift = 0;
        if (offset.isConstant) {
            wordIndex = uintId(offset.constant / kWordBytes);
            shift = uintId((offset.constant % kWordBytes) * 8);
        } else {
            wordIndex = mWriter.newId();
            op(Op::ShiftRightLogical, {wordType(), wordIndex, offset.id, uintId(2)});
            const uint32_t byte = mWriter.newId();
            op(Op::BitwiseAnd, {wordType(), byte, offset.id, uintId(kWordBytes - 1)});
            shift = mWriter.newId();
            op(Op::ShiftLeftLogical, {wordType(), shift, byte, uintId(3)});
        }
        const uint32_t word = mWriter.newId();
        op(Op::Load, {wordType(), word, wordPointer({pointer.base, offset}, wordIndex)});
        const uint32_t shifted = mWriter.newId();
        op(Op::ShiftRightLogical, {wordType(), shifted, word, shift});
        uint32_t element = mWriter.newId();
        op(Op::UConvert, {narrowInt, element, shifted});  // 아래 비트만 남긴다
        if (scalar.kind == ir::TypeKind::Float) {
            const uint32_t real = mWriter.newId();
            op(Op::Bitcast, {type(t.kind == ir::TypeKind::Vector ? t.element : in.type), real, element});
            element = real;
        }
        elements.push_back(element);
    }
    if (count == 1) {
        op(Op::CopyObject, {type(in.type), result, elements[0]});
        return;
    }
    std::vector<uint32_t> composite = {type(in.type), result};
    composite.insert(composite.end(), elements.begin(), elements.end());
    mWriter.emitWords(Section::Functions, Op::CompositeConstruct, composite);
}

void Generator::emitLoad(const ir::Instruction &in, uint32_t result)
{
    const ir::Type &loadedType = irType(in.type);
    const ir::Type &loadedScalar = scalarOf(in.type);
    if ((loadedScalar.bits == 8 || loadedScalar.bits == 16) &&
        (loadedScalar.kind == ir::TypeKind::Int || loadedScalar.kind == ir::TypeKind::Float) &&
        (loadedType.kind != ir::TypeKind::Vector || loadedType.count <= 4)) {
        emitNarrowLoad(in, result);
        return;
    }
    // 형식을 먼저 본다(좁은 형식은 정렬도 작으므로, 정렬보다 형식이 원인을 더 잘 알려 준다).
    const uint32_t words = wordCountOf(in.type, "load");
    if (in.alignment % kWordBytes != 0) {
        unsupported("load of " + typeName(in.type) + " with alignment " + std::to_string(in.alignment));
    }
    const PointerValue pointer = pointerOf(in.operands.at(0));
    std::vector<uint32_t> loaded;
    for (uint32_t k = 0; k < words; ++k) {
        const uint32_t word = mWriter.newId();
        op(Op::Load, {wordType(), word, wordPointer(pointer, wordIndexAt(pointer, k))});
        loaded.push_back(word);
    }
    const ir::Type &t = irType(in.type);
    const uint32_t resultType = type(in.type);
    if (t.kind == ir::TypeKind::Vector) {
        const ir::Type &element = irType(t.element);
        std::vector<uint32_t> composite = {resultType, result};
        for (uint32_t word : loaded) {
            if (element.kind == ir::TypeKind::Float) {
                const uint32_t cast = mWriter.newId();
                op(Op::Bitcast, {type(t.element), cast, word});
                word = cast;
            }
            composite.push_back(word);
        }
        mWriter.emitWords(Section::Functions, Op::CompositeConstruct, composite);
    } else if (words == 2) {
        const uint32_t pair = mWriter.newId();
        op(Op::CompositeConstruct, {type(mUint2), pair, loaded[0], loaded[1]});
        op(Op::Bitcast, {resultType, result, pair});
    } else if (t.kind == ir::TypeKind::Float) {
        op(Op::Bitcast, {resultType, result, loaded[0]});
    } else {
        // 32비트 정수: 같은 형식이라 미리 정한 결과 id에 복사한다
        op(Op::CopyObject, {resultType, result, loaded[0]});
    }
}

// 8·16비트 원소(스칼라·벡터 4개까지)의 쓰기(WI-27.008). 워드 배열 메모리라 원소가 담긴 워드의 다른 바이트를 건드리면 안 된다
// (다른 스레드가 같은 워드의 다른 원소를 쓸 수 있음). 그래서:
//   - 원소 전체가 4바이트 배수이고 4바이트로 정렬돼 있으면(uchar4, half2, half4 등) 워드 단위로 묶어 그대로 쓴다.
//   - 아니면 원소마다 워드에서 자기 바이트만 바꾼다: 장치·threadgroup 메모리는 원자 and(자기 바이트 지우기)와 원자 or(값 넣기),
//     지역 변수(스레드 혼자 씀)는 읽고 고쳐 쓰기. 같은 원소를 두 스레드가 쓰는 경우의 결과는 Metal에서도 정해지지 않는다.
void Generator::emitNarrowStore(const ir::Instruction &in)
{
    const ir::TypeId valueType = operandType(in.operands.at(0));
    const ir::Type &t = irType(valueType);
    const ir::Type &scalar = scalarOf(valueType);
    const uint32_t elementBytes = scalar.bits / 8;
    const uint32_t count = t.kind == ir::TypeKind::Vector ? static_cast<uint32_t>(t.count) : 1;
    if (in.alignment % elementBytes != 0) {
        unsupported("store of " + typeName(valueType) + " with alignment " + std::to_string(in.alignment));
    }
    const PointerValue pointer = pointerOf(in.operands.at(1));
    const uint32_t stored = value(in.operands.at(0));
    const uint32_t totalBytes = elementBytes * count;
    const uint32_t uintType = wordType();
    if (totalBytes % kWordBytes == 0 && in.alignment % kWordBytes == 0) {
        const uint32_t words = totalBytes / kWordBytes;
        ir::TypeId packedType = mUint;
        if (words > 1) {
            ir::Type v;
            v.kind = ir::TypeKind::Vector;
            v.element = mUint;
            v.count = words;
            packedType = mModule.internType(v);
        }
        const uint32_t packed = mWriter.newId();
        op(Op::Bitcast, {type(packedType), packed, stored});
        for (uint32_t k = 0; k < words; ++k) {
            uint32_t part = packed;
            if (words > 1) {
                part = mWriter.newId();
                op(Op::CompositeExtract, {uintType, part, packed, k});
            }
            op(Op::Store, {wordPointer(pointer, wordIndexAt(pointer, k)), part});
        }
        return;
    }
    const PointerBase &base = mBases.at(pointer.base);
    const uint32_t narrowInt = scalarType(ir::TypeKind::Int, scalar.bits);
    const uint32_t elementMask = uintId(scalar.bits == 8 ? 0xFFu : 0xFFFFu);
    for (uint32_t k = 0; k < count; ++k) {
        uint32_t element = stored;
        if (count > 1) {
            element = mWriter.newId();
            op(Op::CompositeExtract, {type(t.element), element, stored, k});
        }
        if (scalar.kind == ir::TypeKind::Float) {
            const uint32_t bits = mWriter.newId();
            op(Op::Bitcast, {narrowInt, bits, element});
            element = bits;
        }
        const uint32_t wide = mWriter.newId();
        op(Op::UConvert, {uintType, wide, element});
        const Offset offset = addOffsets(pointer.offset, {true, k * elementBytes, 0});
        uint32_t wordIndex = 0;
        uint32_t shift = 0;
        if (offset.isConstant) {
            wordIndex = uintId(offset.constant / kWordBytes);
            shift = uintId((offset.constant % kWordBytes) * 8);
        } else {
            wordIndex = mWriter.newId();
            op(Op::ShiftRightLogical, {uintType, wordIndex, offset.id, uintId(2)});
            const uint32_t byte = mWriter.newId();
            op(Op::BitwiseAnd, {uintType, byte, offset.id, uintId(kWordBytes - 1)});
            shift = mWriter.newId();
            op(Op::ShiftLeftLogical, {uintType, shift, byte, uintId(3)});
        }
        const uint32_t bits = mWriter.newId();
        op(Op::ShiftLeftLogical, {uintType, bits, wide, shift});
        const uint32_t placedMask = mWriter.newId();
        op(Op::ShiftLeftLogical, {uintType, placedMask, elementMask, shift});
        const uint32_t keep = mWriter.newId();
        op(Op::Not, {uintType, keep, placedMask});
        const uint32_t target = wordPointer({pointer.base, offset}, wordIndex);
        if (base.storage == StorageClass::Function) {
            const uint32_t word = mWriter.newId();
            op(Op::Load, {uintType, word, target});
            const uint32_t cleared = mWriter.newId();
            op(Op::BitwiseAnd, {uintType, cleared, word, keep});
            const uint32_t merged = mWriter.newId();
            op(Op::BitwiseOr, {uintType, merged, cleared, bits});
            op(Op::Store, {target, merged});
            continue;
        }
        const uint32_t scope = uintId(static_cast<uint32_t>(base.storage == StorageClass::Workgroup ? Scope::Workgroup : Scope::Device));
        const uint32_t relaxed = uintId(kSemanticsRelaxed);
        op(Op::AtomicAnd, {uintType, mWriter.newId(), target, scope, relaxed, keep});
        op(Op::AtomicOr, {uintType, mWriter.newId(), target, scope, relaxed, bits});
    }
}

void Generator::emitStore(const ir::Instruction &in)
{
    const ir::TypeId valueType = operandType(in.operands.at(0));
    {
        const ir::Type &storedType = irType(valueType);
        const ir::Type &storedScalar = scalarOf(valueType);
        if ((storedScalar.bits == 8 || storedScalar.bits == 16) &&
            (storedScalar.kind == ir::TypeKind::Int || storedScalar.kind == ir::TypeKind::Float) &&
            (storedType.kind != ir::TypeKind::Vector || storedType.count <= 4)) {
            emitNarrowStore(in);
            return;
        }
    }
    const uint32_t words = wordCountOf(valueType, "store");
    if (in.alignment % kWordBytes != 0) {
        unsupported("store of " + typeName(valueType) + " with alignment " + std::to_string(in.alignment));
    }
    const PointerValue pointer = pointerOf(in.operands.at(1));
    const uint32_t stored = value(in.operands.at(0));
    const ir::Type &t = irType(valueType);
    std::vector<uint32_t> parts;
    if (t.kind == ir::TypeKind::Vector) {
        const ir::Type &element = irType(t.element);
        for (uint32_t k = 0; k < words; ++k) {
            uint32_t part = mWriter.newId();
            op(Op::CompositeExtract, {type(t.element), part, stored, k});
            if (element.kind == ir::TypeKind::Float) {
                const uint32_t cast = mWriter.newId();
                op(Op::Bitcast, {wordType(), cast, part});
                part = cast;
            }
            parts.push_back(part);
        }
    } else if (words == 2) {
        const uint32_t pairType = type(mUint2);
        const uint32_t pair = mWriter.newId();
        op(Op::Bitcast, {pairType, pair, stored});
        for (uint32_t k = 0; k < 2; ++k) {
            const uint32_t part = mWriter.newId();
            op(Op::CompositeExtract, {wordType(), part, pair, k});
            parts.push_back(part);
        }
    } else if (t.kind == ir::TypeKind::Float) {
        const uint32_t cast = mWriter.newId();
        op(Op::Bitcast, {wordType(), cast, stored});
        parts.push_back(cast);
    } else {
        parts.push_back(stored);
    }
    for (uint32_t k = 0; k < words; ++k) {
        op(Op::Store, {wordPointer(pointer, wordIndexAt(pointer, k)), parts[k]});
    }
}

// ---------------------------------------------------------------- 정점·조각 (WI-15.004, METAL-DESIGN §5.5)

uint32_t Generator::interfaceVariable(StorageClass storage, ir::TypeId typeId)
{
    const uint32_t variable = mWriter.newId();
    mWriter.emit(Section::TypesConstantsGlobals, Op::Variable,
                 {pointerType(storage, type(typeId)), variable, static_cast<uint32_t>(storage)});
    mInterface.push_back(variable);
    return variable;
}

static bool isNumeric(const ir::Type &scalar)
{
    return scalar.kind == ir::TypeKind::Int || scalar.kind == ir::TypeKind::Float;
}

// 정점·조각 내장 입력 변수. 같은 내장 변수를 받는 인자가 여럿이어도(QuartzCore 조각 함수의 [[position]] 둘, WI-17.003)
// Vulkan은 같은 BuiltIn의 입력 변수를 하나만 허용하므로 처음 만든 변수를 같이 쓴다(VUID-StandaloneSpirv-OpEntryPoint-09658).
uint32_t Generator::builtinInputVariable(BuiltIn builtIn, ir::TypeId typeId)
{
    const auto found = mGraphicsBuiltins.find(builtIn);
    if (found != mGraphicsBuiltins.end()) {
        if (found->second.second != typeId) {
            unsupported("built-in input used with two different types");
        }
        return found->second.first;
    }
    const uint32_t variable = interfaceVariable(StorageClass::Input, typeId);
    decorate(variable, Decoration::BuiltIn, {static_cast<uint32_t>(builtIn)});
    mGraphicsBuiltins[builtIn] = {variable, typeId};
    return variable;
}

// 정점·조각 입력 인자 하나를 Input 변수로 만든다. 값은 입구 블록에서 변수를 읽어 만든다.
void Generator::setupGraphicsInput(uint32_t index)
{
    const ir::Argument &arg = mFunction.arguments.at(index);
    const std::string label = "argument '" + arg.name + "'";
    const bool vertex = mFunction.stage == ir::Stage::Vertex;
    const ir::Type &t = irType(arg.type);
    const ir::Type &scalar = scalarOf(arg.type);
    const auto requireStage = [&](bool ok) {
        if (!ok) {
            unsupported(label + " (" + ir::roleName(arg.role) + " in a " + (vertex ? "vertex" : "fragment") + " function)");
        }
    };
    const auto requireType = [&](bool ok, const char *expected) {
        if (!ok) {
            unsupported(label + " of type " + typeName(arg.type), std::string("expected ") + expected);
        }
    };
    const bool uintScalar = t.kind == ir::TypeKind::Int && t.bits == 32;
    const bool ushortScalar = t.kind == ir::TypeKind::Int && t.bits == 16;
    bool narrow = false;
    const bool float4 = t.kind == ir::TypeKind::Vector && t.count == 4 && scalar.kind == ir::TypeKind::Float && scalar.bits == 32;
    uint32_t variable = 0;
    switch (arg.role) {
    case ir::ArgumentRole::VertexId:
    case ir::ArgumentRole::InstanceId:
    case ir::ArgumentRole::BaseVertex:
    case ir::ArgumentRole::BaseInstance: {
        requireStage(vertex);
        requireType(uintScalar || ushortScalar, "uint or ushort");
        // Metal의 vertex_id·instance_id는 시작 정점·인스턴스를 더한 값이고 Vulkan의 VertexIndex·InstanceIndex도 같다.
        BuiltIn builtIn = BuiltIn::VertexIndex;
        if (arg.role == ir::ArgumentRole::InstanceId) {
            builtIn = BuiltIn::InstanceIndex;
        } else if (arg.role == ir::ArgumentRole::BaseVertex || arg.role == ir::ArgumentRole::BaseInstance) {
            builtIn = arg.role == ir::ArgumentRole::BaseVertex ? BuiltIn::BaseVertex : BuiltIn::BaseInstance;
            mCapabilities.insert(Capability::DrawParameters);
        }
        // ushort는 uint 내장 변수를 읽어 좁힌다(WI-16.003, QuartzCore 정점 함수의 ushort vertex_id).
        variable = builtinInputVariable(builtIn, mUint);
        narrow = ushortScalar;
        break;
    }
    case ir::ArgumentRole::VertexInput: {
        requireStage(vertex);
        if (!arg.locationIndex || *arg.locationIndex >= kMaxInterfaceSlots) {
            unsupported(label + " (vertex attribute without an index below " + std::to_string(kMaxInterfaceSlots) + ")");
        }
        requireType(isNumeric(scalar), "a numeric scalar or vector");
        variable = interfaceVariable(StorageClass::Input, arg.type);
        decorate(variable, Decoration::Location, {*arg.locationIndex});
        mVertexInputMask |= 1u << *arg.locationIndex;
        break;
    }
    case ir::ArgumentRole::FragmentPosition:
        requireStage(!vertex);
        requireType(float4, "float4");
        // Metal [[position]]과 Vulkan FragCoord는 같은 값이다: 왼쪽 위 원점의 창 좌표(픽셀 중심 .5), 깊이, 1/w.
        variable = builtinInputVariable(BuiltIn::FragCoord, arg.type);
        break;
    case ir::ArgumentRole::FrontFacing:
        requireStage(!vertex);
        requireType(t.kind == ir::TypeKind::Bool, "bool");
        variable = builtinInputVariable(BuiltIn::FrontFacing, arg.type);
        break;
    case ir::ArgumentRole::PointCoord:
        // Metal [[point_coord]]와 Vulkan PointCoord는 같은 값이다: 점 안의 위치, 왼쪽 위 원점 0..1(WI-16.003).
        requireStage(!vertex);
        requireType(t.kind == ir::TypeKind::Vector && t.count == 2 && scalar.kind == ir::TypeKind::Float && scalar.bits == 32, "float2");
        variable = builtinInputVariable(BuiltIn::PointCoord, arg.type);
        break;
    case ir::ArgumentRole::FragmentInput: {
        requireStage(!vertex);
        requireType(isNumeric(scalar), "a numeric scalar or vector");
        uint32_t location = 0;
        if (mOptions.varyings) {
            const std::vector<std::string> &linked = *mOptions.varyings;
            const auto found = std::find(linked.begin(), linked.end(), arg.varying);
            if (found == linked.end()) {
                if (arg.unused) {
                    return;  // 쓰지 않는 입력은 정점 함수가 내지 않아도 된다(변수를 만들지 않음)
                }
                unsupported(label + " (varying " + arg.varying + " is not written by the vertex function)");
            }
            location = static_cast<uint32_t>(found - linked.begin());
        } else {
            location = mNextFragmentLocation++;
            mVaryings.push_back(arg.varying);
        }
        variable = interfaceVariable(StorageClass::Input, arg.type);
        decorate(variable, Decoration::Location, {location});
        // 정수 입력은 Flat이어야 한다(Vulkan). Metal도 정수 varying에는 [[flat]]을 요구한다.
        if (arg.interpolation == ir::Interpolation::Flat || scalar.kind == ir::TypeKind::Int) {
            decorate(variable, Decoration::Flat);
        } else if (arg.interpolation == ir::Interpolation::NoPerspective) {
            decorate(variable, Decoration::NoPerspective);
        }
        if (arg.sampling == ir::Sampling::Centroid) {
            decorate(variable, Decoration::Centroid);
        } else if (arg.sampling == ir::Sampling::Sample) {
            decorate(variable, Decoration::Sample);
            mCapabilities.insert(Capability::SampleRateShading);
        }
        break;
    }
    default:
        unsupported(label + " (" + ir::roleName(arg.role) + ")");
    }
    mPendingArgumentLoads.push_back({index, variable, true, narrow});
}

// 반환값의 출력마다 Output 변수를 만든다. 반환 형식이 구조체면 필드 순서가 출력 목록 순서다(MA-61).
void Generator::setupOutputs()
{
    const ir::Type &returned = irType(mFunction.returnType);
    if (mFunction.outputs.empty()) {
        if (returned.kind != ir::TypeKind::Void) {
            unsupported("return value without output metadata");
        }
        return;
    }
    const std::vector<ir::TypeId> types =
        returned.kind == ir::TypeKind::Struct ? returned.fields : std::vector<ir::TypeId>{mFunction.returnType};
    if (types.size() != mFunction.outputs.size()) {
        unsupported("return type with " + std::to_string(types.size()) + " values for " + std::to_string(mFunction.outputs.size()) +
                    " outputs");
    }
    const bool vertex = mFunction.stage == ir::Stage::Vertex;
    uint32_t nextLocation = 0;
    for (size_t k = 0; k < types.size(); ++k) {
        const ir::Output &output = mFunction.outputs[k];
        const ir::Type &t = irType(types[k]);
        const ir::Type &scalar = scalarOf(types[k]);
        const std::string label = "output '" + (output.name.empty() ? std::to_string(k) : output.name) + "'";
        const auto require = [&](bool ok, const std::string &hint) {
            if (!ok) {
                unsupported(label + " of type " + typeName(types[k]), hint);
            }
        };
        uint32_t variable = 0;
        switch (output.role) {
        case ir::OutputRole::Position:
            require(vertex, "position output outside a vertex function");
            require(t.kind == ir::TypeKind::Vector && t.count == 4 && scalar.kind == ir::TypeKind::Float && scalar.bits == 32,
                    "expected float4");
            variable = interfaceVariable(StorageClass::Output, types[k]);
            decorate(variable, Decoration::BuiltIn, {static_cast<uint32_t>(BuiltIn::Position)});
            break;
        case ir::OutputRole::PointSize:
            // 점으로 그릴 때의 크기(픽셀). 점이 아닌 그리기에서는 Vulkan이 무시한다(WI-16.003).
            require(vertex, "point size output outside a vertex function");
            require(t.kind == ir::TypeKind::Float && t.bits == 32, "expected float");
            variable = interfaceVariable(StorageClass::Output, types[k]);
            decorate(variable, Decoration::BuiltIn, {static_cast<uint32_t>(BuiltIn::PointSize)});
            break;
        case ir::OutputRole::VertexOutput:
            require(vertex, "vertex output outside a vertex function");
            require(isNumeric(scalar), "expected a numeric scalar or vector");
            variable = interfaceVariable(StorageClass::Output, types[k]);
            decorate(variable, Decoration::Location, {nextLocation++});
            mVaryings.push_back(output.varying);
            break;
        case ir::OutputRole::RenderTarget:
            require(!vertex, "render target output outside a fragment function");
            require(isNumeric(scalar), "expected a numeric scalar or vector");
            require(output.renderTarget < kMaxInterfaceSlots && output.renderTargetIndex <= 1, "render target number out of range");
            variable = interfaceVariable(StorageClass::Output, types[k]);
            decorate(variable, Decoration::Location, {output.renderTarget});
            if (output.renderTargetIndex != 0) {
                decorate(variable, Decoration::Index, {output.renderTargetIndex});  // 이중 소스 혼합의 두 번째 색
            }
            mRenderTargetMask |= 1u << output.renderTarget;
            break;
        case ir::OutputRole::Other:
            unsupported(label + " (" + output.attribute + ")");
        }
        mOutputVariables.push_back(variable);
    }
}

void Generator::emitOutputStores(const ir::ValueRef &returnedRef)
{
    const uint32_t returned = value(returnedRef);
    const ir::Type &returnType = irType(mFunction.returnType);
    if (returnType.kind != ir::TypeKind::Struct) {
        op(Op::Store, {mOutputVariables.at(0), returned});
        return;
    }
    for (uint32_t k = 0; k < mOutputVariables.size(); ++k) {
        const uint32_t part = mWriter.newId();
        op(Op::CompositeExtract, {type(returnType.fields.at(k)), part, returned, k});
        op(Op::Store, {mOutputVariables[k], part});
    }
}

// @air.convert.<결과 종류>.<결과 형식>.<원본 종류>.<원본 형식>: 종류 f(실수)·s(부호 있는 정수)·u(부호 없는 정수),
// 형식 예 f32, i32, v4f32 (시험 셰이더에서 관찰, MA-61). 실수 → 정수는 OpConvertFToS/U로 0 쪽으로 버린다
// (Metal 규칙과 같음. 범위 밖 값의 결과는 두 API 모두 정하지 않는다고 보고 따로 맞추지 않는다, 확인하지 않음).
void Generator::emitConvert(const ir::Instruction &in, uint32_t result)
{
    const std::string prefix = "air.convert.";
    std::vector<std::string> parts;
    for (size_t start = prefix.size(); start <= in.callee.size();) {
        const size_t dot = in.callee.find('.', start);
        parts.push_back(in.callee.substr(start, dot == std::string::npos ? std::string::npos : dot - start));
        start = dot == std::string::npos ? in.callee.size() + 1 : dot + 1;
    }
    if (parts.size() != 4 || in.operands.size() != 1) {
        unsupported("call to " + in.callee);
    }
    const ir::Type &to = scalarOf(in.type);
    const ir::Type &from = scalarOf(operandType(in.operands[0]));
    const auto kindMatches = [](const std::string &kind, const ir::Type &scalar) {
        return (kind == "f" && scalar.kind == ir::TypeKind::Float) ||
               ((kind == "s" || kind == "u") && (scalar.kind == ir::TypeKind::Int || scalar.kind == ir::TypeKind::Bool));
    };
    if (!kindMatches(parts[0], to) || !kindMatches(parts[2], from)) {
        unsupported("call to " + in.callee, "operand types do not match the name");
    }
    const uint32_t resultType = type(in.type);
    const uint32_t source = value(in.operands[0]);
    if (from.kind == ir::TypeKind::Bool) {
        // bool(벡터) → 수: 참 1, 거짓 0(@air.convert.f.v3f32.u.v3i1 등, MA-62)
        op(Op::Select, {resultType, result, source, splatConstant(in.type, 1, 1.0), splatConstant(in.type, 0, 0.0)});
        return;
    }
    if (to.kind == ir::TypeKind::Bool) {
        // 수 → bool: 0이 아니면 참(C·Metal 규칙). 실수 NaN은 0과 같지 않으므로 참이다(FUnordNotEqual, WI-16.003).
        const ir::TypeId sourceType = operandType(in.operands[0]);
        const uint32_t zero = splatConstant(sourceType, 0, 0.0);
        op(from.kind == ir::TypeKind::Float ? Op::FUnordNotEqual : Op::INotEqual, {resultType, result, source, zero});
        return;
    }
    Op opcode = Op::CopyObject;
    if (to.kind == ir::TypeKind::Float && from.kind == ir::TypeKind::Float) {
        opcode = to.bits == from.bits ? Op::CopyObject : Op::FConvert;
    } else if (to.kind == ir::TypeKind::Float) {
        opcode = parts[2] == "s" ? Op::ConvertSToF : Op::ConvertUToF;
    } else if (from.kind == ir::TypeKind::Float) {
        opcode = parts[0] == "s" ? Op::ConvertFToS : Op::ConvertFToU;
    } else if (to.bits != from.bits) {
        // 넓힐 때는 원본 종류가 부호 확장 여부를 정한다. 좁힐 때는 아래 비트만 남긴다.
        opcode = to.bits > from.bits && parts[2] == "s" ? Op::SConvert : Op::UConvert;
    }
    op(opcode, {resultType, result, source});
}

// ---------------------------------------------------------------- 텍스처·샘플러·수학 (WI-15.005, METAL-DESIGN §5.6)

uint32_t Generator::descriptorSet() const
{
    return mFunction.stage == ir::Stage::Fragment ? kFragmentDescriptorSet
           : mFunction.stage == ir::Stage::Vertex ? kVertexDescriptorSet
                                                  : kComputeDescriptorSet;
}

// "texture2d<float, sample>" 같은 형식 이름에서 차원·배열 여부·원소 형식을 읽는다(MA-62).
static bool parseTextureType(const std::string &name, Dim &dim, bool &arrayed, std::string &element, bool &depth)
{
    const size_t open = name.find('<');
    if (open == std::string::npos) {
        return false;
    }
    const std::string kind = name.substr(0, open);
    const size_t end = name.find_first_of(",>", open);
    element = name.substr(open + 1, end == std::string::npos ? std::string::npos : end - open - 1);
    const struct {
        const char *name;
        Dim dim;
        bool arrayed;
    } kinds[] = {{"texture1d", Dim::Dim1D, false},       {"texture1d_array", Dim::Dim1D, true},
                 {"texture2d", Dim::Dim2D, false},       {"texture2d_array", Dim::Dim2D, true},
                 {"texture3d", Dim::Dim3D, false},       {"texturecube", Dim::Cube, false}};
    depth = false;
    for (const auto &k : kinds) {
        if (kind == k.name) {
            dim = k.dim;
            arrayed = k.arrayed;
            return true;
        }
    }
    // 깊이 텍스처(WI-27.008): 값은 float 하나
    if (kind == "depth2d" || kind == "depth2d_array") {
        dim = Dim::Dim2D;
        arrayed = kind == "depth2d_array";
        depth = true;
        return element == "float";
    }
    return false;
}

void Generator::setupTexture(uint32_t index)
{
    const ir::Argument &arg = mFunction.arguments.at(index);
    const std::string label = "texture argument '" + arg.name + "' (" + arg.argTypeName + ")";
    if (!arg.locationIndex || *arg.locationIndex >= kMaxTextures) {
        unsupported(label, "texture index out of range");
    }
    TextureVariable texture;
    std::string element;
    if (!parseTextureType(arg.argTypeName, texture.dim, texture.arrayed, element, texture.depth)) {
        unsupported(label, "only texture1d, texture1d_array, texture2d, texture2d_array, texture3d, texturecube and depth2d(_array)<float>");
    }
    if (texture.depth && (arg.textureAccess == ir::TextureAccess::Write || arg.textureAccess == ir::TextureAccess::ReadWrite)) {
        unsupported(label, "depth textures are read or sampled only");
    }
    if (element == "float" || element == "half") {
        texture.texel = TexelKind::Float;
    } else if (element == "uint" || element == "ushort") {
        texture.texel = TexelKind::Uint;
    } else if (element == "int" || element == "short") {
        texture.texel = TexelKind::Int;
    } else {
        unsupported(label, "only float, half, int, uint, short and ushort textures");
    }
    texture.storage = arg.textureAccess == ir::TextureAccess::Write || arg.textureAccess == ir::TextureAccess::ReadWrite;
    const uint32_t sampled = texture.storage ? 2 : 1;
    if (texture.dim == Dim::Dim1D) {
        mCapabilities.insert(texture.storage ? Capability::Image1D : Capability::Sampled1D);
    }
    if (arg.textureAccess == ir::TextureAccess::ReadWrite) {
        mCapabilities.insert(Capability::StorageImageReadWithoutFormat);
    }
    if (texture.storage) {
        mCapabilities.insert(Capability::StorageImageWriteWithoutFormat);
    }
    // 깊이 텍스처는 Depth 1인 다른 형식이다(비교 표본 OpImageSampleDref*가 요구). texel 자리에 구별 값을 더한다.
    constexpr uint32_t kDepthKey = 16;
    const auto key = std::make_tuple(static_cast<uint32_t>(texture.dim), texture.arrayed ? 1u : 0u, sampled,
                                     static_cast<uint32_t>(texture.texel) + (texture.depth ? kDepthKey : 0u));
    const auto found = mImageTypes.find(key);
    if (found != mImageTypes.end()) {
        texture.imageType = found->second;
    } else {
        // 표본 형식은 float(32비트)다. half 텍스처도 Vulkan에서는 32비트로 읽고 결과를 좁힌다. 정수 텍스처는 32비트 정수이고,
        // 부호는 이미지 형식(SINT·UINT)과 맞아야 하므로 int·short는 부호 있는 형식을 쓴다(WI-16.003).
        const uint32_t sampledType = texture.texel == TexelKind::Float  ? type(mFloat)
                                     : texture.texel == TexelKind::Uint ? type(mUint)
                                                                        : signedIntType();
        texture.imageType = mWriter.newId();
        mWriter.emit(Section::TypesConstantsGlobals, Op::TypeImage,
                     {texture.imageType, sampledType, static_cast<uint32_t>(texture.dim), texture.depth ? 1u : 0u,
                      texture.arrayed ? 1u : 0u, 0, sampled, kImageFormatUnknown});
        mImageTypes[key] = texture.imageType;
    }
    texture.variable = mWriter.newId();
    mWriter.emit(Section::TypesConstantsGlobals, Op::Variable,
                 {pointerType(StorageClass::UniformConstant, texture.imageType), texture.variable,
                  static_cast<uint32_t>(StorageClass::UniformConstant)});
    const uint32_t binding = kTextureBindingBase + *arg.locationIndex;
    decorate(texture.variable, Decoration::DescriptorSet, {descriptorSet()});
    decorate(texture.variable, Decoration::Binding, {binding});
    if (arg.textureAccess == ir::TextureAccess::Write) {
        decorate(texture.variable, Decoration::NonReadable);
    }
    mInterface.push_back(texture.variable);
    Binding record;
    record.binding = binding;
    record.kind = texture.storage ? BindingKind::StorageImage : BindingKind::SampledImage;
    record.index = *arg.locationIndex;
    record.dimension = texture.dim == Dim::Cube ? 4 : static_cast<uint32_t>(texture.dim) + 1;
    record.arrayed = texture.arrayed;
    mBindings.push_back(record);
    mTextures[index] = texture;
}

uint32_t Generator::samplerType()
{
    if (mSamplerType == 0) {
        mSamplerType = mWriter.newId();
        mWriter.emit(Section::TypesConstantsGlobals, Op::TypeSampler, {mSamplerType});
    }
    return mSamplerType;
}

void Generator::setupSampler(uint32_t index)
{
    const ir::Argument &arg = mFunction.arguments.at(index);
    if (!arg.locationIndex || *arg.locationIndex >= kMaxSamplers) {
        unsupported("sampler argument '" + arg.name + "'", "sampler index out of range");
    }
    const uint32_t variable = mWriter.newId();
    mWriter.emit(Section::TypesConstantsGlobals, Op::Variable,
                 {pointerType(StorageClass::UniformConstant, samplerType()), variable,
                  static_cast<uint32_t>(StorageClass::UniformConstant)});
    const uint32_t binding = kSamplerBindingBase + *arg.locationIndex;
    decorate(variable, Decoration::DescriptorSet, {descriptorSet()});
    decorate(variable, Decoration::Binding, {binding});
    mInterface.push_back(variable);
    Binding record;
    record.binding = binding;
    record.kind = BindingKind::Sampler;
    record.index = *arg.locationIndex;
    mBindings.push_back(record);
    mSamplers[index] = variable;
}

// 셰이더 안의 constexpr sampler(!air.sampler_states의 전역 상수 [2 x i64]). 번들이 값을 풀어 VkSampler를 만들고
// 이 binding에 묶는다(decodeConstantSampler, MA-62).
uint32_t Generator::constantSampler(uint32_t constantIndex)
{
    const auto found = mConstantSamplers.find(constantIndex);
    if (found != mConstantSamplers.end()) {
        return found->second;
    }
    const auto position = std::find(mModule.samplerStates.begin(), mModule.samplerStates.end(), constantIndex);
    if (position == mModule.samplerStates.end()) {
        unsupported("sampler operand that is neither an argument nor a constexpr sampler");
    }
    const uint32_t number = static_cast<uint32_t>(position - mModule.samplerStates.begin());
    if (number >= kMaxConstantSamplers) {
        unsupported("more than " + std::to_string(kMaxConstantSamplers) + " constexpr samplers");
    }
    Binding record;
    record.binding = kConstantSamplerBindingBase + number;
    record.kind = BindingKind::ConstantSampler;
    record.index = number;
    const ir::Constant &global = mModule.constants.at(constantIndex);
    const ir::Constant *initializer = global.elements.empty() ? nullptr : &mModule.constants.at(global.elements[0]);
    if (initializer != nullptr && initializer->kind == ir::ConstantKind::Aggregate && initializer->elements.size() == 2) {
        for (int w = 0; w < 2; ++w) {
            record.samplerState[w] = mModule.constants.at(initializer->elements[w]).intBits;
        }
    } else if (initializer != nullptr && initializer->kind == ir::ConstantKind::Int && irType(initializer->type).bits == 64) {
        // macOS 13·14 컴파일러(air64, WI-28.009, METAL-ANALYSIS MA-124)는 i64 하나를 쓴다. 같은 샘플러의 15 값과 비교하면
        // 아래 63비트는 같고 맨 위 비트만 켜져 있으며, 두 번째 낱말에 해당하는 값은 없다(15에서도 0이었다).
        // 맨 위 비트를 지운 값을 첫 낱말로 써서 15 형식과 같게 푼다.
        record.samplerState[0] = initializer->intBits & ~kLegacySamplerStateFlag;
        record.samplerState[1] = 0;
    } else if (initializer == nullptr || initializer->kind != ir::ConstantKind::ZeroAggregate) {
        unsupported("constexpr sampler '" + global.text + "' without a [2 x i64] value");
    }
    const uint32_t variable = mWriter.newId();
    mWriter.emit(Section::TypesConstantsGlobals, Op::Variable,
                 {pointerType(StorageClass::UniformConstant, samplerType()), variable,
                  static_cast<uint32_t>(StorageClass::UniformConstant)});
    decorate(variable, Decoration::DescriptorSet, {descriptorSet()});
    decorate(variable, Decoration::Binding, {record.binding});
    mInterface.push_back(variable);
    mBindings.push_back(record);
    mConstantSamplers[constantIndex] = variable;
    return variable;
}

const Generator::TextureVariable &Generator::textureOf(const ir::ValueRef &ref, const char *call)
{
    if (ref.kind == ir::ValueKind::Argument) {
        const auto found = mTextures.find(ref.index);
        if (found != mTextures.end()) {
            return found->second;
        }
    }
    unsupported(std::string(call) + " with a texture operand that is not a texture argument");
}

uint32_t Generator::loadSampler(const ir::ValueRef &ref, const char *call)
{
    uint32_t variable = 0;
    if (ref.kind == ir::ValueKind::Argument && mSamplers.count(ref.index) != 0) {
        variable = mSamplers.at(ref.index);
    } else if (ref.kind == ir::ValueKind::Constant && mModule.constants.at(ref.index).kind == ir::ConstantKind::Global) {
        variable = constantSampler(ref.index);
    } else {
        unsupported(std::string(call) + " with a sampler operand that is not a sampler");
    }
    const uint32_t loaded = mWriter.newId();
    op(Op::Load, {samplerType(), loaded, variable});
    return loaded;
}

bool Generator::isZeroConstant(const ir::ValueRef &ref) const
{
    if (ref.kind != ir::ValueKind::Constant) {
        return false;
    }
    const ir::Constant &c = mModule.constants.at(ref.index);
    switch (c.kind) {
    case ir::ConstantKind::ZeroAggregate:
    case ir::ConstantKind::Null:
        return true;
    case ir::ConstantKind::Int:
        return c.intBits == 0;
    case ir::ConstantKind::Float:
        return c.floatValue == 0.0;
    case ir::ConstantKind::Aggregate:
        for (const uint32_t element : c.elements) {
            if (!isZeroConstant({ir::ValueKind::Constant, element})) {
                return false;
            }
        }
        return true;
    default:
        return false;
    }
}

bool Generator::constantBool(const ir::ValueRef &ref, const std::string &call) const
{
    if (ref.kind != ir::ValueKind::Constant || mModule.constants.at(ref.index).kind != ir::ConstantKind::Int) {
        unsupported(call + " with a non-constant flag");
    }
    return mModule.constants.at(ref.index).intBits != 0;
}

uint32_t Generator::signedIntType()
{
    if (mSignedInt == 0) {
        mSignedInt = mWriter.newId();
        mWriter.emit(Section::TypesConstantsGlobals, Op::TypeInt, {mSignedInt, 32, 1});
    }
    return mSignedInt;
}

// 이미지 명령의 결과·쓰기 값 형식: float4, uint4(부호 없음), int4(부호 있음, 정수 텍스처만).
uint32_t Generator::texelVectorType(TexelKind texel)
{
    if (texel == TexelKind::Float) {
        return type(mFloat4);
    }
    if (texel == TexelKind::Uint) {
        ir::Type v;
        v.kind = ir::TypeKind::Vector;
        v.element = mUint;
        v.count = 4;
        return type(mModule.internType(v));
    }
    const auto found = mTexelVectors.find(texel);
    if (found != mTexelVectors.end()) {
        return found->second;
    }
    const uint32_t vector = mWriter.newId();
    mWriter.emit(Section::TypesConstantsGlobals, Op::TypeVector, {vector, signedIntType(), 4});
    mTexelVectors[texel] = vector;
    return vector;
}

// 텍스처 호출 결과 {T, i8}의 T. 이미지 명령은 float4·uint4·int4를 준다. T가 half4면 좁히고, 정수 T는 우리 정수 형식(부호 없음)으로
// 바꾼 뒤 16비트면 좁힌다.
uint32_t Generator::texelResult(const TextureVariable &texture, ir::TypeId pairType, uint32_t raw, const std::string &call)
{
    const ir::Type &pair = irType(pairType);
    if (pair.kind != ir::TypeKind::Struct || pair.fields.size() != 2) {
        unsupported(call + " with an unexpected result type");
    }
    const ir::TypeId valueType = pair.fields[0];
    const ir::Type &t = irType(valueType);
    const ir::Type &scalar = scalarOf(valueType);
    const ir::TypeKind expected = texture.texel == TexelKind::Float ? ir::TypeKind::Float : ir::TypeKind::Int;
    if (t.kind != ir::TypeKind::Vector || t.count != 4 || scalar.kind != expected || (scalar.bits != 32 && scalar.bits != 16)) {
        unsupported(call + " returning " + typeName(valueType), "only 4-element float, half, int and short results");
    }
    if (texture.texel == TexelKind::Float) {
        if (scalar.bits == 32) {
            return raw;
        }
        const uint32_t narrowed = mWriter.newId();
        op(Op::FConvert, {type(valueType), narrowed, raw});
        return narrowed;
    }
    uint32_t value32 = raw;
    if (texture.texel == TexelKind::Int) {
        value32 = mWriter.newId();
        op(Op::Bitcast, {texelVectorType(TexelKind::Uint), value32, raw});
    }
    if (scalar.bits == 32) {
        return value32;
    }
    const uint32_t narrowed = mWriter.newId();
    op(Op::UConvert, {type(valueType), narrowed, value32});
    return narrowed;
}

// 정수 좌표·LOD(i16 또는 i32 스칼라·벡터)를 uint(32비트) 값으로
uint32_t Generator::toUint32(const ir::ValueRef &ref)
{
    const ir::TypeId typeId = operandType(ref);
    const ir::Type &t = irType(typeId);
    const ir::Type &scalar = scalarOf(typeId);
    if (scalar.kind != ir::TypeKind::Int || (scalar.bits != 16 && scalar.bits != 32)) {
        unsupported("texture coordinate of type " + typeName(typeId));
    }
    const uint32_t source = value(ref);
    if (scalar.bits == 32) {
        return source;
    }
    ir::TypeId wide = mUint;
    if (t.kind == ir::TypeKind::Vector) {
        if (t.count != 2) {
            unsupported("texture coordinate of type " + typeName(typeId));
        }
        wide = mUint2;
    }
    const uint32_t widened = mWriter.newId();
    op(Op::UConvert, {type(wide), widened, source});
    return widened;
}

// @air.sample_texture_{1d,1d_array,2d}.<T>: (텍스처, 샘플러, 좌표, [배열 번호,] i1, 오프셋, i1 level, bias 또는 level,
// min_lod_clamp, i32) → {T, i8} (MA-62). 조각 단계가 아니면 Metal처럼 LOD 0으로 읽는다.
void Generator::emitSample(const ir::Instruction &in, uint32_t index, Dim dim, bool arrayed)
{
    const std::string call = in.callee;
    const size_t expected = arrayed ? 10 : 9;
    if (in.operands.size() != expected) {
        unsupported(call + " with " + std::to_string(in.operands.size()) + " operands");
    }
    const TextureVariable &texture = textureOf(in.operands[0], call.c_str());
    if (texture.storage || texture.dim != dim || texture.arrayed != arrayed) {
        unsupported(call + " on a texture of another kind");
    }
    const size_t offsetAt = arrayed ? 5 : 4;
    const ir::ValueRef &offset = in.operands[offsetAt];
    const bool level = constantBool(in.operands[offsetAt + 1], call);
    const ir::ValueRef &amount = in.operands[offsetAt + 2];
    const ir::ValueRef &minLod = in.operands[offsetAt + 3];

    const uint32_t image = mWriter.newId();
    op(Op::Load, {texture.imageType, image, texture.variable});
    const uint32_t sampler = loadSampler(in.operands[1], call.c_str());
    auto sampledType = mSampledImageTypes.find(texture.imageType);
    if (sampledType == mSampledImageTypes.end()) {
        const uint32_t id = mWriter.newId();
        mWriter.emit(Section::TypesConstantsGlobals, Op::TypeSampledImage, {id, texture.imageType});
        sampledType = mSampledImageTypes.emplace(texture.imageType, id).first;
    }
    const uint32_t combined = mWriter.newId();
    op(Op::SampledImage, {sampledType->second, combined, image, sampler});

    uint32_t coordinate = value(in.operands[2]);
    if (arrayed) {
        // 1D 배열: (x, 배열 번호). Vulkan은 배열 번호를 실수 좌표로 받아 가장 가까운 정수로 고른다.
        const uint32_t layer = mWriter.newId();
        op(Op::ConvertUToF, {type(mFloat), layer, value(in.operands[3])});
        const uint32_t packed = mWriter.newId();
        op(Op::CompositeConstruct, {type(mFloat2), packed, coordinate, layer});
        coordinate = packed;
    }
    const bool implicit = mFunction.stage == ir::Stage::Fragment && !level;
    uint32_t mask = 0;
    std::vector<uint32_t> imageOperands;
    if (implicit && !isZeroConstant(amount)) {
        mask |= kImageOperandBias;
        imageOperands.push_back(value(amount));
    }
    if (!implicit) {
        mask |= kImageOperandLod;
        imageOperands.push_back(level ? value(amount) : splatConstant(mFloat, 0, 0.0));
    }
    if (!isZeroConstant(offset)) {
        // 상수가 아닌 오프셋은 받지 않는다: SPIR-V Offset 피연산자는 Vulkan에서 gather 명령에만 쓸 수 있고
        // (VUID-RuntimeSpirv-Offset-10213, WI-17.003에서 spirv-val로 확인), 좌표로 흉내 내면 mip 단계 선택이 달라진다.
        if (offset.kind != ir::ValueKind::Constant) {
            unsupported(call + " with a non-constant offset");
        }
        mask |= kImageOperandConstOffset;
        imageOperands.push_back(value(offset));
    }
    if (!isZeroConstant(minLod)) {
        mask |= kImageOperandMinLod;
        mCapabilities.insert(Capability::MinLod);
        imageOperands.push_back(value(minLod));
    }
    const uint32_t sampled = mWriter.newId();
    std::vector<uint32_t> operands = {texelVectorType(texture.texel), sampled, combined, coordinate};
    if (mask != 0) {
        operands.push_back(mask);
        operands.insert(operands.end(), imageOperands.begin(), imageOperands.end());
    }
    mWriter.emitWords(Section::Functions, implicit ? Op::ImageSampleImplicitLod : Op::ImageSampleExplicitLod, operands);
    mPairValues[index] = texelResult(texture, in.type, sampled, call);
}

// 텍스처와 샘플러를 묶은 값(OpSampledImage)
uint32_t Generator::sampledImage(const TextureVariable &texture, const ir::ValueRef &samplerRef, const std::string &call)
{
    const uint32_t image = mWriter.newId();
    op(Op::Load, {texture.imageType, image, texture.variable});
    const uint32_t sampler = loadSampler(samplerRef, call.c_str());
    auto sampledType = mSampledImageTypes.find(texture.imageType);
    if (sampledType == mSampledImageTypes.end()) {
        const uint32_t id = mWriter.newId();
        mWriter.emit(Section::TypesConstantsGlobals, Op::TypeSampledImage, {id, texture.imageType});
        sampledType = mSampledImageTypes.emplace(texture.imageType, id).first;
    }
    const uint32_t combined = mWriter.newId();
    op(Op::SampledImage, {sampledType->second, combined, image, sampler});
    return combined;
}

// @air.sample_texture_2d_grad.<T>(텍스처, 샘플러, 좌표, dPdx, dPdy, min_lod_clamp, i1 오프셋 있음, 오프셋, i32) → {T, i8}
// (WI-27.008, 시험 셰이더 IR로 확인). 기울기를 주는 표본은 어느 단계에서나 OpImageSampleExplicitLod + Grad다.
void Generator::emitSampleGrad(const ir::Instruction &in, uint32_t index)
{
    const std::string call = in.callee;
    if (in.operands.size() != 9) {
        unsupported(call + " with " + std::to_string(in.operands.size()) + " operands");
    }
    const TextureVariable &texture = textureOf(in.operands[0], call.c_str());
    if (texture.storage || texture.depth || texture.dim != Dim::Dim2D || texture.arrayed) {
        unsupported(call + " on a texture of another kind");
    }
    const uint32_t combined = sampledImage(texture, in.operands[1], call);
    uint32_t mask = kImageOperandGrad;
    std::vector<uint32_t> imageOperands = {value(in.operands[3]), value(in.operands[4])};
    const ir::ValueRef &offset = in.operands[7];
    if (!isZeroConstant(offset)) {
        if (offset.kind != ir::ValueKind::Constant) {
            unsupported(call + " with a non-constant offset");
        }
        mask |= kImageOperandConstOffset;
        imageOperands.push_back(value(offset));
    }
    const ir::ValueRef &minLod = in.operands[5];
    if (!isZeroConstant(minLod)) {
        mask |= kImageOperandMinLod;
        mCapabilities.insert(Capability::MinLod);
        imageOperands.push_back(value(minLod));
    }
    const uint32_t sampled = mWriter.newId();
    std::vector<uint32_t> operands = {texelVectorType(texture.texel), sampled, combined, value(in.operands[2]), mask};
    operands.insert(operands.end(), imageOperands.begin(), imageOperands.end());
    mWriter.emitWords(Section::Functions, Op::ImageSampleExplicitLod, operands);
    mPairValues[index] = texelResult(texture, in.type, sampled, call);
}

// 깊이 표본(WI-27.008, 시험 셰이더 IR로 확인. 샘플러 뒤의 i32 1은 깊이 함수에만 있음):
//   @air.sample_depth_2d.f32(텍스처, 샘플러, i32, 좌표, i1, 오프셋, i1 level, bias 또는 level, min_lod_clamp, i32) → {float, i8}
//   @air.sample_compare_depth_2d.f32(텍스처, 샘플러, i32, 좌표, 기준값, i1, 오프셋, i1 level, level, min_lod_clamp, i32)
//   배열(_array)은 좌표 뒤에 배열 번호(uint)가 하나 더 온다.
// 비교는 OpImageSampleDref*(샘플러의 compareOp는 번들이 MTLSamplerDescriptor.compareFunction·상수 샘플러에서 정함), 그냥
// 표본은 결과 벡터의 x다. 조각 단계가 아니면 Metal처럼 LOD 0으로 읽는다.
void Generator::emitDepthSample(const ir::Instruction &in, uint32_t index, bool compare, bool arrayed)
{
    const std::string call = in.callee;
    const size_t expected = (compare ? 11 : 10) + (arrayed ? 1 : 0);
    if (in.operands.size() != expected) {
        unsupported(call + " with " + std::to_string(in.operands.size()) + " operands");
    }
    const TextureVariable &texture = textureOf(in.operands[0], call.c_str());
    if (!texture.depth || texture.arrayed != arrayed) {
        unsupported(call + " on a texture that is not a matching depth texture");
    }
    const uint32_t combined = sampledImage(texture, in.operands[1], call);
    size_t next = 3;
    uint32_t coordinate = value(in.operands[next++]);
    if (arrayed) {
        const uint32_t layer = mWriter.newId();
        op(Op::ConvertUToF, {type(mFloat), layer, toUint32(in.operands[next++])});
        ir::Type v3;
        v3.kind = ir::TypeKind::Vector;
        v3.element = mFloat;
        v3.count = 3;
        const uint32_t packed = mWriter.newId();
        const uint32_t x = mWriter.newId();
        const uint32_t y = mWriter.newId();
        op(Op::CompositeExtract, {type(mFloat), x, coordinate, 0});
        op(Op::CompositeExtract, {type(mFloat), y, coordinate, 1});
        op(Op::CompositeConstruct, {type(mModule.internType(v3)), packed, x, y, layer});
        coordinate = packed;
    }
    const uint32_t reference = compare ? value(in.operands[next++]) : 0;
    ++next;  // i1(쓰임 미확인, 시험 셰이더에서 늘 true)
    const ir::ValueRef &offset = in.operands[next++];
    const bool level = constantBool(in.operands[next++], call);
    const ir::ValueRef &amount = in.operands[next++];
    const ir::ValueRef &minLod = in.operands[next++];
    const bool implicit = mFunction.stage == ir::Stage::Fragment && !level;
    uint32_t mask = 0;
    std::vector<uint32_t> imageOperands;
    if (implicit && !isZeroConstant(amount)) {
        mask |= kImageOperandBias;
        imageOperands.push_back(value(amount));
    }
    if (!implicit) {
        mask |= kImageOperandLod;
        imageOperands.push_back(level ? value(amount) : splatConstant(mFloat, 0, 0.0));
    }
    if (!isZeroConstant(offset)) {
        if (offset.kind != ir::ValueKind::Constant) {
            unsupported(call + " with a non-constant offset");
        }
        mask |= kImageOperandConstOffset;
        imageOperands.push_back(value(offset));
    }
    if (!isZeroConstant(minLod)) {
        mask |= kImageOperandMinLod;
        mCapabilities.insert(Capability::MinLod);
        imageOperands.push_back(value(minLod));
    }
    const uint32_t floatType = type(mFloat);
    uint32_t depthValue = mWriter.newId();
    if (compare) {
        std::vector<uint32_t> operands = {floatType, depthValue, combined, coordinate, reference};
        if (mask != 0) {
            operands.push_back(mask);
            operands.insert(operands.end(), imageOperands.begin(), imageOperands.end());
        }
        mWriter.emitWords(Section::Functions, implicit ? Op::ImageSampleDrefImplicitLod : Op::ImageSampleDrefExplicitLod, operands);
    } else {
        const uint32_t sampled = mWriter.newId();
        std::vector<uint32_t> operands = {type(mFloat4), sampled, combined, coordinate};
        if (mask != 0) {
            operands.push_back(mask);
            operands.insert(operands.end(), imageOperands.begin(), imageOperands.end());
        }
        mWriter.emitWords(Section::Functions, implicit ? Op::ImageSampleImplicitLod : Op::ImageSampleExplicitLod, operands);
        op(Op::CompositeExtract, {floatType, depthValue, sampled, 0});
    }
    mPairValues[index] = depthValue;
}

// AIR v28(macOS 26 컴파일러, WI-28.008, METAL-ANALYSIS MA-114)의 읽기 형식: 텍스처 뒤에 @air.get_read_sampler()의 결과
// (ptr addrspace(2))가, 좌표 뒤에 오프셋(정수 벡터)이 더 붙는다. Metal 소스의 read()에는 오프셋 인자가 없어 늘 0이다.
// 이 두 인자를 확인하고 빼서 v27 형식(인자 수 legacyCount)으로 맞춘다. 샘플러 포인터는 읽기 동작에 영향이 없다
// (읽기는 정수 좌표로 텍셀을 그대로 가져온다).
std::vector<ir::ValueRef> Generator::readOperands(const ir::Instruction &in, size_t legacyCount, size_t samplerAt, size_t offsetAt) const
{
    if (in.operands.size() == legacyCount) {
        return in.operands;
    }
    if (in.operands.size() != legacyCount + 2) {
        unsupported(in.callee + " with " + std::to_string(in.operands.size()) + " operands");
    }
    if (!isReadSampler(in.operands[samplerAt])) {
        unsupported(in.callee + " with a sampler operand that is not air.get_read_sampler");
    }
    // samplerAt·offsetAt은 v28 인자 번호다(오프셋은 좌표 바로 뒤).
    if (!isZeroConstant(in.operands[offsetAt])) {
        unsupported(in.callee + " with a texel offset other than 0");
    }
    std::vector<ir::ValueRef> operands;
    for (size_t i = 0; i < in.operands.size(); ++i) {
        if (i != samplerAt && i != offsetAt) {
            operands.push_back(in.operands[i]);
        }
    }
    return operands;
}

bool Generator::isReadSampler(const ir::ValueRef &ref) const
{
    return ref.kind == ir::ValueKind::Instruction && ref.index < mFunction.instructions.size() &&
           mFunction.instructions[ref.index].callee == "air.get_read_sampler";
}

// @air.read_depth_2d.f32(텍스처, i32, 좌표 uint2, LOD, i32 접근) → {float, i8}: OpImageFetch의 x (WI-27.008)
// v28: (텍스처, 읽기 샘플러, i32, 좌표, 오프셋, LOD, 접근) (WI-28.008)
void Generator::emitDepthRead(const ir::Instruction &original, uint32_t index)
{
    ir::Instruction in = original;
    in.operands = readOperands(original, 5, 1, 4);
    const std::string call = in.callee;
    const TextureVariable &texture = textureOf(in.operands[0], call.c_str());
    if (!texture.depth || texture.arrayed) {
        unsupported(call + " on a texture that is not depth2d");
    }
    const uint32_t image = mWriter.newId();
    op(Op::Load, {texture.imageType, image, texture.variable});
    const uint32_t fetched = mWriter.newId();
    op(Op::ImageFetch, {type(mFloat4), fetched, image, toUint32(in.operands[2]), kImageOperandLod, toUint32(in.operands[3])});
    const uint32_t depthValue = mWriter.newId();
    op(Op::CompositeExtract, {type(mFloat), depthValue, fetched, 0});
    mPairValues[index] = depthValue;
}

// @air.read_texture_2d[.i16].<T>(텍스처, 좌표, LOD, i32 접근) → {T, i8}. 표본·읽기 텍스처는 OpImageFetch,
// 읽기·쓰기 텍스처는 OpImageRead(LOD 0만). v28: (텍스처, 읽기 샘플러, 좌표, 오프셋, LOD, 접근) (WI-28.008)
void Generator::emitTextureRead(const ir::Instruction &original, uint32_t index)
{
    ir::Instruction in = original;
    in.operands = readOperands(original, 4, 1, 3);
    const std::string call = in.callee;
    const TextureVariable &texture = textureOf(in.operands[0], call.c_str());
    if (texture.dim != Dim::Dim2D || texture.arrayed) {
        unsupported(call + " on a texture of another kind");
    }
    const uint32_t image = mWriter.newId();
    op(Op::Load, {texture.imageType, image, texture.variable});
    const uint32_t coordinate = toUint32(in.operands[1]);
    const uint32_t read = mWriter.newId();
    if (texture.storage) {
        if (!isZeroConstant(in.operands[2])) {
            unsupported(call + " with a LOD on a read_write texture");
        }
        op(Op::ImageRead, {texelVectorType(texture.texel), read, image, coordinate});
    } else {
        op(Op::ImageFetch, {texelVectorType(texture.texel), read, image, coordinate, kImageOperandLod, toUint32(in.operands[2])});
    }
    mPairValues[index] = texelResult(texture, in.type, read, call);
}

// @air.write_texture_2d[.i16].<T>(텍스처, 좌표, 값, LOD, i32 접근)
void Generator::emitTextureWrite(const ir::Instruction &in)
{
    const std::string call = in.callee;
    if (in.operands.size() != 5) {
        unsupported(call + " with " + std::to_string(in.operands.size()) + " operands");
    }
    const TextureVariable &texture = textureOf(in.operands[0], call.c_str());
    if (!texture.storage || texture.dim != Dim::Dim2D || texture.arrayed) {
        unsupported(call + " on a texture that is not a writable 2D texture");
    }
    if (!isZeroConstant(in.operands[3])) {
        unsupported(call + " with a LOD other than 0");
    }
    const ir::TypeId valueType = operandType(in.operands[2]);
    const ir::Type &t = irType(valueType);
    const ir::Type &scalar = scalarOf(valueType);
    const ir::TypeKind expected = texture.texel == TexelKind::Float ? ir::TypeKind::Float : ir::TypeKind::Int;
    if (t.kind != ir::TypeKind::Vector || t.count != 4 || scalar.kind != expected || (scalar.bits != 32 && scalar.bits != 16)) {
        unsupported(call + " writing " + typeName(valueType), "only 4-element float, half, int and short values");
    }
    uint32_t texel = value(in.operands[2]);
    if (scalar.bits != 32) {
        const uint32_t widened = mWriter.newId();
        const Op widen = texture.texel == TexelKind::Float ? Op::FConvert : texture.texel == TexelKind::Int ? Op::SConvert : Op::UConvert;
        op(widen, {texture.texel == TexelKind::Float ? type(mFloat4) : texelVectorType(TexelKind::Uint), widened, texel});
        texel = widened;
    }
    if (texture.texel == TexelKind::Int) {
        const uint32_t signedTexel = mWriter.newId();
        op(Op::Bitcast, {texelVectorType(TexelKind::Int), signedTexel, texel});
        texel = signedTexel;
    }
    const uint32_t image = mWriter.newId();
    op(Op::Load, {texture.imageType, image, texture.variable});
    op(Op::ImageWrite, {image, toUint32(in.operands[1]), texel});
}

// @air.get_width·get_height_texture_2d(텍스처, LOD), @air.get_num_mip_levels_texture_2d(텍스처)
void Generator::emitTextureQuery(const ir::Instruction &in, uint32_t result, const std::string &what)
{
    const std::string call = in.callee;
    const bool levels = what == "get_num_mip_levels";
    if (in.operands.size() != (levels ? 1u : 2u)) {
        unsupported(call + " with " + std::to_string(in.operands.size()) + " operands");
    }
    const TextureVariable &texture = textureOf(in.operands[0], call.c_str());
    if (texture.dim != Dim::Dim2D || texture.arrayed) {
        unsupported(call + " on a texture of another kind");
    }
    mCapabilities.insert(Capability::ImageQuery);
    const uint32_t image = mWriter.newId();
    op(Op::Load, {texture.imageType, image, texture.variable});
    if (levels) {
        if (texture.storage) {
            unsupported(call + " on a read_write texture");
        }
        op(Op::ImageQueryLevels, {type(in.type), result, image});
        return;
    }
    const uint32_t size = mWriter.newId();
    if (texture.storage) {
        if (!isZeroConstant(in.operands[1])) {
            unsupported(call + " with a LOD on a read_write texture");
        }
        op(Op::ImageQuerySize, {type(mUint2), size, image});
    } else {
        op(Op::ImageQuerySizeLod, {type(mUint2), size, image, toUint32(in.operands[1])});
    }
    op(Op::CompositeExtract, {type(in.type), result, size, what == "get_width" ? 0u : 1u});
}

// 정수 수학(@air.<이름>.<u|s>.<형식>, WI-16.003): min·max·clamp·abs → GLSL.std.450의 U·S 변형. 부호는 이름의 u·s가 정한다
// (SPIR-V 형식은 늘 부호 없음이고 GLSL.std.450의 S 명령은 값을 부호 있는 수로 본다).
bool Generator::emitIntegerMath(const ir::Instruction &in, uint32_t result, const std::string &name)
{
    const std::string prefix = "air." + name + ".";
    if (in.callee.rfind(prefix, 0) != 0 || in.callee.size() < prefix.size() + 2 || in.callee[prefix.size() + 1] != '.') {
        return false;
    }
    const char kind = in.callee[prefix.size()];
    if (kind != 'u' && kind != 's') {
        return false;
    }
    const bool isSigned = kind == 's';
    GlslOp glslOp = GlslOp::SAbs;
    size_t arguments = 2;
    if (name == "min") {
        glslOp = isSigned ? GlslOp::SMin : GlslOp::UMin;
    } else if (name == "max") {
        glslOp = isSigned ? GlslOp::SMax : GlslOp::UMax;
    } else if (name == "clamp") {
        glslOp = isSigned ? GlslOp::SClamp : GlslOp::UClamp;
        arguments = 3;
    } else if (name == "abs") {
        arguments = 1;
        if (in.operands.size() != 1) {
            return false;
        }
        if (!isSigned) {
            op(Op::CopyObject, {type(in.type), result, value(in.operands[0])});  // 부호 없는 수의 abs는 그 값
            return true;
        }
        glslOp = GlslOp::SAbs;
    } else {
        return false;
    }
    if (in.operands.size() != arguments) {
        return false;
    }
    std::vector<uint32_t> operands = {type(in.type), result, glsl(), static_cast<uint32_t>(glslOp)};
    for (const ir::ValueRef &argument : in.operands) {
        operands.push_back(value(argument));
    }
    mWriter.emitWords(Section::Functions, Op::ExtInst, operands);
    return true;
}

// 묶기·풀기(WI-16.003): @air.unpack.<unorm|snorm><4x8|2x16>.<v4f32|v4f16|v2f32|v2f16>(i32),
// @air.pack.<unorm|snorm><4x8|2x16>.<형식>(값) → GLSL.std.450 Pack·Unpack. half는 float로 넓히거나 좁힌다.
bool Generator::emitPack(const ir::Instruction &in, uint32_t result)
{
    struct Entry {
        const char *name;
        GlslOp pack;
        GlslOp unpack;
        uint32_t count;
    };
    static const Entry kTable[] = {
        {"unorm4x8", GlslOp::PackUnorm4x8, GlslOp::UnpackUnorm4x8, 4},
        {"snorm4x8", GlslOp::PackSnorm4x8, GlslOp::UnpackSnorm4x8, 4},
        {"unorm2x16", GlslOp::PackUnorm2x16, GlslOp::UnpackUnorm2x16, 2},
        {"snorm2x16", GlslOp::PackSnorm2x16, GlslOp::UnpackSnorm2x16, 2},
    };
    const bool unpack = in.callee.rfind("air.unpack.", 0) == 0;
    const std::string rest = in.callee.substr(unpack ? 11 : 9);
    const std::string format = rest.substr(0, rest.find('.'));
    const Entry *entry = nullptr;
    for (const Entry &e : kTable) {
        if (format == e.name) {
            entry = &e;
        }
    }
    if (entry == nullptr || in.operands.size() != 1) {
        return false;
    }
    ir::Type floatVector;
    floatVector.kind = ir::TypeKind::Vector;
    floatVector.element = mFloat;
    floatVector.count = entry->count;
    const ir::TypeId wide = mModule.internType(floatVector);
    if (unpack) {
        const ir::Type &t = irType(in.type);
        const ir::Type &scalar = scalarOf(in.type);
        if (t.kind != ir::TypeKind::Vector || t.count != entry->count || scalar.kind != ir::TypeKind::Float) {
            return false;
        }
        const uint32_t unpacked = scalar.bits == 32 ? result : mWriter.newId();
        op(Op::ExtInst, {type(wide), unpacked, glsl(), static_cast<uint32_t>(entry->unpack), value(in.operands[0])});
        if (scalar.bits != 32) {
            op(Op::FConvert, {type(in.type), result, unpacked});
        }
        return true;
    }
    const ir::TypeId sourceType = operandType(in.operands[0]);
    const ir::Type &source = irType(sourceType);
    if (source.kind != ir::TypeKind::Vector || source.count != entry->count || scalarOf(sourceType).kind != ir::TypeKind::Float) {
        return false;
    }
    uint32_t operand = value(in.operands[0]);
    if (scalarOf(sourceType).bits != 32) {
        const uint32_t widened = mWriter.newId();
        op(Op::FConvert, {type(wide), widened, operand});
        operand = widened;
    }
    op(Op::ExtInst, {type(in.type), result, glsl(), static_cast<uint32_t>(entry->pack), operand});
    return true;
}

uint32_t Generator::glsl()
{
    if (mGlsl == 0) {
        mGlsl = mWriter.newId();
        mWriter.emitWithString(Section::ExtInstImports, Op::ExtInstImport, {mGlsl}, "GLSL.std.450");
    }
    return mGlsl;
}

// 실수 수학 내장 함수(@air.<이름>[.fast_]<형식>) → GLSL.std.450, OpDot, OpAny·OpAll, 미분. 처리하면 true.
bool Generator::emitMath(const ir::Instruction &in, uint32_t result, const std::string &name)
{
    struct Entry {
        const char *name;
        GlslOp op;
        size_t arguments;
    };
    static const Entry kTable[] = {
        {"fabs", GlslOp::FAbs, 1},          {"floor", GlslOp::Floor, 1},  {"ceil", GlslOp::Ceil, 1},
        {"fract", GlslOp::Fract, 1},        {"trunc", GlslOp::Trunc, 1},  {"round", GlslOp::Round, 1},
        {"rint", GlslOp::RoundEven, 1},
        {"sqrt", GlslOp::Sqrt, 1},          {"rsqrt", GlslOp::InverseSqrt, 1}, {"exp", GlslOp::Exp, 1},
        {"exp2", GlslOp::Exp2, 1},          {"log", GlslOp::Log, 1},      {"log2", GlslOp::Log2, 1},
        {"sin", GlslOp::Sin, 1},            {"cos", GlslOp::Cos, 1},      {"tan", GlslOp::Tan, 1},
        {"sign", GlslOp::FSign, 1},         {"fmin", GlslOp::FMin, 2},    {"fmax", GlslOp::FMax, 2},
        {"pow", GlslOp::Pow, 2},            {"powr", GlslOp::Pow, 2},     {"atan2", GlslOp::Atan2, 2},
        {"step", GlslOp::Step, 2},          {"clamp", GlslOp::FClamp, 3}, {"mix", GlslOp::FMix, 3},
        {"fma", GlslOp::Fma, 3},            {"smoothstep", GlslOp::SmoothStep, 3},
    };
    const ir::Type &resultScalar = scalarOf(in.type);
    const auto requireStage = [&](ir::Stage stage) {
        if (mFunction.stage != stage) {
            unsupported("call to " + in.callee + " outside a fragment function");
        }
    };
    if (name == "dot" && in.operands.size() == 2 && resultScalar.kind == ir::TypeKind::Float) {
        op(Op::Dot, {type(in.type), result, value(in.operands[0]), value(in.operands[1])});
        return true;
    }
    if ((name == "any" || name == "all") && in.operands.size() == 1 && resultScalar.kind == ir::TypeKind::Bool) {
        const ir::Type &operand = irType(operandType(in.operands[0]));
        if (operand.kind != ir::TypeKind::Vector) {
            op(Op::CopyObject, {type(in.type), result, value(in.operands[0])});  // 스칼라 bool은 그 값
        } else {
            op(name == "any" ? Op::Any : Op::All, {type(in.type), result, value(in.operands[0])});
        }
        return true;
    }
    if ((name == "dfdx" || name == "dfdy" || name == "fwidth") && in.operands.size() == 1) {
        requireStage(ir::Stage::Fragment);
        const Op opcode = name == "dfdx" ? Op::DPdx : name == "dfdy" ? Op::DPdy : Op::Fwidth;
        if (resultScalar.kind == ir::TypeKind::Float && resultScalar.bits == 16) {
            // 미분 명령은 32비트 실수만 받는다(SPIR-V §3.52.19). half는 넓혀 계산하고 좁힌다(QuartzCore 조각 함수, WI-17.003).
            const ir::Type &t = irType(in.type);
            ir::TypeId wide = mFloat;
            if (t.kind == ir::TypeKind::Vector) {
                ir::Type v;
                v.kind = ir::TypeKind::Vector;
                v.element = mFloat;
                v.count = t.count;
                wide = mModule.internType(v);
            }
            const uint32_t widened = mWriter.newId();
            op(Op::FConvert, {type(wide), widened, value(in.operands[0])});
            const uint32_t derived = mWriter.newId();
            op(opcode, {type(wide), derived, widened});
            op(Op::FConvert, {type(in.type), result, derived});
            return true;
        }
        op(opcode, {type(in.type), result, value(in.operands[0])});
        return true;
    }
    if (name == "pack" || name == "unpack") {
        return emitPack(in, result);
    }
    if (resultScalar.kind == ir::TypeKind::Int) {
        return emitIntegerMath(in, result, name);
    }
    if (resultScalar.kind != ir::TypeKind::Float) {
        return false;
    }
    // 인자 셋의 min·max·median(@air.fast_fmax3.f32 등, QuartzCore UberShader, WI-17.003): 두 인자 명령을 이어 붙인다.
    if ((name == "fmin3" || name == "fmax3" || name == "fmedian3") && in.operands.size() == 3) {
        const uint32_t t = type(in.type);
        const uint32_t a = value(in.operands[0]), b = value(in.operands[1]), c = value(in.operands[2]);
        auto pair = [&](GlslOp glslOp, uint32_t x, uint32_t y, uint32_t into) {
            const uint32_t id = into != 0 ? into : mWriter.newId();
            op(Op::ExtInst, {t, id, glsl(), static_cast<uint32_t>(glslOp), x, y});
            return id;
        };
        if (name == "fmin3") {
            pair(GlslOp::FMin, pair(GlslOp::FMin, a, b, 0), c, result);
        } else if (name == "fmax3") {
            pair(GlslOp::FMax, pair(GlslOp::FMax, a, b, 0), c, result);
        } else {
            // median(a, b, c) = max(min(a, b), min(max(a, b), c))
            const uint32_t low = pair(GlslOp::FMin, a, b, 0);
            const uint32_t high = pair(GlslOp::FMax, a, b, 0);
            pair(GlslOp::FMax, low, pair(GlslOp::FMin, high, c, 0), result);
        }
        return true;
    }
    if (name == "saturate" && in.operands.size() == 1) {
        op(Op::ExtInst, {type(in.type), result, glsl(), static_cast<uint32_t>(GlslOp::FClamp), value(in.operands[0]),
                         splatConstant(in.type, 0, 0.0), splatConstant(in.type, 0, 1.0)});
        return true;
    }
    for (const Entry &entry : kTable) {
        if (name == entry.name && in.operands.size() == entry.arguments) {
            std::vector<uint32_t> operands = {type(in.type), result, glsl(), static_cast<uint32_t>(entry.op)};
            for (const ir::ValueRef &argument : in.operands) {
                operands.push_back(value(argument));
            }
            mWriter.emitWords(Section::Functions, Op::ExtInst, operands);
            return true;
        }
    }
    return false;
}

// ---------------------------------------------------------------- 원자 연산 (WI-27.002, METAL-DESIGN §5.9, MA-109)

// 원자 연산의 대상 워드 포인터와 범위. 장치 메모리는 Device, threadgroup 메모리는 Workgroup 범위다. 버퍼·threadgroup 메모리는
// 32비트 워드 배열이라 워드 하나에 원자 명령을 그대로 쓴다.
uint32_t Generator::atomicWordPointer(const ir::ValueRef &ref, const std::string &call, Scope &scope)
{
    const PointerValue pointer = pointerOf(ref);
    const PointerBase &base = mBases.at(pointer.base);
    if (base.storage == StorageClass::StorageBuffer) {
        scope = Scope::Device;
    } else if (base.storage == StorageClass::Workgroup) {
        scope = Scope::Workgroup;
    } else {
        unsupported(call + " on memory that is not a buffer or threadgroup memory");
    }
    return wordPointer(pointer, wordIndexAt(pointer, 0));
}

// 실수 더하기·빼기의 비교 교환 반복. 장치에 VK_EXT_shader_atomic_float가 없어서(MA-109) 진입 함수 뒤의 보조 함수로 만든다.
// 진입 함수의 블록 구조를 바꾸지 않으려고 함수로 뺐다. Vulkan 논리 주소 지정에서는 포인터를 함수 인자로 넘길 수 없어
// 기준 메모리(전역 변수)마다 함수를 따로 두고 워드 번호를 받는다. 돌려주는 값은 바꾸기 전 값의 비트다.
//   uint helper(uint word, uint valueBits) { expected = atomicLoad(base[word]);
//     loop { next = bits(float(expected) ± float(valueBits)); seen = atomicCompareExchange(base[word], next, expected);
//            if (seen == expected) break; expected = seen; } return expected; }
uint32_t Generator::atomicFloatHelper(uint32_t baseIndex, bool subtract)
{
    const auto key = std::make_pair(baseIndex, subtract);
    const auto found = mAtomicFloatHelpers.find(key);
    if (found != mAtomicFloatHelpers.end()) {
        return found->second;
    }
    const PointerBase &base = mBases.at(baseIndex);
    const Scope scope = base.storage == StorageClass::Workgroup ? Scope::Workgroup : Scope::Device;
    const uint32_t uintType = wordType();
    const uint32_t floatType = scalarType(ir::TypeKind::Float, 32);
    const uint32_t boolType = scalarType(ir::TypeKind::Bool, 1);
    if (mAtomicHelperType == 0) {
        mAtomicHelperType = mWriter.newId();
        mWriter.emit(Section::TypesConstantsGlobals, Op::TypeFunction, {mAtomicHelperType, uintType, uintType, uintType});
    }
    const uint32_t functionType = mAtomicHelperType;
    const uint32_t function = mWriter.newId();
    const uint32_t word = mWriter.newId();
    const uint32_t valueBits = mWriter.newId();
    const uint32_t entry = mWriter.newId();
    const uint32_t header = mWriter.newId();
    const uint32_t body = mWriter.newId();
    const uint32_t continueBlock = mWriter.newId();
    const uint32_t merge = mWriter.newId();
    const uint32_t pointer = mWriter.newId();
    const uint32_t initial = mWriter.newId();
    const uint32_t expected = mWriter.newId();
    const uint32_t current = mWriter.newId();
    const uint32_t operand = mWriter.newId();
    const uint32_t combined = mWriter.newId();
    const uint32_t next = mWriter.newId();
    const uint32_t seen = mWriter.newId();
    const uint32_t done = mWriter.newId();
    const uint32_t scopeId = uintId(static_cast<uint32_t>(scope));
    const uint32_t relaxed = uintId(kSemanticsRelaxed);
    const auto emit = [&](Op opcode, std::initializer_list<uint32_t> operands) {
        mWriter.emit(Section::HelperFunctions, opcode, operands);
    };
    emit(Op::Function, {uintType, function, kFunctionControlNone, functionType});
    emit(Op::FunctionParameter, {uintType, word});
    emit(Op::FunctionParameter, {uintType, valueBits});
    emit(Op::Label, {entry});
    if (base.storage == StorageClass::StorageBuffer) {
        emit(Op::AccessChain, {pointerType(StorageClass::StorageBuffer, uintType), pointer, base.variable, uintId(0), word});
    } else {
        emit(Op::AccessChain, {pointerType(base.storage, uintType), pointer, base.variable, word});
    }
    emit(Op::AtomicLoad, {uintType, initial, pointer, scopeId, relaxed});
    emit(Op::Branch, {header});
    emit(Op::Label, {header});
    emit(Op::Phi, {uintType, expected, initial, entry, seen, continueBlock});
    constexpr uint32_t kLoopControlNone = 0;
    emit(Op::LoopMerge, {merge, continueBlock, kLoopControlNone});
    emit(Op::Branch, {body});
    emit(Op::Label, {body});
    emit(Op::Bitcast, {floatType, current, expected});
    emit(Op::Bitcast, {floatType, operand, valueBits});
    emit(subtract ? Op::FSub : Op::FAdd, {floatType, combined, current, operand});
    emit(Op::Bitcast, {uintType, next, combined});
    emit(Op::AtomicCompareExchange, {uintType, seen, pointer, scopeId, relaxed, relaxed, next, expected});
    emit(Op::IEqual, {boolType, done, seen, expected});
    emit(Op::BranchConditional, {done, merge, continueBlock});
    emit(Op::Label, {continueBlock});
    emit(Op::Branch, {header});
    emit(Op::Label, {merge});
    emit(Op::ReturnValue, {expected});
    emit(Op::FunctionEnd, {});
    mAtomicFloatHelpers[key] = function;
    return function;
}

// @air.atomic.<global|local>.<연산>[.<u|s>].<i32|f32>(포인터, ...값, i32 순서..., i32 범위, i1 volatile) (MA-109):
//   읽고 고치기(add·sub·min·max·and·or·xor·xchg): (포인터, 값, 순서, 범위, volatile) → 이전 값
//   load: (포인터, 순서, 범위, volatile) → 값 / store: (포인터, 값, 순서, 범위, volatile)
//   cmpxchg.weak: (포인터, 기대값 포인터, 새 값, 성공 순서, 실패 순서, 범위, volatile) → 이전 값. 기대값 포인터에는 이전 값을
//   써 준다(호출한 쪽이 이전 값과 기대값을 비교해 성공을 판단한다, 시험 커널 IR로 확인).
// 순서는 relaxed(0)만 받는다. 범위는 피연산자가 아니라 메모리 종류로 정한다(장치 Device, threadgroup Workgroup).
// 처리하지 않는 이름이면 false(호출한 쪽이 이름을 담아 거절한다).
bool Generator::emitAtomic(const ir::Instruction &in, uint32_t result)
{
    std::vector<std::string> parts;
    for (size_t start = 0;;) {
        const size_t dot = in.callee.find('.', start);
        parts.push_back(in.callee.substr(start, dot == std::string::npos ? std::string::npos : dot - start));
        if (dot == std::string::npos) {
            break;
        }
        start = dot + 1;
    }
    // air . atomic . <space> . <op> [. weak|strong] [. u|s] . <type>
    if (parts.size() < 5 || (parts[2] != "global" && parts[2] != "local")) {
        return false;
    }
    std::string operation = parts[3];
    size_t next = 4;
    if (operation == "cmpxchg") {
        if (parts[next] != "weak" && parts[next] != "strong") {
            return false;
        }
        ++next;
    }
    bool isSigned = false;
    if (parts[next] == "u" || parts[next] == "s") {
        isSigned = parts[next] == "s";
        ++next;
    }
    if (next + 1 != parts.size()) {
        return false;
    }
    const std::string &valueType = parts[next];
    const bool isFloat = valueType == "f32";
    if (valueType != "i32" && !isFloat) {
        return false;  // 64비트 원자 연산은 쓰임이 없어 아직 넣지 않았다(MA-109)
    }
    const bool isLoad = operation == "load";
    const bool isStore = operation == "store";
    const bool isCompareExchange = operation == "cmpxchg";
    // 순서 피연산자: 읽고 고치기·store는 2번, load는 1번, cmpxchg는 3·4번
    const size_t expectedOperands = isLoad ? 4 : isCompareExchange ? 7 : 5;
    if (in.operands.size() != expectedOperands) {
        unsupported("call to " + in.callee + " with " + std::to_string(in.operands.size()) + " operands");
    }
    const size_t firstOrder = isLoad ? 1 : isCompareExchange ? 3 : 2;
    const size_t lastOrder = isCompareExchange ? 4 : firstOrder;
    for (size_t k = firstOrder; k <= lastOrder; ++k) {
        if (!isZeroConstant(in.operands[k])) {
            unsupported("call to " + in.callee + " with a memory order other than relaxed");
        }
    }
    Scope scope = Scope::Device;
    const uint32_t pointer = atomicWordPointer(in.operands[0], in.callee, scope);
    const uint32_t scopeId = uintId(static_cast<uint32_t>(scope));
    const uint32_t relaxed = uintId(kSemanticsRelaxed);
    const uint32_t uintType = wordType();
    const auto asWord = [&](const ir::ValueRef &ref) {
        const uint32_t v = value(ref);
        if (!isFloat) {
            return v;
        }
        const uint32_t cast = mWriter.newId();
        op(Op::Bitcast, {uintType, cast, v});
        return cast;
    };
    const auto finish = [&](uint32_t word) {
        // 결과는 미리 정한 id로: 정수는 같은 형식이라 복사, 실수는 비트 변환
        op(isFloat ? Op::Bitcast : Op::CopyObject, {type(in.type), result, word});
    };
    if (isLoad) {
        const uint32_t loaded = mWriter.newId();
        op(Op::AtomicLoad, {uintType, loaded, pointer, scopeId, relaxed});
        finish(loaded);
        return true;
    }
    if (isStore) {
        op(Op::AtomicStore, {pointer, scopeId, relaxed, asWord(in.operands[1])});
        return true;
    }
    if (isCompareExchange) {
        if (isFloat) {
            unsupported("call to " + in.callee);
        }
        const PointerValue expectedPointer = pointerOf(in.operands[1]);
        const uint32_t expectedWordPointer = wordPointer(expectedPointer, wordIndexAt(expectedPointer, 0));
        const uint32_t expected = mWriter.newId();
        op(Op::Load, {uintType, expected, expectedWordPointer});
        const uint32_t old = mWriter.newId();
        op(Op::AtomicCompareExchange, {uintType, old, pointer, scopeId, relaxed, relaxed, value(in.operands[2]), expected});
        // 실패하면 기대값이 현재 값으로 바뀐다. 성공하면 old == expected라 같은 값을 쓴다.
        op(Op::Store, {expectedWordPointer, old});
        finish(old);
        return true;
    }
    if (isFloat) {
        if (operation != "add" && operation != "sub" && operation != "xchg") {
            unsupported("call to " + in.callee);
        }
        if (operation == "xchg") {
            const uint32_t old = mWriter.newId();
            op(Op::AtomicExchange, {uintType, old, pointer, scopeId, relaxed, asWord(in.operands[1])});
            finish(old);
            return true;
        }
        const PointerValue target = pointerOf(in.operands[0]);
        const uint32_t helper = atomicFloatHelper(target.base, operation == "sub");
        const uint32_t old = mWriter.newId();
        op(Op::FunctionCall, {uintType, old, helper, wordIndexAt(target, 0), asWord(in.operands[1])});
        finish(old);
        return true;
    }
    Op opcode;
    if (operation == "add") {
        opcode = Op::AtomicIAdd;
    } else if (operation == "sub") {
        opcode = Op::AtomicISub;
    } else if (operation == "min") {
        opcode = isSigned ? Op::AtomicSMin : Op::AtomicUMin;
    } else if (operation == "max") {
        opcode = isSigned ? Op::AtomicSMax : Op::AtomicUMax;
    } else if (operation == "and") {
        opcode = Op::AtomicAnd;
    } else if (operation == "or") {
        opcode = Op::AtomicOr;
    } else if (operation == "xor") {
        opcode = Op::AtomicXor;
    } else if (operation == "xchg") {
        opcode = Op::AtomicExchange;
    } else {
        return false;
    }
    const uint32_t old = mWriter.newId();
    op(opcode, {uintType, old, pointer, scopeId, relaxed, value(in.operands[1])});
    finish(old);
    return true;
}

// ---------------------------------------------------------------- SIMD 그룹·quad (WI-27.003, METAL-DESIGN §5.9, MA-109)

uint32_t Generator::subgroupBuiltinVariable(BuiltIn builtIn)
{
    const auto found = mSubgroupBuiltins.find(builtIn);
    if (found != mSubgroupBuiltins.end()) {
        return found->second;
    }
    // uint 내장 입력 변수(subgroup 번호들, LocalInvocationIndex). Vulkan은 같은 BuiltIn의 입력 변수를 둘 둘 수 없으므로
    // 하나만 만든다(builtinInput은 uvec3용이라 따로 둔다).
    const uint32_t variable = interfaceVariable(StorageClass::Input, mUint);
    decorate(variable, Decoration::BuiltIn, {static_cast<uint32_t>(builtIn)});
    mSubgroupBuiltins[builtIn] = variable;
    return variable;
}

uint32_t Generator::loadSubgroupBuiltin(BuiltIn builtIn)
{
    mCapabilities.insert(Capability::GroupNonUniform);
    const uint32_t loaded = mWriter.newId();
    op(Op::Load, {type(mUint), loaded, subgroupBuiltinVariable(builtIn)});
    return loaded;
}

uint32_t Generator::subgroupShuffle(uint32_t valueType, uint32_t value, uint32_t index)
{
    mCapabilities.insert(Capability::GroupNonUniformShuffle);
    const uint32_t result = mWriter.newId();
    op(Op::GroupNonUniformShuffle, {valueType, result, uintId(static_cast<uint32_t>(Scope::Subgroup)), value, index});
    return result;
}

// @air.simd_<이름>[.<u|s>].<형식>, @air.quad_<이름>…, @air.get_simdgroup_size.<형식>, @air.simdgroup.barrier(플래그, 범위).
// 축소·스캔은 GroupNonUniform 산술, shuffle 계열은 레인 번호를 계산해 OpGroupNonUniformShuffle 하나로 만든다(범위 밖 레인은
// Metal처럼 자기 값을 유지: shuffle_down의 위쪽 delta개, shuffle_up의 아래쪽 delta개). quad는 subgroup 안 연속 4레인이다.
// 처리하지 않는 이름이면 false.
bool Generator::emitSimd(const ir::Instruction &in, uint32_t result)
{
    const std::string &callee = in.callee;
    const uint32_t uintType = type(mUint);
    const uint32_t boolType = scalarType(ir::TypeKind::Bool, 1);
    const uint32_t subgroup = uintId(static_cast<uint32_t>(Scope::Subgroup));
    if (callee == "air.simdgroup.barrier") {
        if (in.operands.size() != 2 || in.operands[0].kind != ir::ValueKind::Constant) {
            unsupported("air.simdgroup.barrier with non-constant flags");
        }
        const uint64_t flags = mModule.constants.at(in.operands[0].index).intBits;
        constexpr uint64_t kDeviceMemory = 1;
        constexpr uint64_t kThreadgroupMemory = 2;
        if ((flags & ~(kDeviceMemory | kThreadgroupMemory)) != 0) {
            unsupported("air.simdgroup.barrier memory flags " + std::to_string(flags));
        }
        uint32_t semantics = flags == 0 ? 0 : kSemanticsAcquireRelease;
        if ((flags & kThreadgroupMemory) != 0) {
            semantics |= kSemanticsWorkgroupMemory;
        }
        if ((flags & kDeviceMemory) != 0) {
            semantics |= kSemanticsUniformMemory;
        }
        const Scope memoryScope = (flags & kDeviceMemory) != 0 ? Scope::Device : Scope::Workgroup;
        op(Op::ControlBarrier, {subgroup, uintId(static_cast<uint32_t>(memoryScope)), uintId(semantics)});
        return true;
    }
    if (callee.rfind("air.get_simdgroup_size.", 0) == 0) {
        const uint32_t size = loadSubgroupBuiltin(BuiltIn::SubgroupSize);
        const ir::Type &t = irType(in.type);
        op(t.kind == ir::TypeKind::Int && t.bits == 32 ? Op::CopyObject : Op::UConvert, {type(in.type), result, size});
        return true;
    }
    const bool isSimd = callee.rfind("air.simd_", 0) == 0;
    const bool isQuad = callee.rfind("air.quad_", 0) == 0;
    if (!isSimd && !isQuad) {
        return false;
    }
    // 이름과 꼬리(.u|.s, 형식) 나누기
    const std::string rest = callee.substr(isSimd ? 9 : 9);  // "air.simd_" 또는 "air.quad_" 뒤
    const size_t dot = rest.find('.');
    const std::string name = rest.substr(0, dot);
    const bool isSigned = rest.find(".s.") != std::string::npos;
    const ir::Type &scalar = scalarOf(in.type);
    const bool isFloat = scalar.kind == ir::TypeKind::Float;
    const uint32_t resultType = type(in.type);
    const auto lane = [&]() { return loadSubgroupBuiltin(BuiltIn::SubgroupLocalInvocationId); };
    const auto bin = [&](Op opcode, uint32_t t, uint32_t a, uint32_t b) {
        const uint32_t r = mWriter.newId();
        op(opcode, {t, r, a, b});
        return r;
    };
    const auto select = [&](uint32_t t, uint32_t condition, uint32_t a, uint32_t b) {
        const uint32_t r = mWriter.newId();
        op(Op::Select, {t, r, condition, a, b});
        return r;
    };
    const auto shuffleTo = [&](uint32_t index) {
        const uint32_t shuffled = subgroupShuffle(resultType, value(in.operands.at(0)), index);
        op(Op::CopyObject, {resultType, result, shuffled});
    };
    // 축소·스캔
    struct Arith {
        const char *name;
        Op intOp;
        Op signedOp;
        Op floatOp;
    };
    static const Arith kArith[] = {
        {"sum", Op::GroupNonUniformIAdd, Op::GroupNonUniformIAdd, Op::GroupNonUniformFAdd},
        {"product", Op::GroupNonUniformIMul, Op::GroupNonUniformIMul, Op::GroupNonUniformFMul},
        {"max", Op::GroupNonUniformUMax, Op::GroupNonUniformSMax, Op::GroupNonUniformFMax},
        {"min", Op::GroupNonUniformUMin, Op::GroupNonUniformSMin, Op::GroupNonUniformFMin},
        {"and", Op::GroupNonUniformBitwiseAnd, Op::GroupNonUniformBitwiseAnd, Op::GroupNonUniformBitwiseAnd},
        {"or", Op::GroupNonUniformBitwiseOr, Op::GroupNonUniformBitwiseOr, Op::GroupNonUniformBitwiseOr},
        {"xor", Op::GroupNonUniformBitwiseXor, Op::GroupNonUniformBitwiseXor, Op::GroupNonUniformBitwiseXor},
    };
    for (const std::string prefix : {"", "prefix_inclusive_", "prefix_exclusive_"}) {
        for (const Arith &a : kArith) {
            if (name != prefix + a.name) {
                continue;
            }
            const bool bitwise = a.intOp == a.floatOp;
            if (in.operands.size() != 1 || (bitwise && (isFloat || scalar.kind != ir::TypeKind::Int)) ||
                (!prefix.empty() && isQuad)) {
                return false;
            }
            GroupOperation operation = GroupOperation::Reduce;
            if (prefix == "prefix_inclusive_") {
                operation = GroupOperation::InclusiveScan;
            } else if (prefix == "prefix_exclusive_") {
                operation = GroupOperation::ExclusiveScan;
            }
            if (isQuad) {
                operation = GroupOperation::ClusteredReduce;
                mCapabilities.insert(Capability::GroupNonUniformClustered);
            } else {
                mCapabilities.insert(Capability::GroupNonUniformArithmetic);
            }
            const Op opcode = isFloat ? a.floatOp : isSigned ? a.signedOp : a.intOp;
            std::vector<uint32_t> operands = {resultType, result, subgroup, static_cast<uint32_t>(operation),
                                              value(in.operands[0])};
            if (isQuad) {
                operands.push_back(uintId(4));
            }
            mWriter.emitWords(Section::Functions, opcode, operands);
            return true;
        }
    }
    // 투표
    if (name == "any" || name == "all") {
        if (in.operands.size() != 1 || !isBoolTyped(in.type)) {
            return false;
        }
        if (isSimd) {
            mCapabilities.insert(Capability::GroupNonUniformVote);
            op(name == "any" ? Op::GroupNonUniformAny : Op::GroupNonUniformAll, {boolType, result, subgroup, value(in.operands[0])});
            return true;
        }
        // quad: 0/1을 4레인 묶음으로 or·and 축소
        mCapabilities.insert(Capability::GroupNonUniformClustered);
        const uint32_t asUint = select(uintType, value(in.operands[0]), uintId(1), uintId(0));
        const uint32_t reduced = mWriter.newId();
        op(name == "any" ? Op::GroupNonUniformBitwiseOr : Op::GroupNonUniformBitwiseAnd,
           {uintType, reduced, subgroup, static_cast<uint32_t>(GroupOperation::ClusteredReduce), asUint, uintId(4)});
        op(Op::INotEqual, {boolType, result, reduced, uintId(0)});
        return true;
    }
    if (isSimd && name == "is_first" && in.operands.empty()) {
        op(Op::GroupNonUniformElect, {boolType, result, subgroup});
        mCapabilities.insert(Capability::GroupNonUniform);
        return true;
    }
    if (isSimd && name == "ballot" && in.operands.size() == 1) {
        // simd_vote의 비트(레인 i = 비트 i). subgroup 크기 64까지 담는다.
        const ir::Type &t = irType(in.type);
        if (t.kind != ir::TypeKind::Int || t.bits != 64) {
            return false;
        }
        mCapabilities.insert(Capability::GroupNonUniformBallot);
        ir::Type uvec4Ir;
        uvec4Ir.kind = ir::TypeKind::Vector;
        uvec4Ir.element = mUint;
        uvec4Ir.count = 4;
        const uint32_t uvec4Type = type(mModule.internType(uvec4Ir));  // 같은 형식은 한 번만 선언
        const uint32_t uvec4 = mWriter.newId();
        op(Op::GroupNonUniformBallot, {uvec4Type, uvec4, subgroup, value(in.operands[0])});
        const uint32_t pair = mWriter.newId();
        op(Op::VectorShuffle, {type(mUint2), pair, uvec4, uvec4, 0, 1});
        op(Op::Bitcast, {resultType, result, pair});
        return true;
    }
    if (isSimd && name == "broadcast_first" && in.operands.size() == 1) {
        mCapabilities.insert(Capability::GroupNonUniformBallot);
        op(Op::GroupNonUniformBroadcastFirst, {resultType, result, subgroup, value(in.operands[0])});
        return true;
    }
    // shuffle 계열: 두 번째 피연산자(레인·delta·마스크)는 ushort 또는 uint
    if (in.operands.size() < 2) {
        return false;
    }
    if (name == "shuffle_and_fill_down" || name == "shuffle_and_fill_up") {
        if (!isSimd || in.operands.size() != 4) {
            return false;
        }
        // 레인을 modulo개씩 나눈 묶음 안에서 아래(위)로 delta만큼 옮기고, 묶음 밖으로 나간 자리는 filling의 값으로 채운다.
        const uint32_t self = lane();
        const uint32_t delta = toUint32(in.operands[2]);
        const uint32_t modulo = toUint32(in.operands[3]);
        const uint32_t local = bin(Op::UMod, uintType, self, modulo);
        const uint32_t segment = bin(Op::ISub, uintType, self, local);
        uint32_t index = 0;
        uint32_t fromData = 0;
        if (name == "shuffle_and_fill_down") {
            const uint32_t j = bin(Op::IAdd, uintType, local, delta);
            fromData = bin(Op::ULessThan, boolType, j, modulo);
            const uint32_t wrapped = bin(Op::ISub, uintType, j, modulo);
            index = bin(Op::IAdd, uintType, segment, select(uintType, fromData, j, wrapped));
        } else {
            fromData = bin(Op::UGreaterThanEqual, boolType, local, delta);
            const uint32_t j = bin(Op::ISub, uintType, local, delta);
            const uint32_t wrapped = bin(Op::IAdd, uintType, j, modulo);
            index = bin(Op::IAdd, uintType, segment, select(uintType, fromData, j, wrapped));
        }
        const uint32_t data = subgroupShuffle(resultType, value(in.operands[0]), index);
        const uint32_t filling = subgroupShuffle(resultType, value(in.operands[1]), index);
        op(Op::Select, {resultType, result, fromData, data, filling});
        return true;
    }
    if (in.operands.size() != 2) {
        return false;
    }
    const uint32_t amount = toUint32(in.operands[1]);
    if (name == "shuffle" || name == "broadcast") {
        if (isSimd) {
            shuffleTo(amount);
            return true;
        }
        // quad_shuffle·quad_broadcast: 같은 quad의 레인
        const uint32_t base = bin(Op::BitwiseAnd, uintType, lane(), uintId(~3u));
        shuffleTo(bin(Op::BitwiseOr, uintType, base, bin(Op::BitwiseAnd, uintType, amount, uintId(3))));
        return true;
    }
    if (name == "shuffle_xor") {
        shuffleTo(bin(Op::BitwiseXor, uintType, lane(), isSimd ? amount : bin(Op::BitwiseAnd, uintType, amount, uintId(3))));
        return true;
    }
    if (name == "shuffle_down" || name == "shuffle_up" || name == "shuffle_rotate_down" || name == "shuffle_rotate_up") {
        const uint32_t self = lane();
        const uint32_t position = isSimd ? self : bin(Op::BitwiseAnd, uintType, self, uintId(3));
        const uint32_t width = isSimd ? loadSubgroupBuiltin(BuiltIn::SubgroupSize) : uintId(4);
        uint32_t target = 0;
        if (name == "shuffle_down") {
            const uint32_t moved = bin(Op::IAdd, uintType, position, amount);
            const uint32_t inside = bin(Op::ULessThan, boolType, moved, width);
            target = select(uintType, inside, bin(Op::IAdd, uintType, self, amount), self);
        } else if (name == "shuffle_up") {
            const uint32_t inside = bin(Op::UGreaterThanEqual, boolType, position, amount);
            target = select(uintType, inside, bin(Op::ISub, uintType, self, amount), self);
        } else {
            // 회전: 폭 안에서 돈다
            const uint32_t step = name == "shuffle_rotate_down" ? amount : bin(Op::ISub, uintType, width, bin(Op::UMod, uintType, amount, width));
            const uint32_t rotated = bin(Op::UMod, uintType, bin(Op::IAdd, uintType, position, step), width);
            target = bin(Op::IAdd, uintType, bin(Op::ISub, uintType, self, position), rotated);
        }
        shuffleTo(target);
        return true;
    }
    return false;
}

// AIR 내장 함수 호출. threadgroup barrier(커널, METAL-DESIGN §5.2)와 형 변환(air.convert.*, WI-15.004).

// @air.wg.barrier(i32 메모리 플래그, i32 범위): 기준 커널은 (2, 1) = threadgroup 메모리, threadgroup 범위(MA-27).
// 플래그 비트 1(장치 메모리)이 있으면 장치 메모리까지 동기화한다.
void Generator::emitCall(const ir::Instruction &in, uint32_t index)
{
    const uint32_t result = mResults.at(index);
    if (in.callee.rfind("llvm.lifetime.", 0) == 0) {
        return;  // 지역 변수의 수명 표시는 SPIR-V에 대응이 없고 의미에 영향이 없다(WI-17.002)
    }
    if (in.callee.rfind("air.convert.", 0) == 0) {
        emitConvert(in, result);
        return;
    }
    if (in.callee.rfind("air.atomic.", 0) == 0 && emitAtomic(in, result)) {
        return;
    }
    if ((in.callee.rfind("air.simd", 0) == 0 || in.callee.rfind("air.quad_", 0) == 0 ||
         in.callee.rfind("air.get_simdgroup_size.", 0) == 0) &&
        emitSimd(in, result)) {
        return;
    }
    // 텍스처(이름 뒤의 형식 접미사는 결과 형식이 정한다)
    const auto startsWith = [&](const char *prefix) { return in.callee.rfind(prefix, 0) == 0; };
    if (startsWith("air.sample_texture_2d_grad.")) {
        emitSampleGrad(in, index);
        return;
    }
    if (startsWith("air.sample_compare_depth_2d.") || startsWith("air.sample_depth_2d.") ||
        startsWith("air.sample_compare_depth_2d_array.") || startsWith("air.sample_depth_2d_array.")) {
        emitDepthSample(in, index, startsWith("air.sample_compare_"), in.callee.find("_array.") != std::string::npos);
        return;
    }
    if (startsWith("air.read_depth_2d.")) {
        emitDepthRead(in, index);
        return;
    }
    if (startsWith("air.sample_texture_2d.")) {
        emitSample(in, index, Dim::Dim2D, false);
        return;
    }
    if (startsWith("air.sample_texture_1d.")) {
        emitSample(in, index, Dim::Dim1D, false);
        return;
    }
    if (startsWith("air.sample_texture_3d.")) {
        // 3D 텍스처(QuartzCore 3D LUT, WI-17.003): 인자 배치는 2D와 같다(좌표 float3, 오프셋 int3)
        emitSample(in, index, Dim::Dim3D, false);
        return;
    }
    if (startsWith("air.sample_texture_1d_array.")) {
        emitSample(in, index, Dim::Dim1D, true);
        return;
    }
    if (startsWith("air.read_texture_2d.")) {
        emitTextureRead(in, index);
        return;
    }
    if (startsWith("air.write_texture_2d.")) {
        emitTextureWrite(in);
        return;
    }
    for (const char *query : {"get_width", "get_height", "get_num_mip_levels"}) {
        if (in.callee == std::string("air.") + query + "_texture_2d") {
            emitTextureQuery(in, result, query);
            return;
        }
    }
    if (in.callee == "air.get_read_sampler") {
        // v28 읽기 형식의 샘플러 포인터(WI-28.008). 값을 만들지 않고, 읽기 호출이 인자로 받을 때 확인하고 뺀다.
        if (!in.operands.empty()) {
            unsupported("air.get_read_sampler with operands");
        }
        return;
    }
    if (in.callee == "air.discard_fragment") {
        if (mFunction.stage != ir::Stage::Fragment) {
            unsupported("air.discard_fragment outside a fragment function");
        }
        // Metal의 discard_fragment는 이후 출력을 버린다. 미분이 남도록 끝내지 않고 helper 호출로 바꾼다(METAL-DESIGN §5.6).
        op(Op::DemoteToHelperInvocation, {});
        mCapabilities.insert(Capability::DemoteToHelperInvocation);
        mDemote = true;
        return;
    }
    if (in.callee.rfind("air.", 0) == 0) {
        std::string name = in.callee.substr(4);
        if (name.rfind("fast_", 0) == 0) {
            name = name.substr(5);  // 빠른 수학 변형도 같은 명령으로(fast-math 정밀도 차이는 두 API 모두 허용 범위)
        }
        name = name.substr(0, name.find('.'));
        if (emitMath(in, result, name)) {
            return;
        }
    }
    if (in.callee != "air.wg.barrier") {
        unsupported("call to " + in.callee);
    }
    if (graphics()) {
        unsupported("air.wg.barrier outside a kernel");
    }
    if (in.operands.size() != 2 || in.operands[0].kind != ir::ValueKind::Constant) {
        unsupported("air.wg.barrier with non-constant flags");
    }
    const uint64_t flags = mModule.constants.at(in.operands[0].index).intBits;
    constexpr uint64_t kDeviceMemory = 1;
    constexpr uint64_t kThreadgroupMemory = 2;
    if ((flags & ~(kDeviceMemory | kThreadgroupMemory)) != 0) {
        unsupported("air.wg.barrier memory flags " + std::to_string(flags));
    }
    uint32_t semantics = kSemanticsAcquireRelease;
    if ((flags & kThreadgroupMemory) != 0) {
        semantics |= kSemanticsWorkgroupMemory;
    }
    if ((flags & kDeviceMemory) != 0) {
        semantics |= kSemanticsUniformMemory;
    }
    const Scope memoryScope = (flags & kDeviceMemory) != 0 ? Scope::Device : Scope::Workgroup;
    if (flags == 0) {
        semantics = 0;  // 메모리 플래그가 없으면 실행만 맞춘다
    }
    op(Op::ControlBarrier, {uintId(static_cast<uint32_t>(Scope::Workgroup)), uintId(static_cast<uint32_t>(memoryScope)),
                            uintId(semantics)});
}

std::vector<uint32_t> Generator::run()
{
    // 함수 호출은 구조화 전에 진입 함수 안으로 인라인한다(WI-17.001).
    try {
        inlineCalls(mModule);
    } catch (const cfg::CfgError &error) {
        unsupported(error.message);
    }
    mStructure = structurize(mModule);
    {
        ir::Type u32;
        u32.kind = ir::TypeKind::Int;
        u32.bits = 32;
        mUint = mModule.internType(u32);
        ir::Type v;
        v.kind = ir::TypeKind::Vector;
        v.element = mUint;
        v.count = 2;
        mUint2 = mModule.internType(v);
        v.count = 3;
        mUint3 = mModule.internType(v);
        ir::Type f32;
        f32.kind = ir::TypeKind::Float;
        f32.bits = 32;
        mFloat = mModule.internType(f32);
        v.element = mFloat;
        v.count = 2;
        mFloat2 = mModule.internType(v);
        v.count = 4;
        mFloat4 = mModule.internType(v);
    }
    if (!mStructure.ok) {
        unsupported("control flow (" + mStructure.error + ")");
    }
    // 결과 id와 label id를 미리 정한다(phi와 분기가 뒤의 값·블록을 가리킬 수 있음).
    mResults.assign(mFunction.instructions.size(), 0);
    for (size_t i = 0; i < mFunction.instructions.size(); ++i) {
        const ir::TypeKind kind = irType(mFunction.instructions[i].type).kind;
        // 포인터 값은 SPIR-V 값이 없다(기준 메모리 + 바이트 오프셋으로 따로 추적).
        if (kind != ir::TypeKind::Void && kind != ir::TypeKind::Pointer) {
            mResults[i] = mWriter.newId();
        }
    }
    mLabels.assign(mFunction.blocks.size(), 0);
    mEmitted.assign(mFunction.blocks.size(), 0);
    for (uint32_t block : mStructure.order) {
        mLabels[block] = mWriter.newId();
        mEmitted[block] = 1;
    }

    if (graphics() && mOptions.varyings && mFunction.stage == ir::Stage::Fragment) {
        mVaryings = *mOptions.varyings;
    }
    setupArguments();
    setupLocalVariables();
    if (graphics()) {
        setupOutputs();
    }
    const uint32_t voidType = scalarType(ir::TypeKind::Void, 0);
    const uint32_t functionType = mWriter.newId();
    mWriter.emit(Section::TypesConstantsGlobals, Op::TypeFunction, {functionType, voidType});
    const uint32_t mainFunction = mWriter.newId();
    mWriter.emit(Section::Functions, Op::Function, {voidType, mainFunction, kFunctionControlNone, functionType});
    for (uint32_t block : mStructure.order) {
        mCurrentBlock = block;
        mWriter.emit(Section::Functions, Op::Label, {mLabels[block]});
        if (block == mStructure.order.front()) {
            // Function 변수는 입구 블록의 맨 앞에 있어야 한다(SPIR-V §2.4). 그 뒤에 인자 값을 읽는다(입구 블록에는 phi가 없음).
            for (uint32_t variable : mLocalVariables) {
                mWriter.emitWords(Section::Functions, Op::Variable, {mLocalVariableTypes.at(variable), variable,
                                                                     static_cast<uint32_t>(StorageClass::Function)});
            }
            emitArgumentLoads();
        }
        for (uint32_t index : mFunction.blocks[block].instructions) {
            emitInstruction(mFunction.instructions.at(index), index);
        }
    }
    mWriter.emit(Section::Functions, Op::FunctionEnd, {});

    for (Capability capability : mCapabilities) {
        mWriter.emit(Section::Capabilities, Op::Capability, {static_cast<uint32_t>(capability)});
    }
    if (mDemote) {
        mWriter.emitWithString(Section::Extensions, Op::Extension, {}, "SPV_EXT_demote_to_helper_invocation");
    }
    mWriter.emit(Section::MemoryModel, Op::MemoryModel,
                 {static_cast<uint32_t>(AddressingModel::Logical), static_cast<uint32_t>(MemoryModel::GLSL450)});
    const ExecutionModel model = mFunction.stage == ir::Stage::Vertex     ? ExecutionModel::Vertex
                                 : mFunction.stage == ir::Stage::Fragment ? ExecutionModel::Fragment
                                                                          : ExecutionModel::GLCompute;
    std::vector<uint32_t> entryPoint = {static_cast<uint32_t>(model), mainFunction};
    const std::vector<uint32_t> entryName = SpirvWriter::encodeString("main");
    entryPoint.insert(entryPoint.end(), entryName.begin(), entryName.end());
    entryPoint.insert(entryPoint.end(), mInterface.begin(), mInterface.end());
    mWriter.emitWords(Section::EntryPoints, Op::EntryPoint, entryPoint);
    if (model == ExecutionModel::GLCompute) {
        mWriter.emit(Section::ExecutionModes, Op::ExecutionMode,
                     {mainFunction, static_cast<uint32_t>(ExecutionMode::LocalSize), kDefaultLocalSize, kDefaultLocalSize,
                      kDefaultLocalSize});
    } else if (model == ExecutionModel::Fragment) {
        mWriter.emit(Section::ExecutionModes, Op::ExecutionMode, {mainFunction, static_cast<uint32_t>(ExecutionMode::OriginUpperLeft)});
    }
    mWriter.emitWithString(Section::DebugNames, Op::Name, {mainFunction}, mFunction.name);
    return mWriter.finish();
}

}  // namespace

uint16_t toHalfBits(double value)
{
    return halfBits(value);
}

GenerateResult generate(const ir::Module &module, const GenerateOptions &options)
{
    GenerateResult result;
    result.stage = module.kernel.stage;
    try {
        Generator generator(module, options);
        result.words = generator.run();
        result.bufferMask = generator.bufferMask();
        result.threadgroupMask = generator.threadgroupMask();
        result.varyings = generator.varyings();
        result.vertexInputMask = generator.vertexInputMask();
        result.renderTargetMask = generator.renderTargetMask();
        result.bindings = generator.bindings();
        result.status = GenerateStatus::Ok;
    } catch (const GenerateError &error) {
        result.status = error.status;
        result.error = error.message;
    } catch (const std::out_of_range &) {
        result.status = GenerateStatus::Unsupported;
        result.error = "malformed internal representation (index out of range)";
    }
    return result;
}

}  // namespace vvair2spv::spv
