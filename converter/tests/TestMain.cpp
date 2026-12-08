// 변환기 단위 시험 실행기 (P12, WI-12.001).
// 사용: vvair2spv-tests <SPIR-V 출력 폴더> <fixtures 폴더>
// 종료 코드: 0 = 모두 통과, 1 = 실패 있음, 2 = 사용법 오류·출력 실패.
#include "Test.hpp"

#include <cstdio>
#include <fstream>
#include <iterator>
#include <string>
#include <vector>

namespace vvair2spv::test {

namespace {

struct Entry {
    const char *name;
    TestFunction function;
};

std::vector<Entry> &registry()
{
    static std::vector<Entry> entries;
    return entries;
}

int gFailures = 0;
int gWriteErrors = 0;
std::string gOutputDirectory;
std::string gFixtureDirectory;

}  // namespace

Registration::Registration(const char *name, TestFunction function)
{
    registry().push_back({name, function});
}

void fail(const char *file, int line, const std::string &message)
{
    ++gFailures;
    std::printf("  FAIL %s:%d %s\n", file, line, message.c_str());
}

void writeSpirv(const std::string &name, const std::vector<uint32_t> &words)
{
    const std::string path = gOutputDirectory + "/" + name + ".spv";
    std::ofstream out(path, std::ios::binary);
    out.write(reinterpret_cast<const char *>(words.data()), static_cast<std::streamsize>(words.size() * sizeof(uint32_t)));
    if (!out) {
        ++gWriteErrors;
        std::printf("  cannot write %s\n", path.c_str());
    }
}

std::vector<uint8_t> readFixture(const std::string &name)
{
    const std::string path = gFixtureDirectory + "/" + name;
    std::ifstream in(path, std::ios::binary);
    if (!in) {
        fail(__FILE__, __LINE__, "missing fixture " + path);
        return {};
    }
    return std::vector<uint8_t>(std::istreambuf_iterator<char>(in), std::istreambuf_iterator<char>());
}

const std::vector<std::string> &functionBitcodeFixtures()
{
    static const std::vector<std::string> names = [] {
        std::vector<std::string> list;
        for (const char *kernel : {"add_arrays", "matmul", "prefix_sum", "reduce_sum"}) {
            for (const char *path : {"source", "metallib"}) {
                list.push_back(std::string(kernel) + "." + path + ".bc");
            }
        }
        return list;
    }();
    return names;
}

}  // namespace vvair2spv::test

int main(int argc, char **argv)
{
    using namespace vvair2spv::test;
    if (argc != 3) {
        std::fprintf(stderr, "usage: vvair2spv-tests <spirv output directory> <fixtures directory>\n");
        return 2;
    }
    gOutputDirectory = argv[1];
    gFixtureDirectory = argv[2];
    int failedTests = 0;
    for (const Entry &entry : registry()) {
        const int before = gFailures;
        entry.function();
        const bool passed = gFailures == before;
        failedTests += passed ? 0 : 1;
        std::printf("%s %s\n", passed ? "PASS" : "FAIL", entry.name);
    }
    std::printf("%zu tests, %d failed\n", registry().size(), failedTests);
    if (gWriteErrors > 0) {
        return 2;
    }
    return failedTests == 0 ? 0 : 1;
}
