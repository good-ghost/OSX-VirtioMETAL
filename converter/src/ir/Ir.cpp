// 변환기 내부 표현 (P12, WI-12.003).
#include "ir/Ir.hpp"

namespace vvair2spv::ir {

bool Type::operator==(const Type &other) const
{
    return kind == other.kind && bits == other.bits && element == other.element && count == other.count &&
           fields == other.fields && name == other.name && addressSpace == other.addressSpace && packed == other.packed;
}

TypeId Module::internType(const Type &type)
{
    for (TypeId id = 0; id < types.size(); ++id) {
        if (types[id] == type) {
            return id;
        }
    }
    types.push_back(type);
    return static_cast<TypeId>(types.size() - 1);
}

const char *opcodeName(Opcode opcode)
{
    switch (opcode) {
    case Opcode::Add: return "add";
    case Opcode::Sub: return "sub";
    case Opcode::Mul: return "mul";
    case Opcode::UDiv: return "udiv";
    case Opcode::SDiv: return "sdiv";
    case Opcode::URem: return "urem";
    case Opcode::SRem: return "srem";
    case Opcode::Shl: return "shl";
    case Opcode::LShr: return "lshr";
    case Opcode::AShr: return "ashr";
    case Opcode::And: return "and";
    case Opcode::Or: return "or";
    case Opcode::Xor: return "xor";
    case Opcode::FAdd: return "fadd";
    case Opcode::FSub: return "fsub";
    case Opcode::FMul: return "fmul";
    case Opcode::FDiv: return "fdiv";
    case Opcode::FRem: return "frem";
    case Opcode::FNeg: return "fneg";
    case Opcode::ICmp: return "icmp";
    case Opcode::FCmp: return "fcmp";
    case Opcode::Select: return "select";
    case Opcode::ZExt: return "zext";
    case Opcode::SExt: return "sext";
    case Opcode::Trunc: return "trunc";
    case Opcode::FPToUI: return "fptoui";
    case Opcode::FPToSI: return "fptosi";
    case Opcode::UIToFP: return "uitofp";
    case Opcode::SIToFP: return "sitofp";
    case Opcode::FPExt: return "fpext";
    case Opcode::FPTrunc: return "fptrunc";
    case Opcode::BitCast: return "bitcast";
    case Opcode::Freeze: return "freeze";
    case Opcode::Load: return "load";
    case Opcode::Store: return "store";
    case Opcode::GetElementPtr: return "getelementptr";
    case Opcode::ExtractElement: return "extractelement";
    case Opcode::InsertElement: return "insertelement";
    case Opcode::ShuffleVector: return "shufflevector";
    case Opcode::ExtractValue: return "extractvalue";
    case Opcode::InsertValue: return "insertvalue";
    case Opcode::Alloca: return "alloca";
    case Opcode::Phi: return "phi";
    case Opcode::Br: return "br";
    case Opcode::Switch: return "switch";
    case Opcode::Ret: return "ret";
    case Opcode::Unreachable: return "unreachable";
    case Opcode::Call: return "call";
    case Opcode::Unsupported: return "unsupported";
    }
    return "?";
}

const char *roleName(ArgumentRole role)
{
    switch (role) {
    case ArgumentRole::Buffer: return "buffer";
    case ArgumentRole::ThreadPositionInGrid: return "thread_position_in_grid";
    case ArgumentRole::ThreadPositionInThreadgroup: return "thread_position_in_threadgroup";
    case ArgumentRole::ThreadsPerThreadgroup: return "threads_per_threadgroup";
    case ArgumentRole::ThreadgroupPositionInGrid: return "threadgroup_position_in_grid";
    case ArgumentRole::ThreadIndexInThreadgroup: return "thread_index_in_threadgroup";
    case ArgumentRole::ThreadgroupsPerGrid: return "threadgroups_per_grid";
    case ArgumentRole::ThreadsPerGrid: return "threads_per_grid";
    case ArgumentRole::DispatchThreadsPerThreadgroup: return "dispatch_threads_per_threadgroup";
    case ArgumentRole::ThreadIndexInSimdgroup: return "thread_index_in_simdgroup";
    case ArgumentRole::SimdgroupIndexInThreadgroup: return "simdgroup_index_in_threadgroup";
    case ArgumentRole::ThreadsPerSimdgroup: return "threads_per_simdgroup";
    case ArgumentRole::SimdgroupsPerThreadgroup: return "simdgroups_per_threadgroup";
    case ArgumentRole::ThreadIndexInQuadgroup: return "thread_index_in_quadgroup";
    case ArgumentRole::QuadgroupIndexInThreadgroup: return "quadgroup_index_in_threadgroup";
    case ArgumentRole::QuadgroupsPerThreadgroup: return "quadgroups_per_threadgroup";
    case ArgumentRole::VertexId: return "vertex_id";
    case ArgumentRole::InstanceId: return "instance_id";
    case ArgumentRole::BaseVertex: return "base_vertex";
    case ArgumentRole::BaseInstance: return "base_instance";
    case ArgumentRole::VertexInput: return "vertex_input";
    case ArgumentRole::FragmentPosition: return "position";
    case ArgumentRole::FrontFacing: return "front_facing";
    case ArgumentRole::PointCoord: return "point_coord";
    case ArgumentRole::SampleId: return "sample_id";
    case ArgumentRole::SampleMaskIn: return "sample_mask";
    case ArgumentRole::ViewportIndexIn: return "viewport_array_index";
    case ArgumentRole::LayerIn: return "render_target_array_index";
    case ArgumentRole::PositionInPatch: return "position_in_patch";
    case ArgumentRole::PatchId: return "patch_id";
    case ArgumentRole::PatchControlPointInput: return "patch_control_point_input";
    case ArgumentRole::PatchInput: return "patch_input";
    case ArgumentRole::FragmentInput: return "fragment_input";
    case ArgumentRole::Texture: return "texture";
    case ArgumentRole::Sampler: return "sampler";
    case ArgumentRole::Other: return "other";
    }
    return "?";
}

}  // namespace vvair2spv::ir
