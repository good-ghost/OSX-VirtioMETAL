// LLVM 제어 흐름 → SPIR-V 구조화 제어 흐름 (P12 WI-12.005, 재작성·switch WI-16.002).
#include "spirv/Structurizer.hpp"

#include "spirv/Cfg.hpp"
#include "spirv/CfgRewrite.hpp"

#include <algorithm>
#include <iterator>
#include <map>
#include <set>
#include <stdexcept>

namespace vvair2spv::spv {

namespace {

using cfg::Analysis;
using cfg::CfgError;
using cfg::kNone;

// 재작성 한도. 구조화 한 번이 실패할 때마다 재작성 하나를 하고 처음부터 다시 구조화한다. 셰이더 하나에 필요한 재작성은
// 몇 번이다. 함수 크기는 처음의 kGrowthFactor배 + kGrowthSlack 명령까지 허용한다(꼬리 복제가 불어나는 것을 막음).
constexpr int kMaxRewrites = 64;
constexpr size_t kGrowthFactor = 4;
constexpr size_t kGrowthSlack = 1024;

// 구조화가 실패했지만 재작성으로 고칠 수 있는 곳. 블록 번호는 구조화를 시작할 때의 함수 기준이다.
struct RewriteRequest {
    enum class Kind { None, Duplicate, CollectBreaks } kind = Kind::None;
    std::vector<uint32_t> sources;  // Duplicate: target으로 가는 간선의 출발 블록들
    uint32_t target = kNone;        // Duplicate: 여러 구문에서 들어오는 블록
    uint32_t loop = kNone;          // CollectBreaks: 반복문 머리
};

struct RewriteNeeded {
    std::string message;
    RewriteRequest request;
};

class Structurizer {
public:
    explicit Structurizer(ir::Module &module)
        : mFunction(module.kernel), mEditor(module, module.kernel), mOriginalBlockCount(static_cast<uint32_t>(module.kernel.blocks.size()))
    {
    }

    // 성공하면 결과, 고칠 수 있는 실패면 request를 채운 결과(ok=false), 고칠 수 없으면 request 없음.
    StructureResult run(RewriteRequest &request);

private:
    BlockStructure &structureOf(uint32_t block);
    uint32_t forwarder(uint32_t target, const std::vector<uint32_t> &from);
    uint32_t splitHeader(uint32_t header);
    void structureLoops();
    void structureSelections();
    void structureSwitch(uint32_t header);
    uint32_t innermostLoop(uint32_t block);
    uint32_t selectionMerge(uint32_t header, uint32_t loop);
    uint32_t mergeWithinIteration(uint32_t header, uint32_t loop);
    bool reentersSelection(const Analysis &a, uint32_t header, uint32_t merge) const;
    // 흐름 분석은 흐름이 바뀔 때만 다시 한다(인라인한 큰 셰이더에서 분기 블록마다 다시 하면 너무 느림, WI-17.001).
    const Analysis &current();
    const std::set<uint32_t> &bodyOf(uint32_t header);
    void invalidate()
    {
        mStale = true;
        mBodies.clear();
    }
    void checkSelectionExits(const Analysis &a, uint32_t header, uint32_t merge, uint32_t loop) const;
    [[noreturn]] void requestDuplicate(uint32_t from, uint32_t target, const std::string &message) const;
    [[noreturn]] void requestCollectBreaks(uint32_t loop, const std::string &message) const;
    void originalSources(uint32_t block, std::vector<uint32_t> &out) const;
    uint32_t originalTarget(uint32_t block) const;

    ir::Function &mFunction;
    cfg::CfgEditor mEditor;
    const uint32_t mOriginalBlockCount;
    std::vector<BlockStructure> mStructure;
    std::set<uint32_t> mUsedAsMerge;    // 합류·continue·반복문 머리로 이미 쓰인 블록
    std::vector<uint32_t> mLoopHeaders;  // 처리한 반복문 머리(바깥 것이 먼저)
    // 구조화 중에 만든 블록이 원래 무엇을 대신하는지(재작성 요청을 원래 블록 번호로 옮기기 위해).
    std::map<uint32_t, uint32_t> mForwardTarget;                // 전달 블록 → 대상
    std::map<uint32_t, std::vector<uint32_t>> mForwardSources;  // 전달 블록 → 출발 블록들
    std::map<uint32_t, uint32_t> mSplitFrom;                    // 머리에서 나눈 몸체 블록 → 머리
    Analysis mAnalysis;
    bool mStale = true;
    std::map<uint32_t, std::set<uint32_t>> mBodies;  // 지금 분석의 반복문 몸체
};

const Analysis &Structurizer::current()
{
    if (mStale) {
        mAnalysis = cfg::analyze(mFunction);
        mStale = false;
        mBodies.clear();
    }
    return mAnalysis;
}

const std::set<uint32_t> &Structurizer::bodyOf(uint32_t header)
{
    const Analysis &a = current();
    auto found = mBodies.find(header);
    if (found == mBodies.end()) {
        found = mBodies.emplace(header, cfg::loopBody(a, header)).first;
    }
    return found->second;
}

BlockStructure &Structurizer::structureOf(uint32_t block)
{
    if (mStructure.size() < mFunction.blocks.size()) {
        mStructure.resize(mFunction.blocks.size());
    }
    return mStructure.at(block);
}

uint32_t Structurizer::forwarder(uint32_t target, const std::vector<uint32_t> &from)
{
    const uint32_t f = mEditor.forwarder(target, from);
    invalidate();
    mForwardTarget[f] = target;
    mForwardSources[f] = from;
    return f;
}

// 머리 블록을 phi만 남긴 머리와 나머지를 담은 몸체로 나눈다. 다음 블록들의 phi에서 머리를 가리키던 것은 몸체로 바꾼다.
uint32_t Structurizer::splitHeader(uint32_t header)
{
    const uint32_t body = mEditor.newBlock();
    std::vector<uint32_t> phis;
    std::vector<uint32_t> rest;
    for (uint32_t index : mFunction.blocks[header].instructions) {
        (mFunction.instructions.at(index).opcode == ir::Opcode::Phi ? phis : rest).push_back(index);
    }
    mFunction.blocks[body].instructions = rest;
    mFunction.blocks[header].instructions = phis;
    mEditor.appendBranch(header, body);
    for (uint32_t successor : cfg::successorsOf(mFunction, body)) {
        mEditor.renamePhiPredecessor(successor, header, body);
    }
    mSplitFrom[body] = header;
    invalidate();
    return body;
}

// 구조화 중에 만든 블록을 원래 블록(들)로 옮긴다. 옮길 수 없으면 빈 목록.
void Structurizer::originalSources(uint32_t block, std::vector<uint32_t> &out) const
{
    if (block < mOriginalBlockCount) {
        out.push_back(block);
        return;
    }
    const auto split = mSplitFrom.find(block);
    if (split != mSplitFrom.end()) {
        originalSources(split->second, out);
        return;
    }
    const auto forwarded = mForwardSources.find(block);
    if (forwarded != mForwardSources.end()) {
        for (uint32_t source : forwarded->second) {
            originalSources(source, out);
        }
    }
}

uint32_t Structurizer::originalTarget(uint32_t block) const
{
    while (block >= mOriginalBlockCount) {
        const auto found = mForwardTarget.find(block);
        if (found == mForwardTarget.end()) {
            return kNone;
        }
        block = found->second;
    }
    return block;
}

void Structurizer::requestDuplicate(uint32_t from, uint32_t target, const std::string &message) const
{
    RewriteRequest request;
    request.kind = RewriteRequest::Kind::Duplicate;
    originalSources(from, request.sources);
    request.target = originalTarget(target);
    if (request.sources.empty() || request.target == kNone) {
        request.kind = RewriteRequest::Kind::None;
    }
    throw RewriteNeeded{message, request};
}

void Structurizer::requestCollectBreaks(uint32_t loop, const std::string &message) const
{
    RewriteRequest request;
    request.kind = loop < mOriginalBlockCount ? RewriteRequest::Kind::CollectBreaks : RewriteRequest::Kind::None;
    request.loop = loop;
    throw RewriteNeeded{message, request};
}

void Structurizer::structureLoops()
{
    const std::vector<uint32_t> headers = cfg::loopHeaders(current());
    for (uint32_t header : headers) {
        const Analysis *analysis = &current();
        std::set<uint32_t> body = cfg::loopBody(*analysis, header);
        std::vector<uint32_t> latches;
        for (uint32_t p : analysis->predecessors[header]) {
            if (body.count(p) != 0) {
                latches.push_back(p);
            }
        }
        uint32_t latch = latches.front();
        if (latches.size() > 1) {
            latch = forwarder(header, latches);
            analysis = &current();
            body = cfg::loopBody(*analysis, header);
        }
        const Analysis &a = *analysis;
        // 출구: 반복문 안에서 밖으로 가는 간선의 대상. 정규화(cfg::normalize)가 하나로 모았다.
        std::set<uint32_t> exitTargets;
        std::vector<uint32_t> exiting;
        for (uint32_t b : body) {
            for (uint32_t s : a.successors[b]) {
                if (body.count(s) == 0) {
                    exitTargets.insert(s);
                    if (std::find(exiting.begin(), exiting.end(), b) == exiting.end()) {
                        exiting.push_back(b);
                    }
                }
            }
        }
        if (exitTargets.size() != 1) {
            cfg::fail("loop with " + std::to_string(exitTargets.size()) + " exit targets");
        }
        const uint32_t merge = forwarder(*exitTargets.begin(), exiting);
        const uint32_t bodyStart = splitHeader(header);
        if (latch == header) {
            latch = bodyStart;  // 블록 하나짜리 반복문: 뒤 간선이 이제 몸체에서 나간다
        }
        structureOf(header) = {MergeKind::Loop, merge, latch};
        mUsedAsMerge.insert(merge);
        mUsedAsMerge.insert(latch);
        mUsedAsMerge.insert(header);
        mLoopHeaders.push_back(header);
    }
}

uint32_t Structurizer::innermostLoop(uint32_t block)
{
    uint32_t best = kNone;
    for (uint32_t header : mLoopHeaders) {
        if (bodyOf(header).count(block) != 0 && (best == kNone || current().dominates(best, header))) {
            best = header;
        }
    }
    return best;
}

// 구문(머리가 지배하고 합류 블록은 지배하지 않는 블록들) 안에서 나가는 간선은 합류 블록, 또는 둘러싼 반복문의
// 합류·continue·머리 블록으로만 가야 한다(SPIR-V §2.11). 다른 구문 가운데로 들어가는 간선(짧은 회로 `a || b` 등)은
// 그 대상이 지배하는 블록을 복제해 고친다(cfg::duplicateRegion).
void Structurizer::checkSelectionExits(const Analysis &a, uint32_t header, uint32_t merge, uint32_t loop) const
{
    for (uint32_t x : a.dominated(header)) {
        if (x == merge || a.dominates(merge, x)) {
            continue;
        }
        for (uint32_t s : a.successors[x]) {
            const bool allowed = s == merge || a.dominates(header, s) ||
                                 (loop != kNone && (s == loop || s == mStructure[loop].mergeBlock || s == mStructure[loop].continueBlock));
            if (!allowed) {
                requestDuplicate(x, s, "selection with a branch into another construct (unstructured control flow)");
            }
        }
    }
}

// 합류 블록에서 나간 흐름이 이번 선택 구문의 다른 블록으로 다시 들어가는지. `if (a) { if (b) break; } 나머지`에서 b를 보는 블록은
// 다음 반복까지 치면 모든 길이 지나므로 직후 후지배자가 되지만, 나머지로 이어지므로 합류 블록이 아니다(WI-29.010b, MPSImage traceEdges_lines).
bool Structurizer::reentersSelection(const Analysis &a, uint32_t header, uint32_t merge) const
{
    if (!a.dominates(header, merge)) {
        return false;
    }
    for (uint32_t x : a.dominated(merge)) {
        for (uint32_t s : a.successors[x]) {
            if (s != header && a.dominates(header, s) && !a.dominates(merge, s)) {
                return true;
            }
        }
    }
    return false;
}

// 반복 한 번 안에서 두 갈래가 만나는 블록: 반복문 머리로 돌아가는 간선과 밖으로 나가는 간선(break)을 빼고, continue 블록까지 가는
// 모든 길이 지나는 첫 블록이다.
uint32_t Structurizer::mergeWithinIteration(uint32_t header, uint32_t loop)
{
    const Analysis &a = current();
    const std::set<uint32_t> &body = bodyOf(loop);
    const uint32_t last = mStructure.at(loop).continueBlock;
    std::map<uint32_t, std::set<uint32_t>> after;  // 블록 → continue 블록까지 꼭 지나는 블록(자신 포함)
    after[last] = {last};
    // rpo의 거꾸로 순서면 안쪽 반복문을 빼고 한 번에 끝난다. 안쪽 반복문 때문에 값이 줄지 않을 때까지 되풀이한다.
    for (bool changed = true; changed;) {
        changed = false;
        for (auto it = a.rpo.rbegin(); it != a.rpo.rend(); ++it) {
            const uint32_t b = *it;
            if (b == last || body.count(b) == 0) {
                continue;
            }
            std::set<uint32_t> common;
            bool any = false;
            for (uint32_t s : a.successors[b]) {
                const auto found = after.find(s);
                if (s == loop || found == after.end()) {
                    continue;
                }
                if (!any) {
                    common = found->second;
                    any = true;
                } else {
                    std::set<uint32_t> both;
                    std::set_intersection(common.begin(), common.end(), found->second.begin(), found->second.end(),
                                          std::inserter(both, both.begin()));
                    common = both;
                }
            }
            if (any) {
                common.insert(b);
                if (after[b] != common) {
                    after[b] = common;
                    changed = true;
                }
            }
        }
    }
    // 후보 가운데 header에서 가장 가까운 것은 자기 뒤로 지나는 블록이 가장 많은 것이다.
    uint32_t merge = kNone;
    for (uint32_t candidate : after[header]) {
        if (candidate != header && (merge == kNone || after[candidate].size() > after[merge].size())) {
            merge = candidate;
        }
    }
    if (merge == kNone) {
        cfg::fail("selection whose branches do not meet again within a loop iteration");
    }
    return merge;
}

// 조건문·switch 머리의 합류 블록: 직후 후지배자. 반복문 밖으로 나가면 break를 모으도록 요청한다. 이미 다른 구문이 쓰거나
// 머리가 지배하지 않는 블록이면 전달 블록을 끼워 넣는다.
uint32_t Structurizer::selectionMerge(uint32_t header, uint32_t loop)
{
    const Analysis &a = current();
    uint32_t merge = a.ipdom[header];
    if (merge == kNone) {
        cfg::fail("selection whose branches do not meet again (unreachable code on every branch)");
    }
    if (loop != kNone && bodyOf(loop).count(merge) == 0) {
        requestCollectBreaks(loop, "selection inside a loop that leaves the loop");
    }
    if (loop != kNone && reentersSelection(a, header, merge)) {
        merge = mergeWithinIteration(header, loop);
    }
    if (mUsedAsMerge.count(merge) != 0 || !a.dominates(header, merge)) {
        std::vector<uint32_t> from;
        for (uint32_t p : a.predecessors[merge]) {
            if (a.dominates(header, p)) {
                from.push_back(p);
            }
        }
        merge = forwarder(merge, from);
    }
    return merge;
}

// switch(WI-16.002): 경우 대상마다 구문을 이루고, 합류는 조건문과 같다. 반복문의 머리·합류·continue로 바로 가는 경우는
// 전달 블록을 두어 경우 구문 안에서 break·continue 하게 한다(OpSwitch의 대상은 합류 블록이거나 구문 안이어야 함).
// 한 경우 구문이 다른 경우 대상으로 들어가는 흐름(fallthrough)은 복제로 고친다.
void Structurizer::structureSwitch(uint32_t header)
{
    std::vector<uint32_t> targets = cfg::successorsOf(mFunction, header);
    ir::Instruction &term = mEditor.terminator(header);
    if (targets.size() == 1) {
        term.opcode = ir::Opcode::Br;
        term.opcodeName = "br";
        term.operands.clear();
        term.blocks = {targets[0]};
        invalidate();
        return;
    }
    const uint32_t loop = innermostLoop(header);
    if (loop != kNone) {
        const BlockStructure &l = mStructure[loop];
        bool changed = false;
        for (uint32_t t : targets) {
            if (t == loop || t == l.mergeBlock || t == l.continueBlock) {
                forwarder(t, {header});
                changed = true;
            }
        }
        if (changed) {
            targets = cfg::successorsOf(mFunction, header);
        }
    }
    const uint32_t merge = selectionMerge(header, loop);
    const Analysis &a = current();
    targets = cfg::successorsOf(mFunction, header);
    for (uint32_t t : targets) {
        if (t == merge) {
            continue;
        }
        if (!a.dominates(header, t)) {
            requestDuplicate(header, t, "switch case entered from outside the switch");
        }
        for (uint32_t x : a.dominated(t)) {
            if (x == merge || a.dominates(merge, x)) {
                continue;
            }
            for (uint32_t s : a.successors[x]) {
                if (s != t && s != merge && std::find(targets.begin(), targets.end(), s) != targets.end()) {
                    requestDuplicate(x, s, "switch case falling through into another case");
                }
            }
        }
    }
    checkSelectionExits(a, header, merge, loop);
    structureOf(header) = {MergeKind::Selection, merge, 0};
    mUsedAsMerge.insert(merge);
}

void Structurizer::structureSelections()
{
    const std::vector<uint32_t> order = current().rpo;
    for (uint32_t b : order) {
        ir::Instruction &term = mEditor.terminator(b);
        if (term.opcode == ir::Opcode::Switch) {
            structureSwitch(b);
            continue;
        }
        if (term.opcode != ir::Opcode::Br || term.blocks.size() != 2) {
            continue;
        }
        if (term.blocks[0] == term.blocks[1]) {
            term.blocks.pop_back();  // 두 갈래가 같으면 무조건 분기
            term.operands.clear();
            invalidate();
            continue;
        }
        const uint32_t loop = innermostLoop(b);
        if (loop != kNone) {
            const BlockStructure &l = mStructure[loop];
            const bool toHeader = term.blocks[0] == loop || term.blocks[1] == loop;
            const bool toMerge = term.blocks[0] == l.mergeBlock || term.blocks[1] == l.mergeBlock;
            if (b == l.continueBlock) {
                if (toHeader && toMerge) {
                    continue;  // continue 블록: 머리로 돌아가거나 합류 블록으로 나간다
                }
                cfg::fail("loop continue block with an unexpected conditional branch");
            }
            if (toHeader) {
                cfg::fail("branch back to the loop header from outside the continue block");
            }
            if (toMerge) {
                // break: 한쪽은 반복문 합류 블록, 다른 쪽은 반복문 안. SPIR-V는 이런 조건 분기에 OpSelectionMerge를
                // 요구하지 않는다(§2.11 break 블록). 다른 쪽까지 밖이면 구조화할 수 없다.
                const uint32_t other = term.blocks[0] == l.mergeBlock ? term.blocks[1] : term.blocks[0];
                if (bodyOf(loop).count(other) == 0) {
                    cfg::fail("branch that leaves the loop on both sides");
                }
                continue;
            }
            // continue 블록으로 가는 갈래는 일반 분기로 다룬다. 합류 블록이 continue 블록이면 전달 블록을 둔다.
        }
        const uint32_t merge = selectionMerge(b, loop);
        checkSelectionExits(current(), b, merge, loop);
        structureOf(b) = {MergeKind::Selection, merge, 0};
        mUsedAsMerge.insert(merge);
    }
}

StructureResult Structurizer::run(RewriteRequest &request)
{
    mStructure.assign(mFunction.blocks.size(), {});
    StructureResult result;
    try {
        structureLoops();
        structureSelections();
        result.order = current().rpo;
    } catch (const RewriteNeeded &needed) {
        result.error = needed.message;
        request = needed.request;
        return result;
    } catch (const CfgError &error) {
        result.error = error.message;
        return result;
    } catch (const std::out_of_range &) {
        result.error = "malformed control flow (index out of range)";
        return result;
    }
    structureOf(static_cast<uint32_t>(mFunction.blocks.size() - 1));
    result.blocks = mStructure;
    result.ok = true;
    return result;
}

// 요청한 재작성을 하고 다시 정규화한다(복제한 꼬리에 반복문이 있으면 그 출구도 모음). 고칠 수 없으면 CfgError.
void applyRewrite(ir::Module &module, const RewriteRequest &request, std::set<uint32_t> &collectedLoops)
{
    if (request.kind == RewriteRequest::Kind::Duplicate) {
        cfg::resolveSharedTarget(module, request.sources, request.target);
    } else {
        if (!collectedLoops.insert(request.loop).second) {
            cfg::fail("loop whose breaks were already collected");
        }
        cfg::collectBreaks(module, request.loop);
    }
    cfg::normalize(module);
}

}  // namespace

StructureResult structurize(ir::Module &module)
{
    StructureResult failed;
    try {
        cfg::normalize(module);
    } catch (const CfgError &error) {
        failed.error = error.message;
        return failed;
    } catch (const std::out_of_range &) {
        failed.error = "malformed control flow (index out of range)";
        return failed;
    }
    const size_t budget = module.kernel.instructions.size() * kGrowthFactor + kGrowthSlack;
    std::set<uint32_t> collectedLoops;
    for (int attempt = 0;; ++attempt) {
        const ir::Function saved = module.kernel;
        RewriteRequest request;
        StructureResult result = Structurizer(module).run(request);
        if (result.ok || request.kind == RewriteRequest::Kind::None) {
            return result;
        }
        if (attempt >= kMaxRewrites) {
            result.error += " (gave up after " + std::to_string(kMaxRewrites) + " rewrites)";
            return result;
        }
        module.kernel = saved;
        try {
            applyRewrite(module, request, collectedLoops);
        } catch (const CfgError &error) {
            result.error += " (" + error.message + ")";
            return result;
        } catch (const std::out_of_range &) {
            result.error += " (malformed control flow while rewriting)";
            return result;
        }
        if (module.kernel.instructions.size() > budget) {
            result.error += " (restructuring would grow the function too much)";
            return result;
        }
    }
}

}  // namespace vvair2spv::spv
