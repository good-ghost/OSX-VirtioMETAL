// AIR 비트코드를 내부 표현으로 읽는다 (P12, WI-12.003, 정점·조각 WI-15.004).
//
// 근거: 공개 LLVM 19 API(BitcodeReader, IR)와 시험 셰이더에서 관찰한 AIR 구조(METAL-ANALYSIS MA-26·27·61).
// - 진입 함수 목록은 !air.kernel·!air.vertex·!air.fragment = !{ !{ptr @f, !{출력...}, !{인자 메타데이터...}} }
//   (커널의 출력 목록은 비어 있다)
// - 인자 메타데이터는 !{i32 인자 번호, !"air.<의미>", 이어서 키-값 쌍(키 문자열 뒤에 정수 또는 문자열)}.
//   air.fragment_input은 의미 바로 뒤에 varying 이름 문자열이 온다.
// - 출력 메타데이터는 !{!"air.<의미>", ...}: air.position, air.vertex_output 뒤 varying 이름,
//   air.render_target 뒤 i32 첨부 번호와 i32 이중 소스 번호
#include "air/AirReader.hpp"

#include <set>
#include <algorithm>
#include <llvm/Bitcode/BitcodeReader.h>
#include <llvm/IR/Constants.h>
#include <llvm/IR/DerivedTypes.h>
#include <llvm/IR/Function.h>
#include <llvm/IR/IRBuilder.h>
#include <llvm/IR/Instructions.h>
#include <llvm/IR/LLVMContext.h>
#include <llvm/IR/Metadata.h>
#include <llvm/IR/Module.h>
#include <llvm/IR/Verifier.h>
#include <llvm/Support/Error.h>
#include <llvm/Support/MemoryBuffer.h>
#include <llvm/Support/raw_ostream.h>

#include <map>
#include <memory>

namespace vvair2spv::air {

namespace {

// AIR 타깃 이름의 앞부분(MA-26: air64_v27-apple-macosx15.0.0). 다른 타깃의 비트코드는 AIR가 아니다.
constexpr const char *kAirTriplePrefix = "air64";
constexpr const char *kKernelListName = "air.kernel";
constexpr const char *kVertexListName = "air.vertex";
constexpr const char *kFragmentListName = "air.fragment";
// AIR 주소 공간 1: 장치 메모리(MA-27). 함수 테이블 인자에 쓴다(WI-32.004).
constexpr uint32_t kDeviceAddressSpace = 1;

std::string describe(const llvm::Type *type)
{
    std::string text;
    llvm::raw_string_ostream stream(text);
    type->print(stream);
    return text;
}

std::string describe(const llvm::Value *value)
{
    std::string text;
    llvm::raw_string_ostream stream(text);
    value->print(stream);
    return text;
}

class Reader {
public:
    Reader(ir::Module &module, const llvm::DataLayout &layout, std::string &error) : mModule(module), mLayout(layout), mError(error) {}

    ir::TypeId type(llvm::Type *type);
    bool readFunction(llvm::Function &function, ir::Function &out);
    bool readCallees(llvm::Function &entry);
    bool readKernelMetadata(const llvm::MDNode *kernel);
    bool readOutputMetadata(const llvm::MDNode *entry);
    bool readPatchMetadata(const llvm::MDNode *entry);
    uint32_t globalConstant(llvm::GlobalVariable *global) { return constant(global); }

private:
    ir::ValueRef value(llvm::Value *value);
    uint32_t constant(llvm::Constant *constant);
    bool readInstruction(llvm::Instruction &instruction, ir::Instruction &out);
    uint32_t blockIndex(const llvm::BasicBlock *block) const { return mBlockIndex.at(block); }

    ir::Module &mModule;
    const llvm::DataLayout &mLayout;
    std::string &mError;
    std::map<const llvm::Value *, uint32_t> mInstructionIndex;
    std::map<const llvm::BasicBlock *, uint32_t> mBlockIndex;
    std::map<const llvm::Constant *, uint32_t> mConstantIndex;
};

ir::TypeId Reader::type(llvm::Type *t)
{
    ir::Type out;
    if (t->isVoidTy()) {
        out.kind = ir::TypeKind::Void;
    } else if (t->isLabelTy()) {
        out.kind = ir::TypeKind::Label;
    } else if (t->isIntegerTy(1)) {
        out.kind = ir::TypeKind::Bool;
    } else if (auto *integer = llvm::dyn_cast<llvm::IntegerType>(t)) {
        out.kind = ir::TypeKind::Int;
        out.bits = integer->getBitWidth();
    } else if (t->isHalfTy() || t->isFloatTy() || t->isDoubleTy()) {
        out.kind = ir::TypeKind::Float;
        out.bits = t->getPrimitiveSizeInBits().getFixedValue();
    } else if (auto *vector = llvm::dyn_cast<llvm::FixedVectorType>(t)) {
        out.kind = ir::TypeKind::Vector;
        out.element = type(vector->getElementType());
        out.count = vector->getNumElements();
    } else if (auto *array = llvm::dyn_cast<llvm::ArrayType>(t)) {
        out.kind = ir::TypeKind::Array;
        out.element = type(array->getElementType());
        out.count = array->getNumElements();
    } else if (auto *structure = llvm::dyn_cast<llvm::StructType>(t)) {
        out.kind = ir::TypeKind::Struct;
        out.packed = structure->isPacked();
        if (structure->hasName()) {
            out.name = structure->getName().str();
        }
        for (llvm::Type *field : structure->elements()) {
            out.fields.push_back(type(field));
        }
    } else if (auto *pointer = llvm::dyn_cast<llvm::PointerType>(t)) {
        out.kind = ir::TypeKind::Pointer;
        out.addressSpace = pointer->getAddressSpace();
    } else {
        out.kind = ir::TypeKind::Unsupported;
        out.name = describe(t);
    }
    return mModule.internType(out);
}

uint32_t Reader::constant(llvm::Constant *c)
{
    const auto found = mConstantIndex.find(c);
    if (found != mConstantIndex.end()) {
        return found->second;
    }
    ir::Constant out;
    out.type = type(c->getType());
    if (auto *integer = llvm::dyn_cast<llvm::ConstantInt>(c); integer != nullptr && integer->getBitWidth() <= 64) {
        out.kind = ir::ConstantKind::Int;
        out.intBits = integer->getValue().getZExtValue();
    } else if (auto *real = llvm::dyn_cast<llvm::ConstantFP>(c)) {
        out.kind = ir::ConstantKind::Float;
        out.floatValue = real->getValueAPF().convertToDouble();
    } else if (auto *global = llvm::dyn_cast<llvm::GlobalVariable>(c)) {
        // 상수 샘플러(__air_sampler_state) 등. 초기값은 상수 전역일 때만 읽는다.
        out.kind = ir::ConstantKind::Global;
        out.text = global->getName().str();
        out.addressSpace = global->getAddressSpace();
        out.valueType = type(global->getValueType());
        mConstantIndex[c] = static_cast<uint32_t>(mModule.constants.size());  // 초기값이 자신을 가리켜도 끝나게 먼저 등록
        mModule.constants.push_back(out);
        const uint32_t index = static_cast<uint32_t>(mModule.constants.size() - 1);
        // 상수 주소 공간의 전역은 const 표시가 없어도 셰이더가 쓸 수 없다(MPSNDArray의 특수화된 속성 값, MA-137).
        constexpr unsigned kConstantAddressSpace = 2;
        if ((global->isConstant() || global->getAddressSpace() == kConstantAddressSpace) && global->hasInitializer()) {
            const uint32_t initializer = constant(global->getInitializer());
            mModule.constants[index].elements.push_back(initializer);
        }
        return index;
    } else if (auto *expression = llvm::dyn_cast<llvm::ConstantExpr>(c);
               expression != nullptr && expression->getOpcode() == llvm::Instruction::GetElementPtr) {
        // 전역 변수 안의 정해진 자리(상수 배열의 원소 등, WI-29.010b): Global에 바이트 오프셋을 둔다
        llvm::APInt offset(mLayout.getIndexTypeSizeInBits(c->getType()), 0);
        auto *global = llvm::dyn_cast<llvm::GlobalVariable>(expression->stripAndAccumulateConstantOffsets(mLayout, offset, true));
        if (global != nullptr && !offset.isNegative()) {
            const uint32_t base = constant(global);
            out = mModule.constants[base];
            out.type = type(c->getType());
            out.baseGlobal = base;
            out.intBits = offset.getZExtValue();
        } else {
            out.kind = ir::ConstantKind::Unsupported;
            out.text = describe(c);
        }
    } else if (llvm::isa<llvm::ConstantPointerNull>(c)) {
        out.kind = ir::ConstantKind::Null;
    } else if (llvm::isa<llvm::PoisonValue>(c)) {
        out.kind = ir::ConstantKind::Poison;
    } else if (llvm::isa<llvm::UndefValue>(c)) {
        out.kind = ir::ConstantKind::Undef;
    } else if (llvm::isa<llvm::ConstantAggregateZero>(c)) {
        out.kind = ir::ConstantKind::ZeroAggregate;
    } else if (auto *aggregate = llvm::dyn_cast<llvm::ConstantAggregate>(c)) {
        out.kind = ir::ConstantKind::Aggregate;
        for (llvm::Value *element : aggregate->operands()) {
            out.elements.push_back(constant(llvm::cast<llvm::Constant>(element)));
        }
    } else if (auto *data = llvm::dyn_cast<llvm::ConstantDataSequential>(c)) {
        out.kind = ir::ConstantKind::Aggregate;
        for (unsigned i = 0; i < data->getNumElements(); ++i) {
            out.elements.push_back(constant(data->getElementAsConstant(i)));
        }
    } else {
        out.kind = ir::ConstantKind::Unsupported;
        out.text = describe(c);
    }
    mModule.constants.push_back(out);
    const uint32_t index = static_cast<uint32_t>(mModule.constants.size() - 1);
    mConstantIndex[c] = index;
    return index;
}

ir::ValueRef Reader::value(llvm::Value *v)
{
    if (auto *argument = llvm::dyn_cast<llvm::Argument>(v)) {
        return {ir::ValueKind::Argument, argument->getArgNo()};
    }
    if (auto *c = llvm::dyn_cast<llvm::Constant>(v)) {
        return {ir::ValueKind::Constant, constant(c)};
    }
    const auto found = mInstructionIndex.find(v);
    if (found != mInstructionIndex.end()) {
        return {ir::ValueKind::Instruction, found->second};
    }
    return {};
}

ir::Opcode binaryOpcode(unsigned opcode)
{
    switch (opcode) {
    case llvm::Instruction::Add: return ir::Opcode::Add;
    case llvm::Instruction::Sub: return ir::Opcode::Sub;
    case llvm::Instruction::Mul: return ir::Opcode::Mul;
    case llvm::Instruction::UDiv: return ir::Opcode::UDiv;
    case llvm::Instruction::SDiv: return ir::Opcode::SDiv;
    case llvm::Instruction::URem: return ir::Opcode::URem;
    case llvm::Instruction::SRem: return ir::Opcode::SRem;
    case llvm::Instruction::Shl: return ir::Opcode::Shl;
    case llvm::Instruction::LShr: return ir::Opcode::LShr;
    case llvm::Instruction::AShr: return ir::Opcode::AShr;
    case llvm::Instruction::And: return ir::Opcode::And;
    case llvm::Instruction::Or: return ir::Opcode::Or;
    case llvm::Instruction::Xor: return ir::Opcode::Xor;
    case llvm::Instruction::FAdd: return ir::Opcode::FAdd;
    case llvm::Instruction::FSub: return ir::Opcode::FSub;
    case llvm::Instruction::FMul: return ir::Opcode::FMul;
    case llvm::Instruction::FDiv: return ir::Opcode::FDiv;
    case llvm::Instruction::FRem: return ir::Opcode::FRem;
    default: return ir::Opcode::Unsupported;
    }
}

ir::Opcode castOpcode(unsigned opcode)
{
    switch (opcode) {
    case llvm::Instruction::ZExt: return ir::Opcode::ZExt;
    case llvm::Instruction::SExt: return ir::Opcode::SExt;
    case llvm::Instruction::Trunc: return ir::Opcode::Trunc;
    case llvm::Instruction::FPToUI: return ir::Opcode::FPToUI;
    case llvm::Instruction::FPToSI: return ir::Opcode::FPToSI;
    case llvm::Instruction::UIToFP: return ir::Opcode::UIToFP;
    case llvm::Instruction::SIToFP: return ir::Opcode::SIToFP;
    case llvm::Instruction::FPExt: return ir::Opcode::FPExt;
    case llvm::Instruction::FPTrunc: return ir::Opcode::FPTrunc;
    case llvm::Instruction::BitCast: return ir::Opcode::BitCast;
    default: return ir::Opcode::Unsupported;
    }
}

bool Reader::readInstruction(llvm::Instruction &instruction, ir::Instruction &out)
{
    out.type = type(instruction.getType());
    out.opcodeName = instruction.getOpcodeName();
    auto operands = [&](llvm::User &user) {
        for (llvm::Value *operand : user.operands()) {
            out.operands.push_back(value(operand));
        }
    };
    if (llvm::isa<llvm::BinaryOperator>(instruction)) {
        out.opcode = binaryOpcode(instruction.getOpcode());
        operands(instruction);
    } else if (llvm::isa<llvm::UnaryOperator>(instruction) && instruction.getOpcode() == llvm::Instruction::FNeg) {
        out.opcode = ir::Opcode::FNeg;
        operands(instruction);
    } else if (llvm::isa<llvm::FreezeInst>(instruction)) {
        out.opcode = ir::Opcode::Freeze;  // WI-27.003
        operands(instruction);
    } else if (auto *compare = llvm::dyn_cast<llvm::CmpInst>(&instruction)) {
        out.opcode = llvm::isa<llvm::ICmpInst>(compare) ? ir::Opcode::ICmp : ir::Opcode::FCmp;
        out.predicate = static_cast<ir::Predicate>(compare->getPredicate());
        operands(instruction);
    } else if (llvm::isa<llvm::SelectInst>(instruction)) {
        out.opcode = ir::Opcode::Select;
        operands(instruction);
    } else if (llvm::isa<llvm::CastInst>(instruction)) {
        out.opcode = castOpcode(instruction.getOpcode());
        operands(instruction);
    } else if (auto *load = llvm::dyn_cast<llvm::LoadInst>(&instruction)) {
        out.opcode = ir::Opcode::Load;
        out.alignment = static_cast<uint32_t>(load->getAlign().value());
        out.operands.push_back(value(load->getPointerOperand()));
    } else if (auto *store = llvm::dyn_cast<llvm::StoreInst>(&instruction)) {
        out.opcode = ir::Opcode::Store;
        out.alignment = static_cast<uint32_t>(store->getAlign().value());
        out.operands.push_back(value(store->getValueOperand()));
        out.operands.push_back(value(store->getPointerOperand()));
    } else if (auto *alloca = llvm::dyn_cast<llvm::AllocaInst>(&instruction)) {
        out.opcode = ir::Opcode::Alloca;
        out.sourceElementType = type(alloca->getAllocatedType());
        out.operands.push_back(value(alloca->getArraySize()));
        out.alignment = static_cast<uint32_t>(alloca->getAlign().value());
    } else if (auto *gep = llvm::dyn_cast<llvm::GetElementPtrInst>(&instruction)) {
        out.opcode = ir::Opcode::GetElementPtr;
        out.sourceElementType = type(gep->getSourceElementType());
        out.inBounds = gep->isInBounds();
        operands(instruction);  // [포인터, 첨자...]
    } else if (llvm::isa<llvm::ExtractElementInst>(instruction)) {
        out.opcode = ir::Opcode::ExtractElement;
        operands(instruction);
    } else if (llvm::isa<llvm::InsertElementInst>(instruction)) {
        out.opcode = ir::Opcode::InsertElement;
        operands(instruction);
    } else if (auto *shuffle = llvm::dyn_cast<llvm::ShuffleVectorInst>(&instruction)) {
        out.opcode = ir::Opcode::ShuffleVector;
        out.operands.push_back(value(shuffle->getOperand(0)));
        out.operands.push_back(value(shuffle->getOperand(1)));
        for (int lane : shuffle->getShuffleMask()) {
            out.indices.push_back(lane < 0 ? ir::kUndefinedLane : static_cast<uint32_t>(lane));
        }
    } else if (auto *extract = llvm::dyn_cast<llvm::ExtractValueInst>(&instruction)) {
        out.opcode = ir::Opcode::ExtractValue;
        out.operands.push_back(value(extract->getAggregateOperand()));
        out.indices.assign(extract->idx_begin(), extract->idx_end());
    } else if (auto *insert = llvm::dyn_cast<llvm::InsertValueInst>(&instruction)) {
        out.opcode = ir::Opcode::InsertValue;
        out.operands.push_back(value(insert->getAggregateOperand()));
        out.operands.push_back(value(insert->getInsertedValueOperand()));
        out.indices.assign(insert->idx_begin(), insert->idx_end());
    } else if (auto *phi = llvm::dyn_cast<llvm::PHINode>(&instruction)) {
        out.opcode = ir::Opcode::Phi;
        for (unsigned i = 0; i < phi->getNumIncomingValues(); ++i) {
            out.operands.push_back(value(phi->getIncomingValue(i)));
            out.blocks.push_back(blockIndex(phi->getIncomingBlock(i)));
        }
    } else if (auto *branch = llvm::dyn_cast<llvm::BranchInst>(&instruction)) {
        out.opcode = ir::Opcode::Br;
        if (branch->isConditional()) {
            out.operands.push_back(value(branch->getCondition()));
        }
        for (unsigned i = 0; i < branch->getNumSuccessors(); ++i) {
            out.blocks.push_back(blockIndex(branch->getSuccessor(i)));
        }
    } else if (auto *switchInst = llvm::dyn_cast<llvm::SwitchInst>(&instruction)) {
        out.opcode = ir::Opcode::Switch;
        out.operands.push_back(value(switchInst->getCondition()));
        out.blocks.push_back(blockIndex(switchInst->getDefaultDest()));
        for (auto &caseHandle : switchInst->cases()) {
            out.operands.push_back(value(caseHandle.getCaseValue()));
            out.blocks.push_back(blockIndex(caseHandle.getCaseSuccessor()));
        }
    } else if (llvm::isa<llvm::UnreachableInst>(instruction)) {
        out.opcode = ir::Opcode::Unreachable;
    } else if (auto *ret = llvm::dyn_cast<llvm::ReturnInst>(&instruction)) {
        out.opcode = ir::Opcode::Ret;
        if (ret->getReturnValue() != nullptr) {
            out.operands.push_back(value(ret->getReturnValue()));
        }
    } else if (auto *call = llvm::dyn_cast<llvm::CallInst>(&instruction)) {
        out.opcode = ir::Opcode::Call;
        const llvm::Function *callee = call->getCalledFunction();
        out.callee = callee != nullptr ? callee->getName().str() : "<indirect>";
        for (llvm::Value *argument : call->args()) {
            out.operands.push_back(value(argument));
        }
    } else {
        out.opcode = ir::Opcode::Unsupported;
        operands(instruction);
    }
    return true;
}

bool Reader::readFunction(llvm::Function &function, ir::Function &out)
{
    out.name = function.getName().str();
    out.returnType = type(function.getReturnType());
    for (llvm::Argument &argument : function.args()) {
        ir::Argument arg;
        arg.type = type(argument.getType());
        out.arguments.push_back(arg);
    }
    // 블록과 명령 번호를 먼저 정한다(phi·br이 뒤의 블록과 명령을 가리킬 수 있음).
    uint32_t blockNumber = 0;
    uint32_t instructionNumber = 0;
    for (llvm::BasicBlock &block : function) {
        mBlockIndex[&block] = blockNumber++;
        for (llvm::Instruction &instruction : block) {
            mInstructionIndex[&instruction] = instructionNumber++;
        }
    }
    out.instructions.resize(instructionNumber);
    for (llvm::BasicBlock &block : function) {
        ir::Block irBlock;
        irBlock.name = block.hasName() ? block.getName().str() : "";
        for (llvm::Instruction &instruction : block) {
            const uint32_t index = mInstructionIndex.at(&instruction);
            if (!readInstruction(instruction, out.instructions[index])) {
                return false;
            }
            irBlock.instructions.push_back(index);
        }
        out.blocks.push_back(irBlock);
    }
    return true;
}

// 진입 함수에서 닿는 모듈 안 함수(정의가 있고 @air.*·@llvm.*가 아닌 것)를 모두 읽는다(WI-17.001). Metal 컴파일러가 noinline으로
// 남긴 함수다(QuartzCore UberShader의 apply_color_opcode_noinline 등, METAL-ANALYSIS MA-68). 간접 호출은 생성 단계가 거절한다.
bool Reader::readCallees(llvm::Function &entry)
{
    std::vector<llvm::Function *> work = {&entry};
    std::map<const llvm::Function *, bool> seen = {{&entry, true}};
    while (!work.empty()) {
        llvm::Function *caller = work.back();
        work.pop_back();
        for (llvm::BasicBlock &block : *caller) {
            for (llvm::Instruction &instruction : block) {
                auto *call = llvm::dyn_cast<llvm::CallInst>(&instruction);
                llvm::Function *callee = call != nullptr ? call->getCalledFunction() : nullptr;
                if (callee == nullptr || callee->isDeclaration() || seen.count(callee) != 0) {
                    continue;
                }
                const llvm::StringRef name = callee->getName();
                if (name.starts_with("air.") || name.starts_with("llvm.")) {
                    continue;
                }
                seen[callee] = true;
                work.push_back(callee);
                ir::Function read;
                if (!readFunction(*callee, read)) {
                    return false;
                }
                mModule.functions.push_back(std::move(read));
            }
        }
    }
    return true;
}

const llvm::MDString *asString(const llvm::MDOperand &operand)
{
    return llvm::dyn_cast_or_null<llvm::MDString>(operand.get());
}

std::optional<uint32_t> asUint(const llvm::MDOperand &operand)
{
    if (auto *constant = llvm::dyn_cast_or_null<llvm::ConstantAsMetadata>(operand.get())) {
        if (auto *integer = llvm::dyn_cast<llvm::ConstantInt>(constant->getValue())) {
            return static_cast<uint32_t>(integer->getZExtValue());
        }
    }
    return std::nullopt;
}

// 중첩과 필드 수의 상한. 메타데이터가 망가졌거나 서로를 가리켜도 끝나게 한다(NFR-019).
constexpr uint32_t kMaxStructDepth = 16;
constexpr size_t kMaxStructMembers = 4096;

// air.struct_type_info: 필드마다 {i32 offset, i32 size, i32 배열 길이(0이면 배열 아님), !"형식", !"이름"}이 이어지고, 필드가 구조체면
// 그 앞에 !"air.struct_type_info", !안쪽 목록이 온다(MA-136). 인자 정보(reflection)에만 쓰므로 모양이 다르면 거기까지만 읽는다.
// argument buffer 필드의 [[id(n)]]: !{번호, "air.buffer"·"air.texture"·"air.sampler"·"air.indirect_constant", …, "air.location_index", n, 수, …}
// 또는 안쪽 필드의 시작 번호(정수). 개발 VM의 시험 셰이더에서 관찰(MA-147).
void readIndirectArgument(const llvm::MDOperand &operand, ir::StructMember &member)
{
    using Indirect = ir::StructMember::Indirect;
    if (const std::optional<uint32_t> base = asUint(operand)) {
        member.indirect = Indirect::Struct;
        member.indirectIndex = *base;
        return;
    }
    const auto *node = llvm::dyn_cast_or_null<llvm::MDNode>(operand.get());
    const llvm::MDString *role = node != nullptr && node->getNumOperands() > 1 ? asString(node->getOperand(1)) : nullptr;
    if (role == nullptr) {
        return;
    }
    const llvm::StringRef name = role->getString();
    member.indirect = name == "air.buffer" || name == "air.indirect_buffer" ? Indirect::Buffer
                      : name == "air.texture"                              ? Indirect::Texture
                      : name == "air.sampler"                              ? Indirect::Sampler
                      : name == "air.indirect_constant"                    ? Indirect::Constant
                                                                           : Indirect::Other;
    for (unsigned i = 2; i + 2 < node->getNumOperands(); ++i) {
        const llvm::MDString *key = asString(node->getOperand(i));
        if (key != nullptr && key->getString() == "air.location_index") {
            member.indirectIndex = asUint(node->getOperand(i + 1)).value_or(0);
            member.indirectCount = asUint(node->getOperand(i + 2)).value_or(1);
            return;
        }
    }
}

void readStructMembers(const llvm::MDNode *node, uint32_t parent, uint32_t depth, std::vector<ir::StructMember> &out)
{
    constexpr unsigned kFieldOperands = 5;
    if (node == nullptr || depth >= kMaxStructDepth) {
        return;
    }
    for (unsigned i = 0; i + kFieldOperands <= node->getNumOperands() && out.size() < kMaxStructMembers;) {
        const llvm::MDNode *inner = nullptr;
        const llvm::MDString *key = asString(node->getOperand(i));
        if (key != nullptr) {
            if (key->getString() != "air.struct_type_info" || i + 2 + kFieldOperands > node->getNumOperands()) {
                return;
            }
            inner = llvm::dyn_cast_or_null<llvm::MDNode>(node->getOperand(i + 1).get());
            i += 2;
        }
        const std::optional<uint32_t> offset = asUint(node->getOperand(i)), size = asUint(node->getOperand(i + 1)),
                                      length = asUint(node->getOperand(i + 2));
        const llvm::MDString *typeName = asString(node->getOperand(i + 3)), *name = asString(node->getOperand(i + 4));
        if (!offset || !size || !length || typeName == nullptr || name == nullptr) {
            return;
        }
        ir::StructMember member;
        member.name = name->getString().str();
        member.typeName = typeName->getString().str();
        member.offset = *offset;
        member.size = *size;
        member.arrayLength = *length;
        member.parent = parent;
        i += kFieldOperands;
        member.isStruct = inner != nullptr;
        const llvm::MDString *next = i + 1 < node->getNumOperands() ? asString(node->getOperand(i)) : nullptr;
        if (next != nullptr && next->getString() == "air.indirect_argument") {
            readIndirectArgument(node->getOperand(i + 1), member);
            i += 2;
        }
        out.push_back(member);
        if (inner != nullptr) {
            readStructMembers(inner, static_cast<uint32_t>(out.size()), depth + 1, out);
        }
    }
}

bool Reader::readKernelMetadata(const llvm::MDNode *kernel)
{
    // !{ptr @f, !{출력(없음)}, !{인자...}}
    if (kernel->getNumOperands() < 3) {
        mError = "air.kernel entry has " + std::to_string(kernel->getNumOperands()) + " operands, expected 3";
        return false;
    }
    const auto *arguments = llvm::dyn_cast_or_null<llvm::MDNode>(kernel->getOperand(2).get());
    if (arguments == nullptr) {
        mError = "air.kernel entry has no argument list";
        return false;
    }
    std::vector<ir::Argument> &out = mModule.kernel.arguments;
    for (const llvm::MDOperand &entry : arguments->operands()) {
        const auto *node = llvm::dyn_cast_or_null<llvm::MDNode>(entry.get());
        if (node == nullptr || node->getNumOperands() < 2) {
            mError = "malformed air.kernel argument entry";
            return false;
        }
        const std::optional<uint32_t> index = asUint(node->getOperand(0));
        const llvm::MDString *meaning = asString(node->getOperand(1));
        if (!index || *index >= out.size() || meaning == nullptr) {
            mError = "air.kernel argument entry has a bad index or meaning";
            return false;
        }
        ir::Argument &arg = out[*index];
        const std::string role = meaning->getString().str();
        if (role == "air.indirect_buffer") {
            arg.role = ir::ArgumentRole::Buffer;  // 내용은 보통 구조체이고, 포인터 자리는 변환기가 주소·번호로 읽는다(WI-30.009)
            arg.indirect = true;
        } else if (role == "air.buffer") {
            arg.role = ir::ArgumentRole::Buffer;
        } else if (role == "air.visible_function_table") {
            // 함수 테이블(WI-32.004): 칸마다 8바이트에 함수 번호를 담은 장치 메모리의 읽기 버퍼로 다룬다
            // (rewriteFunctionTableCalls). 메타데이터에 air.address_space가 없어 여기서 정한다.
            arg.role = ir::ArgumentRole::Buffer;
            arg.addressSpace = kDeviceAddressSpace;
            arg.access = ir::Access::Read;
        } else if (role == "air.thread_position_in_grid") {
            arg.role = ir::ArgumentRole::ThreadPositionInGrid;
        } else if (role == "air.thread_position_in_threadgroup") {
            arg.role = ir::ArgumentRole::ThreadPositionInThreadgroup;
        } else if (role == "air.threads_per_threadgroup") {
            arg.role = ir::ArgumentRole::ThreadsPerThreadgroup;
        } else if (role == "air.threadgroup_position_in_grid") {
            arg.role = ir::ArgumentRole::ThreadgroupPositionInGrid;
        } else if (role == "air.threadgroups_per_grid") {
            arg.role = ir::ArgumentRole::ThreadgroupsPerGrid;
        } else if (role == "air.threads_per_grid") {
            arg.role = ir::ArgumentRole::ThreadsPerGrid;
        } else if (role == "air.dispatch_threads_per_threadgroup") {
            arg.role = ir::ArgumentRole::DispatchThreadsPerThreadgroup;
        } else if (role == "air.thread_index_in_threadgroup") {
            arg.role = ir::ArgumentRole::ThreadIndexInThreadgroup;
        } else if (role == "air.thread_index_in_simdgroup") {
            arg.role = ir::ArgumentRole::ThreadIndexInSimdgroup;
        } else if (role == "air.simdgroup_index_in_threadgroup") {
            arg.role = ir::ArgumentRole::SimdgroupIndexInThreadgroup;
        } else if (role == "air.threads_per_simdgroup") {
            arg.role = ir::ArgumentRole::ThreadsPerSimdgroup;
        } else if (role == "air.simdgroups_per_threadgroup") {
            arg.role = ir::ArgumentRole::SimdgroupsPerThreadgroup;
        } else if (role == "air.thread_index_in_quadgroup") {
            arg.role = ir::ArgumentRole::ThreadIndexInQuadgroup;
        } else if (role == "air.quadgroup_index_in_threadgroup") {
            arg.role = ir::ArgumentRole::QuadgroupIndexInThreadgroup;
        } else if (role == "air.quadgroups_per_threadgroup") {
            arg.role = ir::ArgumentRole::QuadgroupsPerThreadgroup;
        } else if (role == "air.point_coord") {
            arg.role = ir::ArgumentRole::PointCoord;
        } else if (role == "air.sample_id") {
            arg.role = ir::ArgumentRole::SampleId;
        } else if (role == "air.sample_mask_in") {
            arg.role = ir::ArgumentRole::SampleMaskIn;
        } else if (role == "air.viewport_array_index") {
            arg.role = ir::ArgumentRole::ViewportIndexIn;  // WI-32.006
        } else if (role == "air.render_target_array_index") {
            arg.role = ir::ArgumentRole::LayerIn;
        } else if (role == "air.position_in_patch") {
            arg.role = ir::ArgumentRole::PositionInPatch;  // WI-32.006
        } else if (role == "air.patch_id") {
            arg.role = ir::ArgumentRole::PatchId;
        } else if (role == "air.patch_input") {
            arg.role = ir::ArgumentRole::PatchInput;  // air.location_index는 아래 키 읽기에서
        } else if (role == "air.patch_control_point_input") {
            // !{번호, "air.patch_control_point_input", !{"air.patch_control_point_function", ptr @f}, !{"air.location_index", n, 1, ...}...}
            arg.role = ir::ArgumentRole::PatchControlPointInput;
            for (unsigned i = 2; i < node->getNumOperands(); ++i) {
                const auto *item = llvm::dyn_cast_or_null<llvm::MDNode>(node->getOperand(i).get());
                const llvm::MDString *key = item != nullptr && item->getNumOperands() >= 2 ? asString(item->getOperand(0)) : nullptr;
                if (key == nullptr) {
                    continue;
                }
                if (key->getString() == "air.patch_control_point_function") {
                    if (auto *f = llvm::mdconst::dyn_extract_or_null<llvm::Function>(item->getOperand(1))) {
                        arg.controlPointFunction = f->getName().str();
                    }
                } else if (key->getString() == "air.location_index") {
                    const std::optional<uint32_t> location = asUint(item->getOperand(1));
                    if (!location) {
                        mError = "control point attribute without a location";
                        return false;
                    }
                    bool unused = false;
                    for (unsigned k = 2; k < item->getNumOperands(); ++k) {
                        const llvm::MDString *flag = asString(item->getOperand(k));
                        unused = unused || (flag != nullptr && flag->getString() == "air.arg_unused");
                    }
                    arg.controlPointFields.emplace_back(*location, unused);
                }
            }
            if (arg.controlPointFunction.empty()) {
                mError = "air.patch_control_point_input without a control point function";
                return false;
            }
        } else if (role == "air.vertex_id") {
            arg.role = ir::ArgumentRole::VertexId;
        } else if (role == "air.instance_id") {
            arg.role = ir::ArgumentRole::InstanceId;
        } else if (role == "air.base_vertex") {
            arg.role = ir::ArgumentRole::BaseVertex;
        } else if (role == "air.base_instance") {
            arg.role = ir::ArgumentRole::BaseInstance;
        } else if (role == "air.vertex_input") {
            arg.role = ir::ArgumentRole::VertexInput;
        } else if (role == "air.position" && mModule.kernel.stage == ir::Stage::Fragment) {
            arg.role = ir::ArgumentRole::FragmentPosition;
        } else if (role == "air.front_facing") {
            arg.role = ir::ArgumentRole::FrontFacing;
        } else if (role == "air.texture") {
            arg.role = ir::ArgumentRole::Texture;
        } else if (role == "air.sampler") {
            arg.role = ir::ArgumentRole::Sampler;
        } else if (role == "air.fragment_input") {
            arg.role = ir::ArgumentRole::FragmentInput;
            if (const llvm::MDString *varying = node->getNumOperands() > 2 ? asString(node->getOperand(2)) : nullptr) {
                arg.varying = varying->getString().str();
            }
        } else {
            arg.role = ir::ArgumentRole::Other;
            arg.attribute = role;
        }
        // 이어지는 키-값. 키 뒤에 정수(또는 문자열)가 오는 키만 읽고, 값이 없는 표시(air.read 등)는 접근 방식으로 본다.
        for (unsigned i = 2; i < node->getNumOperands(); ++i) {
            const llvm::MDString *keyString = asString(node->getOperand(i));
            if (keyString == nullptr) {
                continue;  // 앞 키의 값이었던 것
            }
            const std::string key = keyString->getString().str();
            const bool hasNext = i + 1 < node->getNumOperands();
            if (key == "air.perspective") {
                arg.interpolation = ir::Interpolation::Perspective;
            } else if (key == "air.no_perspective") {
                arg.interpolation = ir::Interpolation::NoPerspective;
            } else if (key == "air.flat") {
                arg.interpolation = ir::Interpolation::Flat;
            } else if (key == "air.center") {
                arg.sampling = ir::Sampling::Center;
            } else if (key == "air.centroid") {
                arg.sampling = ir::Sampling::Centroid;
            } else if (key == "air.sample") {
                // 텍스처에서는 접근 한정자(sample), 조각 입력에서는 표본 위치 보간
                if (arg.role == ir::ArgumentRole::Texture) {
                    arg.textureAccess = ir::TextureAccess::Sample;
                } else {
                    arg.sampling = ir::Sampling::Sample;
                }
            } else if (key == "air.arg_unused") {
                arg.unused = true;
            } else if (key == "air.read") {
                arg.access = ir::Access::Read;
                arg.textureAccess = ir::TextureAccess::Read;
            } else if (key == "air.write") {
                arg.access = ir::Access::Write;
                arg.textureAccess = ir::TextureAccess::Write;
            } else if (key == "air.read_write") {
                arg.access = ir::Access::ReadWrite;
                arg.textureAccess = ir::TextureAccess::ReadWrite;
            } else if (key == "air.location_index" && hasNext) {
                arg.locationIndex = asUint(node->getOperand(i + 1));
            } else if (key == "air.address_space" && hasNext) {
                arg.addressSpace = asUint(node->getOperand(i + 1)).value_or(0);
            } else if (key == "air.arg_type_size" && hasNext) {
                arg.argTypeSize = asUint(node->getOperand(i + 1)).value_or(0);
            } else if (key == "air.arg_type_align_size" && hasNext) {
                arg.argTypeAlign = asUint(node->getOperand(i + 1)).value_or(0);
            } else if (key == "air.buffer_size" && hasNext) {
                arg.bufferSize = asUint(node->getOperand(i + 1));
            } else if (key == "air.struct_type_info" && hasNext) {
                readStructMembers(llvm::dyn_cast_or_null<llvm::MDNode>(node->getOperand(i + 1).get()), ir::StructMember::kTopLevel, 0,
                                  arg.members);
            } else if (key == "air.arg_type_name" && hasNext) {
                if (const llvm::MDString *name = asString(node->getOperand(i + 1))) {
                    arg.argTypeName = name->getString().str();
                }
            } else if (key == "air.arg_name" && hasNext) {
                if (const llvm::MDString *name = asString(node->getOperand(i + 1))) {
                    arg.name = name->getString().str();
                }
            }
        }
    }
    return true;
}

// 출력 목록: !{!{!"air.<의미>", ...}, ...}. 반환값이 구조체면 필드 순서와 같다.
bool Reader::readOutputMetadata(const llvm::MDNode *entry)
{
    const auto *outputs = llvm::dyn_cast_or_null<llvm::MDNode>(entry->getOperand(1).get());
    if (outputs == nullptr) {
        mError = "entry point has no output list";
        return false;
    }
    for (const llvm::MDOperand &item : outputs->operands()) {
        const auto *node = llvm::dyn_cast_or_null<llvm::MDNode>(item.get());
        const llvm::MDString *meaning = node != nullptr && node->getNumOperands() > 0 ? asString(node->getOperand(0)) : nullptr;
        if (meaning == nullptr) {
            mError = "malformed output entry";
            return false;
        }
        ir::Output output;
        const std::string role = meaning->getString().str();
        if (role == "air.position") {
            output.role = ir::OutputRole::Position;
        } else if (role == "air.vertex_output") {
            output.role = ir::OutputRole::VertexOutput;
            if (const llvm::MDString *varying = node->getNumOperands() > 1 ? asString(node->getOperand(1)) : nullptr) {
                output.varying = varying->getString().str();
            }
        } else if (role == "air.point_size") {
            output.role = ir::OutputRole::PointSize;
        } else if (role == "air.depth") {
            output.role = ir::OutputRole::Depth;
        } else if (role == "air.sample_mask") {
            output.role = ir::OutputRole::SampleMask;
        } else if (role == "air.viewport_array_index") {
            output.role = ir::OutputRole::ViewportIndex;  // WI-32.006
        } else if (role == "air.render_target_array_index") {
            output.role = ir::OutputRole::Layer;
        } else if (role == "air.render_target") {
            const std::optional<uint32_t> target = node->getNumOperands() > 1 ? asUint(node->getOperand(1)) : std::nullopt;
            const std::optional<uint32_t> index = node->getNumOperands() > 2 ? asUint(node->getOperand(2)) : std::nullopt;
            if (!target || !index) {
                mError = "air.render_target output without attachment numbers";
                return false;
            }
            output.role = ir::OutputRole::RenderTarget;
            output.renderTarget = *target;
            output.renderTargetIndex = *index;
        } else {
            output.role = ir::OutputRole::Other;
            output.attribute = role;
        }
        for (unsigned i = 1; i + 1 < node->getNumOperands(); ++i) {
            const llvm::MDString *key = asString(node->getOperand(i));
            const llvm::MDString *text = asString(node->getOperand(i + 1));
            if (key != nullptr && text != nullptr && key->getString() == "air.arg_type_name") {
                output.argTypeName = text->getString().str();
            } else if (key != nullptr && text != nullptr && key->getString() == "air.arg_name") {
                output.name = text->getString().str();
            }
        }
        mModule.kernel.outputs.push_back(output);
    }
    return readPatchMetadata(entry);
}

// 테셀레이션 뒤 정점 함수는 진입 메타데이터 끝에 {"air.patch", "triangle"|"quad", "air.patch_control_point", N}을 단다
// (WI-32.006, METAL-ANALYSIS MA-170: 시험 셰이더를 컴파일해 관찰).
bool Reader::readPatchMetadata(const llvm::MDNode *entry)
{
    for (unsigned k = 3; k < entry->getNumOperands(); ++k) {
        const auto *node = llvm::dyn_cast_or_null<llvm::MDNode>(entry->getOperand(k).get());
        const llvm::MDString *key = node != nullptr && node->getNumOperands() >= 2 ? asString(node->getOperand(0)) : nullptr;
        if (key == nullptr || key->getString() != "air.patch") {
            continue;
        }
        const llvm::MDString *kind = asString(node->getOperand(1));
        if (kind != nullptr && kind->getString() == "triangle") {
            mModule.kernel.patch = ir::PatchKind::Triangle;
        } else if (kind != nullptr && kind->getString() == "quad") {
            mModule.kernel.patch = ir::PatchKind::Quad;
        } else {
            mError = "air.patch with an unknown patch kind";
            return false;
        }
        for (unsigned i = 2; i + 1 < node->getNumOperands(); ++i) {
            const llvm::MDString *name = asString(node->getOperand(i));
            if (name != nullptr && name->getString() == "air.patch_control_point") {
                mModule.kernel.patchControlPoints = asUint(node->getOperand(i + 1)).value_or(0);
            }
        }
    }
    return true;
}

}  // namespace

namespace testing {
void (*afterLlvmParse)() = nullptr;
}  // namespace testing

namespace {

// 비트코드를 파싱하고 검증한다. 실패하면 nullptr과 이유.
std::unique_ptr<llvm::Module> parseModule(BitcodeSpan bitcode, llvm::LLVMContext &context, std::string &error)
{
    const llvm::StringRef bytes(reinterpret_cast<const char *>(bitcode.data), bitcode.size);
    llvm::Expected<std::unique_ptr<llvm::Module>> parsed = llvm::parseBitcodeFile(llvm::MemoryBufferRef(bytes, "air"), context);
    if (!parsed) {
        error = "cannot read bitcode: " + llvm::toString(parsed.takeError());
        return nullptr;
    }
    // 비트코드 리더는 형식만 확인하므로 망가진 입력에서 규칙을 어긴 IR(phi가 선행 블록이 아닌 블록을 가리킴, 진입 블록으로
    // 가는 분기 등)이 나올 수 있다. 그대로 옮기면 잘못된 SPIR-V가 된다(WI-12.007 무작위 입력 시험에서 확인, REQ-101).
    // LLVM 검증기로 먼저 거른다.
    std::string verifyErrors;
    llvm::raw_string_ostream verifyStream(verifyErrors);
    if (llvm::verifyModule(**parsed, &verifyStream)) {
        verifyStream.flush();
        error = "bitcode is not valid LLVM IR: " + verifyErrors.substr(0, verifyErrors.find('\n'));
        return nullptr;
    }
    return std::move(*parsed);
}

// 특수화하지 않은 함수 상수를 쓰면 그 수.
unsigned functionConstantCount(const llvm::Module &module)
{
    const llvm::NamedMDNode *constants = module.getNamedMetadata("air.function_constants");
    return constants != nullptr ? constants->getNumOperands() : 0;
}

// 셰이더 안의 constexpr sampler: !air.sampler_states = !{!{!"air.sampler_state", ptr addrspace(2) @전역}}
void readSamplerStates(const llvm::Module &module, Reader &reader, ir::Module &out)
{
    const llvm::NamedMDNode *states = module.getNamedMetadata("air.sampler_states");
    for (unsigned i = 0; states != nullptr && i < states->getNumOperands(); ++i) {
        const llvm::MDNode *node = states->getOperand(i);
        auto *global = node->getNumOperands() > 1 ? llvm::mdconst::dyn_extract_or_null<llvm::GlobalVariable>(node->getOperand(1)) : nullptr;
        if (global != nullptr) {
            out.samplerStates.push_back(reader.globalConstant(global));
        }
    }
}

// 부르지만 몸이 없는 "<이름>.MTL_VISIBLE_FN_REF"를 linked에서 찾아 module.functions에 넣는다. 넣은 함수가 또 다른 것을 부를 수 있어
// 더 넣을 것이 없을 때까지 되풀이한다. linked에 없는 것은 그대로 두어 생성기가 이름과 함께 거절한다.
bool readLinkedFunctions(const std::vector<LinkedFunction> &linked, ir::Module &module, std::string &error)
{
    static const std::string kSuffix = ".MTL_VISIBLE_FN_REF";
    std::set<std::string> done;
    for (;;) {
        std::string wanted;
        const auto scan = [&](const ir::Function &function) {
            for (const ir::Instruction &in : function.instructions) {
                if (wanted.empty() && in.callee.size() > kSuffix.size() &&
                    in.callee.compare(in.callee.size() - kSuffix.size(), kSuffix.size(), kSuffix) == 0 && done.count(in.callee) == 0) {
                    wanted = in.callee;
                }
            }
        };
        scan(module.kernel);
        for (const ir::Function &function : module.functions) {
            scan(function);
        }
        if (wanted.empty()) {
            return true;
        }
        done.insert(wanted);
        const std::string name = wanted.substr(0, wanted.size() - kSuffix.size());
        const auto source = std::find_if(linked.begin(), linked.end(), [&](const LinkedFunction &f) { return f.name == name; });
        if (source == linked.end()) {
            continue;
        }
        llvm::LLVMContext context;
        const std::unique_ptr<llvm::Module> parsed = parseModule(source->bitcode, context, error);
        if (parsed == nullptr) {
            error = "linked function '" + name + "': " + error;
            return false;
        }
        llvm::Function *function = parsed->getFunction(name);
        if (function == nullptr || function->isDeclaration() || functionConstantCount(*parsed) > 0) {
            error = "linked function '" + name + "' has no specialized body";
            return false;
        }
        Reader reader(module, parsed->getDataLayout(), error);
        const size_t first = module.functions.size();
        ir::Function body;
        if (!reader.readFunction(*function, body)) {
            return false;
        }
        module.functions.push_back(std::move(body));
        if (!reader.readCallees(*function)) {
            return false;
        }
        readSamplerStates(*parsed, reader, module);
        // 모듈이 달라도 안쪽 함수 이름은 같을 수 있다(_ZL…). 이 모듈에서 온 함수는 연결 이름을 앞에 붙여 나눈다.
        std::map<std::string, std::string> renamed;
        for (size_t i = first; i < module.functions.size(); ++i) {
            const std::string previous = module.functions[i].name;
            module.functions[i].name = i == first ? wanted : wanted + "/" + previous;
            renamed[previous] = module.functions[i].name;
        }
        for (size_t i = first; i < module.functions.size(); ++i) {
            for (ir::Instruction &in : module.functions[i].instructions) {
                const auto found = renamed.find(in.callee);
                if (found != renamed.end()) {
                    in.callee = found->second;
                }
            }
        }
    }
}

// 함수 형식을 글로 나타낸다. 서로 다른 LLVMContext의 형식을 비교할 때 쓴다.
std::string functionTypeText(llvm::FunctionType *type)
{
    std::string text;
    llvm::raw_string_ostream stream(text);
    type->print(stream);
    return stream.str();
}

// 함수 테이블 호출(WI-32.004, METAL-DESIGN §10.8, MA-168). SPIR-V에는 함수 포인터가 없다. AIR은 테이블 호출을
// air.get_function_pointer_visible_function_table(테이블, 번호)로 포인터를 얻어 간접 호출한다. 이것을
//   번호 = 테이블[번호] (칸마다 8바이트, 아래 32비트가 함수 번호. 0은 빈 칸)
//   switch 번호 { case k: r = <연결 함수 k-1>.MTL_VISIBLE_FN_REF(인자...) }
// 로 바꾼다. 함수 번호는 파이프라인이 변환기에 넘긴 연결 함수 목록의 순번 + 1이고(번들의 functionHandleWithFunction:과
// 같음), 후보는 호출과 함수 형식이 같은 연결 함수만이다. 빈 칸·맞지 않는 번호는 0(또는 아무 일 없음)이다. 연결 함수는 이후
// readLinkedFunctions가 읽고 인라인한다.
bool rewriteFunctionTableCalls(llvm::Module &module, const std::vector<LinkedFunction> &linked, std::string &error)
{
    llvm::Function *getter = module.getFunction("air.get_function_pointer_visible_function_table");
    if (getter == nullptr) {
        return true;
    }
    // 연결 함수마다 함수 형식(읽지 못하면 빈 글: 후보에서 빠짐)
    std::vector<std::string> linkedTypes(linked.size());
    for (size_t i = 0; i < linked.size(); ++i) {
        llvm::LLVMContext context;
        std::string ignored;
        const std::unique_ptr<llvm::Module> parsed = parseModule(linked[i].bitcode, context, ignored);
        llvm::Function *function = parsed != nullptr ? parsed->getFunction(linked[i].name) : nullptr;
        if (function != nullptr && !function->isDeclaration()) {
            linkedTypes[i] = functionTypeText(function->getFunctionType());
        }
    }
    std::vector<llvm::CallInst *> lookups;
    for (llvm::User *user : getter->users()) {
        if (auto *call = llvm::dyn_cast<llvm::CallInst>(user); call != nullptr && call->getCalledOperand() == getter) {
            lookups.push_back(call);
        }
    }
    llvm::IntegerType *i32 = llvm::Type::getInt32Ty(module.getContext());
    llvm::IntegerType *i64 = llvm::Type::getInt64Ty(module.getContext());
    for (llvm::CallInst *lookup : lookups) {
        // 포인터를 거쳐 가는 bitcast와 그 포인터로 부르는 호출을 모은다. 다른 쓰임(저장, 비교 등)은 받지 않는다.
        std::vector<llvm::Value *> pending{lookup};
        std::vector<llvm::Instruction *> casts;
        std::vector<llvm::CallInst *> calls;
        while (!pending.empty()) {
            llvm::Value *value = pending.back();
            pending.pop_back();
            for (llvm::User *user : value->users()) {
                if (auto *cast = llvm::dyn_cast<llvm::CastInst>(user); cast != nullptr && cast->getType()->isPointerTy()) {
                    casts.push_back(cast);
                    pending.push_back(cast);
                } else if (auto *call = llvm::dyn_cast<llvm::CallInst>(user); call != nullptr && call->getCalledOperand() == value) {
                    calls.push_back(call);
                } else {
                    error = "a visible function table entry is used other than for a call";
                    return false;
                }
            }
        }
        llvm::IRBuilder<> builder(lookup);
        llvm::Value *slot = builder.CreateGEP(i64, lookup->getArgOperand(0), builder.CreateZExt(lookup->getArgOperand(1), i64));
        llvm::Value *id = builder.CreateTrunc(builder.CreateLoad(i64, slot), i32, "vft.id");
        for (llvm::CallInst *call : calls) {
            llvm::FunctionType *type = call->getFunctionType();
            const std::string typeText = functionTypeText(type);
            llvm::BasicBlock *before = call->getParent();
            llvm::BasicBlock *after = before->splitBasicBlock(call, "vft.after");
            before->getTerminator()->eraseFromParent();
            llvm::Function *parent = before->getParent();
            llvm::BasicBlock *fallback = llvm::BasicBlock::Create(module.getContext(), "vft.none", parent, after);
            llvm::IRBuilder<>(fallback).CreateBr(after);
            llvm::SwitchInst *choose = llvm::IRBuilder<>(before).CreateSwitch(id, fallback);
            llvm::PHINode *result = nullptr;
            if (!type->getReturnType()->isVoidTy()) {
                result = llvm::PHINode::Create(type->getReturnType(), 0, "vft.result", &*after->getFirstInsertionPt());
                result->addIncoming(llvm::Constant::getNullValue(type->getReturnType()), fallback);
            }
            std::vector<llvm::Value *> arguments(call->arg_begin(), call->arg_end());
            for (size_t k = 0; k < linked.size(); ++k) {
                if (linkedTypes[k] != typeText) {
                    continue;
                }
                llvm::BasicBlock *pick = llvm::BasicBlock::Create(module.getContext(), "vft.call", parent, after);
                llvm::IRBuilder<> pickBuilder(pick);
                llvm::FunctionCallee callee = module.getOrInsertFunction(linked[k].name + ".MTL_VISIBLE_FN_REF", type);
                llvm::CallInst *direct = pickBuilder.CreateCall(callee, arguments);
                pickBuilder.CreateBr(after);
                if (result != nullptr) {
                    result->addIncoming(direct, pick);
                }
                choose->addCase(llvm::ConstantInt::get(i32, k + 1), pick);
            }
            if (result != nullptr) {
                call->replaceAllUsesWith(result);
            }
            call->eraseFromParent();
        }
        for (auto it = casts.rbegin(); it != casts.rend(); ++it) {
            (*it)->eraseFromParent();
        }
        lookup->eraseFromParent();
    }
    return true;
}

// 진입 함수를 찾아 읽는다. graphics면 정점·조각 목록도 찾는다.
ReadResult readFunction(BitcodeSpan bitcode, const std::string &functionName, bool graphics, const std::vector<LinkedFunction> &linked)
{
    ReadResult result;
    llvm::LLVMContext context;
    const std::unique_ptr<llvm::Module> parsed = parseModule(bitcode, context, result.error);
    if (parsed == nullptr) {
        return result;
    }
    if (testing::afterLlvmParse != nullptr) {
        testing::afterLlvmParse();
    }
    llvm::Module &module = *parsed;
    result.module.targetTriple = module.getTargetTriple();
    if (result.module.targetTriple.rfind(kAirTriplePrefix, 0) != 0) {
        result.error = "not AIR bitcode (target " + result.module.targetTriple + ")";
        return result;
    }
    if (const llvm::NamedMDNode *version = module.getNamedMetadata("air.version")) {
        if (version->getNumOperands() > 0) {
            for (const llvm::MDOperand &part : version->getOperand(0)->operands()) {
                result.module.airVersion.push_back(asUint(part).value_or(0));
            }
        }
    }
    // 요청한 함수를 진입 함수 목록에서 찾는다. 없으면 있는 함수 이름을 알려 준다.
    const struct {
        const char *list;
        ir::Stage stage;
    } lists[] = {{kKernelListName, ir::Stage::Kernel}, {kVertexListName, ir::Stage::Vertex}, {kFragmentListName, ir::Stage::Fragment}};
    const llvm::MDNode *entry = nullptr;
    llvm::Function *function = nullptr;
    ir::Stage stage = ir::Stage::Kernel;
    std::string available;
    for (const auto &list : lists) {
        if (!graphics && list.stage != ir::Stage::Kernel) {
            continue;
        }
        const llvm::NamedMDNode *entries = module.getNamedMetadata(list.list);
        for (unsigned i = 0; entries != nullptr && i < entries->getNumOperands(); ++i) {
            const llvm::MDNode *node = entries->getOperand(i);
            if (node->getNumOperands() == 0) {
                continue;
            }
            auto *candidate = llvm::mdconst::dyn_extract_or_null<llvm::Function>(node->getOperand(0));
            if (candidate == nullptr) {
                continue;
            }
            available += (available.empty() ? "" : ", ") + candidate->getName().str();
            if (candidate->getName() == functionName && function == nullptr) {
                entry = node;
                function = candidate;
                stage = list.stage;
            }
        }
    }
    const char *kind = graphics ? "function" : "kernel";
    const char *plural = graphics ? "functions" : "kernels";
    if (function == nullptr) {
        result.status = ReadStatus::FunctionNotFound;
        result.error = std::string(kind) + " '" + functionName + "' not found (" + plural + ": " + (available.empty() ? "none" : available) + ")";
        return result;
    }
    if (function->isDeclaration()) {
        result.error = std::string(kind) + " '" + functionName + "' has no body";
        return result;
    }
    // 함수 상수는 Metal이 특수화할 때(newFunctionWithName:constantValues:) 접고 인라인해 함수 객체의 비트코드에서 사라진다
    // (MA-62). 특수화하지 않은 모듈은 정적 초기화 함수·함수 상수 전역 변수를 갖고 있어 받지 않는다.
    if (const unsigned constants = functionConstantCount(module); constants > 0) {
        result.status = ReadStatus::Unsupported;
        result.error = std::string(kind) + " '" + functionName + "' uses " + std::to_string(constants) +
                       " function constants that are not specialized (create it with newFunctionWithName:constantValues:)";
        return result;
    }
    result.module.kernel.stage = stage;
    if (!rewriteFunctionTableCalls(module, linked, result.error)) {
        result.status = ReadStatus::Unsupported;
        return result;
    }
    Reader reader(result.module, module.getDataLayout(), result.error);
    if (!reader.readFunction(*function, result.module.kernel) || !reader.readCallees(*function) || !reader.readKernelMetadata(entry) ||
        (stage != ir::Stage::Kernel && !reader.readOutputMetadata(entry))) {
        return result;
    }
    readSamplerStates(module, reader, result.module);
    if (!readLinkedFunctions(linked, result.module, result.error)) {
        return result;
    }
    result.status = ReadStatus::Ok;
    return result;
}

}  // namespace

ReadResult readKernel(BitcodeSpan bitcode, const std::string &functionName, const std::vector<LinkedFunction> &linked)
{
    return readFunction(bitcode, functionName, false, linked);
}

ReadResult readEntry(BitcodeSpan bitcode, const std::string &functionName, const std::vector<LinkedFunction> &linked)
{
    return readFunction(bitcode, functionName, true, linked);
}

}  // namespace vvair2spv::air
