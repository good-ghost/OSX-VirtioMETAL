// AIR 비트코드 래퍼 검증 (P12, WI-12.002).
#include "air/BitcodeWrapper.hpp"

namespace vvair2spv::air {

namespace {

constexpr uint32_t kWrapperMagic = 0x0B17C0DE;
constexpr uint32_t kWrapperVersion = 0;
constexpr size_t kWrapperHeaderBytes = 5 * sizeof(uint32_t);
// 비트코드 매직 'B' 'C' 0xC0 0xDE (바이트 순서 그대로)
constexpr uint8_t kBitcodeMagic[4] = {0x42, 0x43, 0xC0, 0xDE};
// 비트코드는 32비트 워드 단위다(LLVM 비트스트림). 크기가 4의 배수가 아니면 잘린 것이다.
constexpr size_t kBitcodeAlignment = 4;
// 한 함수의 비트코드가 이보다 크면 비정상으로 본다(기준 커널은 4 KiB 안팎). 무작위 입력에서 큰 할당을 막는다.
constexpr size_t kMaxBitcodeBytes = 64u * 1024 * 1024;

uint32_t readLittleEndian32(const uint8_t *p)
{
    return static_cast<uint32_t>(p[0]) | (static_cast<uint32_t>(p[1]) << 8) | (static_cast<uint32_t>(p[2]) << 16) |
           (static_cast<uint32_t>(p[3]) << 24);
}

bool hasBitcodeMagic(const uint8_t *p, size_t size)
{
    return size >= sizeof kBitcodeMagic && p[0] == kBitcodeMagic[0] && p[1] == kBitcodeMagic[1] &&
           p[2] == kBitcodeMagic[2] && p[3] == kBitcodeMagic[3];
}

WrapperResult failure(const std::string &message)
{
    WrapperResult result;
    result.error = message;
    return result;
}

WrapperResult checkedBitcode(const uint8_t *data, size_t size)
{
    if (size % kBitcodeAlignment != 0) {
        return failure("bitcode size " + std::to_string(size) + " is not a multiple of 4");
    }
    if (size > kMaxBitcodeBytes) {
        return failure("bitcode size " + std::to_string(size) + " exceeds the limit");
    }
    if (!hasBitcodeMagic(data, size)) {
        return failure("bitcode does not start with 'BC' 0xC0DE");
    }
    WrapperResult result;
    result.ok = true;
    result.bitcode = {data, size};
    return result;
}

}  // namespace

WrapperResult extractBitcode(const uint8_t *data, size_t size)
{
    if (data == nullptr || size == 0) {
        return failure("empty input");
    }
    if (hasBitcodeMagic(data, size)) {
        return checkedBitcode(data, size);
    }
    if (size < kWrapperHeaderBytes) {
        return failure("input of " + std::to_string(size) + " bytes is shorter than the wrapper header");
    }
    if (readLittleEndian32(data) != kWrapperMagic) {
        return failure("not an AIR bitcode wrapper (bad magic)");
    }
    const uint32_t version = readLittleEndian32(data + 4);
    if (version != kWrapperVersion) {
        return failure("unsupported bitcode wrapper version " + std::to_string(version));
    }
    const size_t offset = readLittleEndian32(data + 8);
    const size_t length = readLittleEndian32(data + 12);
    // 오프셋은 헤더 뒤여야 하고, [offset, offset + length)가 입력 안에 있어야 한다. 덧셈 없이 비교해 넘침을 피한다.
    if (offset < kWrapperHeaderBytes || offset > size) {
        return failure("bitcode offset " + std::to_string(offset) + " is outside the input of " + std::to_string(size) +
                       " bytes");
    }
    if (length > size - offset) {
        return failure("bitcode of " + std::to_string(length) + " bytes at offset " + std::to_string(offset) +
                       " runs past the input of " + std::to_string(size) + " bytes");
    }
    if (length == 0) {
        return failure("bitcode length is zero");
    }
    return checkedBitcode(data + offset, length);
}

}  // namespace vvair2spv::air
