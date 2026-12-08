// 정적 빌드한 LLVM(WI-12.001b)을 링크해 AIR 파일을 읽을 수 있는지 확인한다.
// 사용: llvm-link-check <.air 파일>...   파일마다 타깃, 함수 이름(정의만), !air.kernel 수를 출력한다.
// 종료 코드: 0 = 모두 읽음, 1 = 읽지 못한 파일 있음, 2 = 사용법 오류.
#include <llvm/Bitcode/BitcodeReader.h>
#include <llvm/IR/LLVMContext.h>
#include <llvm/IR/Module.h>
#include <llvm/Support/Error.h>
#include <llvm/Support/MemoryBuffer.h>
#include <llvm/Support/raw_ostream.h>

#include <cstdio>

int main(int argc, char **argv)
{
    if (argc < 2) {
        std::fprintf(stderr, "usage: llvm-link-check <file.air>...\n");
        return 2;
    }
    int failures = 0;
    for (int i = 1; i < argc; ++i) {
        auto buffer = llvm::MemoryBuffer::getFile(argv[i]);
        if (!buffer) {
            std::printf("%s: cannot open: %s\n", argv[i], buffer.getError().message().c_str());
            ++failures;
            continue;
        }
        llvm::LLVMContext context;
        llvm::Expected<std::unique_ptr<llvm::Module>> module = llvm::parseBitcodeFile((*buffer)->getMemBufferRef(), context);
        if (!module) {
            std::printf("%s: parse failed: %s\n", argv[i], llvm::toString(module.takeError()).c_str());
            ++failures;
            continue;
        }
        const llvm::NamedMDNode *kernels = (*module)->getNamedMetadata("air.kernel");
        std::printf("%s: target=%s kernels=%u functions:", argv[i], (*module)->getTargetTriple().c_str(),
                    kernels != nullptr ? kernels->getNumOperands() : 0u);
        for (const llvm::Function &function : **module) {
            if (!function.isDeclaration()) {
                std::printf(" %s", function.getName().str().c_str());
            }
        }
        std::printf("\n");
    }
    return failures == 0 ? 0 : 1;
}
