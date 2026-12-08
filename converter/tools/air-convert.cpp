// 변환 실패 진단으로 모은 AIR 비트코드(WI-16.001, bundle/src/VVMetalFailureDump.h)를 변환기에 다시 넣어 결과를 본다.
// 번들과 같은 진입점(vvair2spv_convert_function, 조각 입력 연결 없음)을 쓴다. 성공하면 <출력 폴더>/<파일 이름>.spv를 쓴다.
//
// 함수 이름은 파일 옆의 설명(<이름>.txt의 "function " 줄)에서 읽고, 없으면 파일 이름에서 정한다:
//   진단 파일 이름 <pid>-<번호>-<해시>-<함수>.bc → <함수>, 그 밖에는 첫 '.' 앞까지.
// 진단 파일 이름의 함수 부분은 영숫자·밑줄 밖의 글자를 '_'로 바꾼 것이라 원래 이름과 다를 수 있다(설명 파일이 우선).
//
// 사용: air-convert <출력 폴더> <file.bc>...
// 출력: 파일마다 "<상태> <함수> <이유>", 끝에 이유별 개수. 종료 코드: 0 = 모두 실행(변환 성공 여부와 무관), 2 = 사용법·입력 오류.
#include "vvair2spv/vvair2spv.h"

#include <cstdio>
#include <fstream>
#include <iterator>
#include <map>
#include <string>
#include <vector>

namespace {

std::string baseName(const std::string &path)
{
    const size_t slash = path.rfind('/');
    return slash == std::string::npos ? path : path.substr(slash + 1);
}

// <이름>.bc 옆의 <이름>.txt에서 "function " 줄을 찾는다.
std::string functionFromSummary(const std::string &path)
{
    const size_t dot = path.rfind('.');
    if (dot == std::string::npos) {
        return {};
    }
    std::ifstream summary(path.substr(0, dot) + ".txt");
    static const std::string kPrefix = "function ";
    std::string line;
    while (std::getline(summary, line)) {
        if (line.compare(0, kPrefix.size(), kPrefix) == 0) {
            return line.substr(kPrefix.size());
        }
    }
    return {};
}

std::string functionFromFileName(const std::string &path)
{
    std::string name = baseName(path);
    name = name.substr(0, name.find('.'));
    // 진단 파일 이름: 앞의 세 칸(pid, 번호, 해시)을 '-'로 나눈다.
    size_t position = 0;
    int dashes = 0;
    while (dashes < 3 && (position = name.find('-', position)) != std::string::npos) {
        position++;
        dashes++;
    }
    return dashes == 3 ? name.substr(position) : name;
}

}  // namespace

int main(int argc, char **argv)
{
    if (argc < 3) {
        std::fprintf(stderr, "usage: air-convert <output dir> <file.bc>...\n");
        return 2;
    }
    const std::string outDir = argv[1];
    std::map<std::string, int> reasons;
    int converted = 0;
    for (int i = 2; i < argc; ++i) {
        const std::string path = argv[i];
        std::ifstream in(path, std::ios::binary);
        if (!in) {
            std::fprintf(stderr, "air-convert: cannot read %s\n", path.c_str());
            return 2;
        }
        const std::vector<char> bytes((std::istreambuf_iterator<char>(in)), std::istreambuf_iterator<char>());
        std::string function = functionFromSummary(path);
        if (function.empty()) {
            function = functionFromFileName(path);
        }
        vvair2spv_result result;
        const vvair2spv_status status = vvair2spv_convert_function(bytes.data(), bytes.size(), function.c_str(), nullptr, &result);
        const std::string reason = status == VVAIR2SPV_OK ? "OK" : (result.error != nullptr ? result.error : "no reason");
        if (status == VVAIR2SPV_OK) {
            ++converted;
            std::ofstream spv(outDir + "/" + baseName(path) + ".spv", std::ios::binary);
            spv.write(reinterpret_cast<const char *>(result.words), static_cast<std::streamsize>(result.word_count * sizeof(uint32_t)));
            if (!spv) {
                std::fprintf(stderr, "air-convert: cannot write SPIR-V for %s\n", path.c_str());
                vvair2spv_result_free(&result);
                return 2;
            }
        }
        reasons[reason]++;
        std::printf("%d %s %s\n", static_cast<int>(status), function.c_str(), reason.c_str());
        vvair2spv_result_free(&result);
    }
    std::printf("converted %d of %d\n", converted, argc - 2);
    for (const auto &entry : reasons) {
        std::printf("%5d  %s\n", entry.second, entry.first.c_str());
    }
    return 0;
}
