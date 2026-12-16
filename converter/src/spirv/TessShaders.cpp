// 테셀레이션 통과 셰이더 생성(WI-32.006, METAL-DESIGN §5.12).
//
// Metal은 계수 버퍼(half)를 앱이 채우고 drawPatches가 읽는다. Vulkan에는 그 단계가 없으므로 정점 셰이더와 제어 셰이더(TCS)를
// 만들어 넣는다.
//   정점 셰이더: stage_in 제어점 속성 n(Location n)을 32비트 그대로 uvec4에 담아 Location n+1로 내고, Location 0으로
//     uvec2(정점 번호 / 패치 정점 수, 인스턴스 번호)를 낸다.
//   제어 셰이더(출력 정점 = 패치 정점 수): 제어점 속성을 그대로 옮기고, 호출 0이 계수 버퍼를 읽어 TessLevel을 정하고
//     패치 값 uvec2(패치 번호, 인스턴스 번호)(Location 0)와 패치 속성(Location n+1, 버퍼에서 읽음)을 낸다.
// 계수 버퍼: set 0 binding 31(storage buffer, 4바이트 단위). push constant: offset 0 계수 버퍼 바이트 오프셋, 4 instanceStride,
// 8 패치 번호 기준(0xFFFFFFFF가 아니면 패치 번호 = PrimitiveId + 이 값: 색인 그리기). SpecId 0 사각형이면 1, 1 pow2 분할이면 1,
// 2 MTLTessellationFactorStepFunction, 3 maxTessellationFactor(float).
// 계수 구조체: 삼각형 8바이트 {half edge[3]; half inside;}, 사각형 12바이트 {half edge[4]; half inside[2];}.
#include "spirv/TessShaders.hpp"

#include "spirv/SpirvWriter.hpp"

#include <algorithm>
#include <cstring>
#include <map>
#include <utility>

namespace vvair2spv::spv {
namespace {

constexpr uint32_t kFactorBinding = 31;
constexpr uint32_t kSpecQuad = 0, kSpecPow2 = 1, kSpecStep = 2, kSpecMaxFactor = 3;
constexpr uint32_t kNoPatchBase = 0xFFFFFFFFu;
constexpr float kDefaultMaxFactor = 16.0f;  // Metal maxTessellationFactor 기본값
constexpr uint32_t kMaxVerticesPerPatch = 32;

uint32_t floatBits(float value)
{
    uint32_t bits;
    std::memcpy(&bits, &value, sizeof bits);
    return bits;
}

// 작은 SPIR-V 조립기: 형식·상수를 처음 쓸 때 만들어 절 순서(형식이 쓰기 전에 정의됨)를 지킨다.
class Builder {
public:
    SpirvWriter w;
    std::vector<uint32_t> interface;

    uint32_t id() { return w.newId(); }
    void op(Op opcode, std::initializer_list<uint32_t> operands) { w.emit(Section::Functions, opcode, operands); }
    uint32_t value(Op opcode, uint32_t type, std::initializer_list<uint32_t> operands)
    {
        const uint32_t result = id();
        std::vector<uint32_t> words = {type, result};
        words.insert(words.end(), operands.begin(), operands.end());
        w.emitWords(Section::Functions, opcode, words);
        return result;
    }
    void decorate(uint32_t target, Decoration decoration, std::initializer_list<uint32_t> extra = {})
    {
        std::vector<uint32_t> words = {target, static_cast<uint32_t>(decoration)};
        words.insert(words.end(), extra.begin(), extra.end());
        w.emitWords(Section::Annotations, Op::Decorate, words);
    }
    void memberDecorate(uint32_t type, uint32_t member, Decoration decoration, std::initializer_list<uint32_t> extra = {})
    {
        std::vector<uint32_t> words = {type, member, static_cast<uint32_t>(decoration)};
        words.insert(words.end(), extra.begin(), extra.end());
        w.emitWords(Section::Annotations, Op::MemberDecorate, words);
    }

    uint32_t tVoid()
    {
        return once(mVoid, [&](uint32_t t) { global(Op::TypeVoid, {t}); });
    }
    uint32_t tBool()
    {
        return once(mBool, [&](uint32_t t) { global(Op::TypeBool, {t}); });
    }
    uint32_t tUint()
    {
        return once(mUint, [&](uint32_t t) { global(Op::TypeInt, {t, 32, 0}); });
    }
    uint32_t tInt()
    {
        return once(mInt, [&](uint32_t t) { global(Op::TypeInt, {t, 32, 1}); });
    }
    uint32_t tFloat()
    {
        return once(mFloat, [&](uint32_t t) { global(Op::TypeFloat, {t, 32}); });
    }
    uint32_t vec(uint32_t component, uint32_t count) { return cached(mVectors, {component, count}, Op::TypeVector); }
    uint32_t array(uint32_t element, uint32_t length)
    {
        const uint32_t size = u(length);
        return cached(mArrays, {element, size}, Op::TypeArray);
    }
    uint32_t pointer(StorageClass storage, uint32_t pointee)
    {
        const auto key = std::make_pair(static_cast<uint32_t>(storage), pointee);
        const auto found = mPointers.find(key);
        if (found != mPointers.end()) {
            return found->second;
        }
        const uint32_t t = id();
        global(Op::TypePointer, {t, key.first, pointee});
        mPointers[key] = t;
        return t;
    }
    uint32_t u(uint32_t v)
    {
        const uint32_t type = tUint();
        const auto found = mUints.find(v);
        if (found != mUints.end()) {
            return found->second;
        }
        const uint32_t c = id();
        global(Op::Constant, {type, c, v});
        mUints[v] = c;
        return c;
    }
    uint32_t f(float v)
    {
        const uint32_t type = tFloat();
        const uint32_t bits = floatBits(v);
        const auto found = mFloats.find(bits);
        if (found != mFloats.end()) {
            return found->second;
        }
        const uint32_t c = id();
        global(Op::Constant, {type, c, bits});
        mFloats[bits] = c;
        return c;
    }
    uint32_t variable(StorageClass storage, uint32_t type)
    {
        const uint32_t ptr = pointer(storage, type);
        const uint32_t v = id();
        global(Op::Variable, {ptr, v, static_cast<uint32_t>(storage)});
        interface.push_back(v);  // SPIR-V 1.4부터 진입점이 쓰는 전역 변수를 모두 적는다
        return v;
    }
    uint32_t load(uint32_t type, uint32_t pointer) { return value(Op::Load, type, {pointer}); }
    void global(Op opcode, std::initializer_list<uint32_t> operands) { w.emit(Section::TypesConstantsGlobals, opcode, operands); }

    void header(ExecutionModel model, uint32_t main, bool tessellation, uint32_t glsl)
    {
        w.emit(Section::Capabilities, Op::Capability, {static_cast<uint32_t>(Capability::Shader)});
        if (tessellation) {
            w.emit(Section::Capabilities, Op::Capability, {static_cast<uint32_t>(Capability::Tessellation)});
        }
        if (glsl != 0) {
            w.emitWithString(Section::ExtInstImports, Op::ExtInstImport, {glsl}, "GLSL.std.450");
        }
        w.emit(Section::MemoryModel, Op::MemoryModel,
               {static_cast<uint32_t>(AddressingModel::Logical), static_cast<uint32_t>(MemoryModel::GLSL450)});
        std::vector<uint32_t> entry = {static_cast<uint32_t>(model), main};
        const std::vector<uint32_t> name = SpirvWriter::encodeString("main");
        entry.insert(entry.end(), name.begin(), name.end());
        entry.insert(entry.end(), interface.begin(), interface.end());
        w.emitWords(Section::EntryPoints, Op::EntryPoint, entry);
    }

private:
    template <typename F> uint32_t once(uint32_t &slot, F make)
    {
        if (slot == 0) {
            slot = id();
            make(slot);
        }
        return slot;
    }
    uint32_t cached(std::map<std::pair<uint32_t, uint32_t>, uint32_t> &cache, std::pair<uint32_t, uint32_t> key, Op opcode)
    {
        const auto found = cache.find(key);
        if (found != cache.end()) {
            return found->second;
        }
        const uint32_t t = id();
        global(opcode, {t, key.first, key.second});
        cache[key] = t;
        return t;
    }
    uint32_t mVoid = 0, mBool = 0, mUint = 0, mInt = 0, mFloat = 0;
    std::map<std::pair<uint32_t, uint32_t>, uint32_t> mVectors, mArrays, mPointers;
    std::map<uint32_t, uint32_t> mUints, mFloats;
};

// 정점 셰이더(위 설명).
std::vector<uint32_t> buildVertex(uint32_t verticesPerPatch, const std::vector<TessAttribute> &attributes)
{
    Builder b;
    const uint32_t uint4 = b.vec(b.tUint(), 4), uint2 = b.vec(b.tUint(), 2);
    const uint32_t vertexIndex = b.variable(StorageClass::Input, b.tInt());
    b.decorate(vertexIndex, Decoration::BuiltIn, {static_cast<uint32_t>(BuiltIn::VertexIndex)});
    const uint32_t instanceIndex = b.variable(StorageClass::Input, b.tInt());
    b.decorate(instanceIndex, Decoration::BuiltIn, {static_cast<uint32_t>(BuiltIn::InstanceIndex)});
    const uint32_t ids = b.variable(StorageClass::Output, uint2);
    b.decorate(ids, Decoration::Location, {0});
    struct Pass {
        uint32_t in, out, type;
        TessScalar scalar;
    };
    std::vector<Pass> passes;
    for (const TessAttribute &a : attributes) {
        if (a.perPatch) {
            continue;
        }
        // 형식의 숫자 종류와 변수 형식이 같아야 한다(Vulkan). 성분이 모자라면 정점 입력이 0, 0, 1로 채운다.
        const uint32_t component = a.scalar == TessScalar::Float ? b.tFloat() : a.scalar == TessScalar::Int ? b.tInt() : b.tUint();
        const uint32_t type = b.vec(component, 4);
        const uint32_t in = b.variable(StorageClass::Input, type);
        b.decorate(in, Decoration::Location, {a.location});
        const uint32_t out = b.variable(StorageClass::Output, uint4);
        b.decorate(out, Decoration::Location, {a.location + 1});
        passes.push_back({in, out, type, a.scalar});
    }
    const uint32_t voidFn = b.id();
    b.global(Op::TypeFunction, {voidFn, b.tVoid()});
    const uint32_t points = b.u(verticesPerPatch);
    const uint32_t main = b.id();
    b.op(Op::Function, {b.tVoid(), main, kFunctionControlNone, voidFn});
    b.op(Op::Label, {b.id()});
    const uint32_t vertex = b.value(Op::Bitcast, b.tUint(), {b.load(b.tInt(), vertexIndex)});
    const uint32_t instance = b.value(Op::Bitcast, b.tUint(), {b.load(b.tInt(), instanceIndex)});
    const uint32_t patch = b.value(Op::UDiv, b.tUint(), {vertex, points});
    b.op(Op::Store, {ids, b.value(Op::CompositeConstruct, uint2, {patch, instance})});
    for (const Pass &p : passes) {
        const uint32_t loaded = b.load(p.type, p.in);
        b.op(Op::Store, {p.out, p.scalar == TessScalar::Uint ? loaded : b.value(Op::Bitcast, uint4, {loaded})});
    }
    b.op(Op::Return, {});
    b.op(Op::FunctionEnd, {});
    b.header(ExecutionModel::Vertex, main, false, 0);
    return b.w.finish();
}

// 제어 셰이더(위 설명).
std::vector<uint32_t> buildControl(uint32_t verticesPerPatch, const std::vector<TessAttribute> &attributes)
{
    Builder b;
    const uint32_t glsl = b.id();
    const uint32_t tUint = b.tUint(), tFloat = b.tFloat(), tBool = b.tBool();
    const uint32_t uint4 = b.vec(tUint, 4), uint2 = b.vec(tUint, 2), float2 = b.vec(tFloat, 2);
    const uint32_t inIds = b.variable(StorageClass::Input, b.array(uint2, verticesPerPatch));
    b.decorate(inIds, Decoration::Location, {0});
    const uint32_t patchIds = b.variable(StorageClass::Output, uint2);
    b.decorate(patchIds, Decoration::Location, {0});
    b.decorate(patchIds, Decoration::Patch);
    const uint32_t outer = b.variable(StorageClass::Output, b.array(tFloat, 4));
    b.decorate(outer, Decoration::BuiltIn, {static_cast<uint32_t>(BuiltIn::TessLevelOuter)});
    b.decorate(outer, Decoration::Patch);
    const uint32_t inner = b.variable(StorageClass::Output, b.array(tFloat, 2));
    b.decorate(inner, Decoration::BuiltIn, {static_cast<uint32_t>(BuiltIn::TessLevelInner)});
    b.decorate(inner, Decoration::Patch);
    const uint32_t invocation = b.variable(StorageClass::Input, b.tInt());
    b.decorate(invocation, Decoration::BuiltIn, {static_cast<uint32_t>(BuiltIn::InvocationId)});
    const uint32_t primitive = b.variable(StorageClass::Input, b.tInt());
    b.decorate(primitive, Decoration::BuiltIn, {static_cast<uint32_t>(BuiltIn::PrimitiveId)});
    // 4바이트 단위 읽기 버퍼(계수 버퍼와 패치 속성 버퍼가 같이 쓴다)
    const uint32_t words = b.id();
    b.global(Op::TypeRuntimeArray, {words, tUint});
    b.decorate(words, Decoration::ArrayStride, {4});
    const uint32_t wordBuffer = b.id();
    b.global(Op::TypeStruct, {wordBuffer, words});
    b.decorate(wordBuffer, Decoration::Block);
    b.memberDecorate(wordBuffer, 0, Decoration::Offset, {0});
    b.memberDecorate(wordBuffer, 0, Decoration::NonWritable);
    std::map<uint32_t, uint32_t> buffers;  // binding → 변수
    const auto bufferAt = [&](uint32_t binding) {
        auto found = buffers.find(binding);
        if (found == buffers.end()) {
            const uint32_t v = b.variable(StorageClass::StorageBuffer, wordBuffer);
            b.decorate(v, Decoration::DescriptorSet, {0});
            b.decorate(v, Decoration::Binding, {binding});
            found = buffers.emplace(binding, v).first;
        }
        return found->second;
    };
    const uint32_t factors = bufferAt(kFactorBinding);
    const uint32_t push = b.id();
    b.global(Op::TypeStruct, {push, tUint, tUint, tUint});
    b.decorate(push, Decoration::Block);
    for (uint32_t m = 0; m < 3; ++m) {
        b.memberDecorate(push, m, Decoration::Offset, {m * 4});
    }
    const uint32_t constants = b.variable(StorageClass::PushConstant, push);
    const auto spec = [&](uint32_t type, uint32_t defaultValue, uint32_t specId) {
        const uint32_t c = b.id();
        b.global(Op::SpecConstant, {type, c, defaultValue});
        b.decorate(c, Decoration::SpecId, {specId});
        return c;
    };
    const uint32_t quadSpec = spec(tUint, 0, kSpecQuad), pow2Spec = spec(tUint, 0, kSpecPow2), stepSpec = spec(tUint, 0, kSpecStep);
    const uint32_t maxFactor = spec(tFloat, floatBits(kDefaultMaxFactor), kSpecMaxFactor);
    struct Copy {
        uint32_t in, out;
    };
    std::vector<Copy> copies;
    struct PatchRead {
        uint32_t out, buffer;
        const TessAttribute *attribute;
    };
    std::vector<PatchRead> reads;
    for (const TessAttribute &a : attributes) {
        if (a.perPatch) {
            const uint32_t out = b.variable(StorageClass::Output, uint4);
            b.decorate(out, Decoration::Location, {a.location + 1});
            b.decorate(out, Decoration::Patch);
            reads.push_back({out, bufferAt(a.bufferIndex), &a});
        } else {
            const uint32_t in = b.variable(StorageClass::Input, b.array(uint4, verticesPerPatch));
            b.decorate(in, Decoration::Location, {a.location + 1});
            const uint32_t out = b.variable(StorageClass::Output, b.array(uint4, verticesPerPatch));
            b.decorate(out, Decoration::Location, {a.location + 1});
            copies.push_back({in, out});
        }
    }
    const uint32_t voidFn = b.id();
    b.global(Op::TypeFunction, {voidFn, b.tVoid()});
    // 미리 만드는 상수(함수 안에서 처음 만들면 형식 절 순서가 깨지지는 않지만, 한곳에 모아 읽기 쉽게 한다)
    const uint32_t u0 = b.u(0), u1 = b.u(1), u2 = b.u(2), u8 = b.u(8), u12 = b.u(12), noBase = b.u(kNoPatchBase);
    const uint32_t f0 = b.f(0.0f);
    const uint32_t inUint2 = b.pointer(StorageClass::Input, uint2), inUint4 = b.pointer(StorageClass::Input, uint4);
    const uint32_t outUint4 = b.pointer(StorageClass::Output, uint4), outFloat = b.pointer(StorageClass::Output, tFloat);
    const uint32_t pushUint = b.pointer(StorageClass::PushConstant, tUint), bufferUint = b.pointer(StorageClass::StorageBuffer, tUint);

    const uint32_t main = b.id();
    b.op(Op::Function, {b.tVoid(), main, kFunctionControlNone, voidFn});
    b.op(Op::Label, {b.id()});
    // 제어점 속성: 호출마다 자기 정점을 옮긴다
    const uint32_t me = b.load(b.tInt(), invocation);
    for (const Copy &c : copies) {
        const uint32_t loaded = b.load(uint4, b.value(Op::AccessChain, inUint4, {c.in, me}));
        b.op(Op::Store, {b.value(Op::AccessChain, outUint4, {c.out, me}), loaded});
    }
    // 패치 값은 호출 0만 쓴다(여러 호출이 같은 패치 출력에 쓰지 않게)
    const uint32_t first = b.value(Op::IEqual, tBool, {b.value(Op::Bitcast, tUint, {me}), u0});
    const uint32_t body = b.id(), merge = b.id();
    b.op(Op::SelectionMerge, {merge, 0});
    b.op(Op::BranchConditional, {first, body, merge});
    b.op(Op::Label, {body});
    const uint32_t ids = b.load(uint2, b.value(Op::AccessChain, inUint2, {inIds, u0}));
    const uint32_t instance = b.value(Op::CompositeExtract, tUint, {ids, 1});
    const uint32_t base = b.load(tUint, b.value(Op::AccessChain, pushUint, {constants, u2}));
    const uint32_t indexedPatch = b.value(Op::IAdd, tUint, {b.value(Op::Bitcast, tUint, {b.load(b.tInt(), primitive)}), base});
    const uint32_t patch = b.value(Op::Select, tUint,
                                   {b.value(Op::INotEqual, tBool, {base, noBase}), indexedPatch, b.value(Op::CompositeExtract, tUint, {ids, 0})});
    b.op(Op::Store, {patchIds, b.value(Op::CompositeConstruct, uint2, {patch, instance})});
    // 계수
    const uint32_t isQuad = b.value(Op::INotEqual, tBool, {quadSpec, u0});
    const uint32_t isPow2 = b.value(Op::INotEqual, tBool, {pow2Spec, u0});
    const uint32_t size = b.value(Op::Select, tUint, {isQuad, u12, u8});
    const uint32_t perPatch = b.value(Op::INotEqual, tBool, {b.value(Op::BitwiseAnd, tUint, {stepSpec, u1}), u0});
    const uint32_t perInstance = b.value(Op::INotEqual, tBool, {b.value(Op::BitwiseAnd, tUint, {stepSpec, u2}), u0});
    const uint32_t offset = b.load(tUint, b.value(Op::AccessChain, pushUint, {constants, u0}));
    const uint32_t stride = b.load(tUint, b.value(Op::AccessChain, pushUint, {constants, u1}));
    const uint32_t partA = b.value(Op::Select, tUint, {perPatch, b.value(Op::IMul, tUint, {patch, size}), u0});
    const uint32_t partB = b.value(Op::Select, tUint, {perInstance, b.value(Op::IMul, tUint, {instance, stride}), u0});
    const uint32_t bytes = b.value(Op::IAdd, tUint, {offset, b.value(Op::IAdd, tUint, {partA, partB})});
    const uint32_t word0 = b.value(Op::ShiftRightLogical, tUint, {bytes, u2});
    const uint32_t word1 = b.value(Op::IAdd, tUint, {word0, u1});
    const uint32_t word2 = b.value(Op::Select, tUint, {isQuad, b.value(Op::IAdd, tUint, {word0, u2}), word1});
    const auto halves = [&](uint32_t word) {
        const uint32_t bits = b.load(tUint, b.value(Op::AccessChain, bufferUint, {factors, u0, word}));
        return b.value(Op::ExtInst, float2, {glsl, static_cast<uint32_t>(GlslOp::UnpackHalf2x16), bits});
    };
    const uint32_t h0 = halves(word0), h1 = halves(word1), h2 = halves(word2);
    const auto part = [&](uint32_t pair, uint32_t k) { return b.value(Op::CompositeExtract, tFloat, {pair, k}); };
    const uint32_t e3 = part(h1, 1);
    const uint32_t raw[6] = {part(h0, 0), part(h0, 1), part(h1, 0), e3, b.value(Op::Select, tFloat, {isQuad, part(h2, 0), e3}), part(h2, 1)};
    // 최대 계수로 자르고(NaN은 그대로 = 패치 버림), pow2 분할이면 2의 거듭제곱으로 올린 뒤 다시 자른다
    const auto clampMax = [&](uint32_t x) {
        return b.value(Op::Select, tFloat, {b.value(Op::FOrdGreaterThan, tBool, {x, maxFactor}), maxFactor, x});
    };
    uint32_t levels[6];
    for (int k = 0; k < 6; ++k) {
        const uint32_t c = clampMax(raw[k]);
        const uint32_t up = b.value(Op::ExtInst, tFloat,
                                    {glsl, static_cast<uint32_t>(GlslOp::Exp2),
                                     b.value(Op::ExtInst, tFloat,
                                             {glsl, static_cast<uint32_t>(GlslOp::Ceil),
                                              b.value(Op::ExtInst, tFloat, {glsl, static_cast<uint32_t>(GlslOp::Log2), c})})});
        const uint32_t round = b.value(Op::LogicalAnd, tBool, {isPow2, b.value(Op::FOrdGreaterThan, tBool, {c, f0})});
        levels[k] = clampMax(b.value(Op::Select, tFloat, {round, up, c}));
    }
    for (uint32_t k = 0; k < 4; ++k) {
        b.op(Op::Store, {b.value(Op::AccessChain, outFloat, {outer, b.u(k)}), levels[k]});
    }
    for (uint32_t k = 0; k < 2; ++k) {
        b.op(Op::Store, {b.value(Op::AccessChain, outFloat, {inner, b.u(k)}), levels[4 + k]});
    }
    // 패치 속성: 버퍼의 패치 번호 × stride + offset에서 32비트 값을 읽는다
    for (const PatchRead &r : reads) {
        const TessAttribute &a = *r.attribute;
        const uint32_t start = b.value(Op::ShiftRightLogical, tUint,
                                       {b.value(Op::IAdd, tUint, {b.value(Op::IMul, tUint, {patch, b.u(a.stride)}), b.u(a.offset)}), u2});
        uint32_t parts[4] = {u0, u0, u0, u0};
        for (uint32_t k = 0; k < a.components; ++k) {
            const uint32_t word = k == 0 ? start : b.value(Op::IAdd, tUint, {start, b.u(k)});
            parts[k] = b.load(tUint, b.value(Op::AccessChain, bufferUint, {r.buffer, u0, word}));
        }
        b.op(Op::Store, {r.out, b.value(Op::CompositeConstruct, uint4, {parts[0], parts[1], parts[2], parts[3]})});
    }
    b.op(Op::Branch, {merge});
    b.op(Op::Label, {merge});
    b.op(Op::Return, {});
    b.op(Op::FunctionEnd, {});
    b.header(ExecutionModel::TessellationControl, main, true, glsl);
    b.w.emit(Section::ExecutionModes, Op::ExecutionMode, {main, static_cast<uint32_t>(ExecutionMode::OutputVertices), verticesPerPatch});
    return b.w.finish();
}

}  // namespace

TessShaderSet buildTessellationShaders(uint32_t verticesPerPatch, const std::vector<TessAttribute> &attributes)
{
    TessShaderSet set;
    if (verticesPerPatch == 0 || verticesPerPatch > kMaxVerticesPerPatch) {
        set.error = "patch with " + std::to_string(verticesPerPatch) + " vertices";
        return set;
    }
    uint32_t seen = 0;
    for (const TessAttribute &a : attributes) {
        if (a.location >= 30 || (seen & (1u << a.location)) != 0) {
            set.error = "tessellation attribute " + std::to_string(a.location) + " is out of range or repeated";
            return set;
        }
        seen |= 1u << a.location;
        if (a.perPatch && (a.components == 0 || a.components > 4 || (a.offset % 4) != 0 || (a.stride % 4) != 0 ||
                           a.bufferIndex >= kFactorBinding)) {
            set.error = "per-patch attribute " + std::to_string(a.location) + " needs 1 to 4 32-bit values at 4-byte aligned offsets";
            return set;
        }
    }
    set.vertex = buildVertex(verticesPerPatch, attributes);
    set.control = buildControl(verticesPerPatch, attributes);
    set.ok = true;
    return set;
}

}  // namespace vvair2spv::spv
