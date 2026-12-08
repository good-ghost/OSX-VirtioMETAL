// metallib 사전 검사 (WI-13.002b). 형식은 METAL-ANALYSIS MA-25·MA-47.
#import "VVMetalLibraryCheck.h"

#import <Metal/Metal.h>

#include <CommonCrypto/CommonDigest.h>
#include <string.h>

// 헤더(MA-47): 매직 4바이트, 버전·형식 바이트, 0x10에 FileSize(u64), 0x18부터 (오프셋, 크기) u64 쌍 네 개
// (함수 목록, 공개 메타데이터, 비공개 메타데이터, 모듈 목록). 새 파일은 0x58 뒤에 확장 필드가 더 있지만 쓰지 않는다.
static const size_t kHeaderSize = 0x58;
static const uint8_t kMagic[4] = {'M', 'T', 'L', 'B'};
static const size_t kFileTypeByte = 10;
static const uint8_t kFileTypeMask = 0x7f;
static const uint8_t kFileTypeExecute = 0;  // METALLIB_EXECUTE: 함수 해시가 모듈의 SHA-256인 형식
static const size_t kFileSizeOffset = 0x10;
static const size_t kSectionTableOffset = 0x18;
enum { kSectionFunctions, kSectionPublicMetadata, kSectionPrivateMetadata, kSectionModules, kSectionCount };
static const char *const kSectionNames[kSectionCount] = {"function list", "public metadata", "private metadata", "module list"};

// 함수 목록: u32 개수 뒤에 항목. 항목은 u32 크기(자기 포함) 뒤에 태그(4바이트 이름 + u16 길이 + 값), 'ENDT'로 끝난다.
// 헤더의 함수 목록 크기는 항목 크기의 합이다(개수 4바이트 제외).
static const size_t kCountSize = 4;
static const size_t kEntrySizeField = 4;
static const size_t kTagNameSize = 4;
static const size_t kTagLengthSize = 2;
// metal-readobj가 이름을 붙이는 함수 종류는 0~8이다(VERTEX 0 … OBJECT 8). 그 밖의 값에서 Metal이 assert로 끝난다(MA-45).
static const uint8_t kMaxFunctionType = 8;
static const size_t kHashSize = CC_SHA256_DIGEST_LENGTH;
static const size_t kModuleSizeTagLength = 8;
static const size_t kOffsetsTagLength = 24;  // 공개 메타데이터, 비공개 메타데이터, 모듈 오프셋(u64 세 개)

// 모듈: LLVM 비트코드 래퍼(u32 매직 0x0B17C0DE, 버전 0, 비트코드 오프셋, 비트코드 크기, CPU 종류) 뒤에 비트코드('BC' C0DE).
static const uint32_t kWrapperMagic = 0x0B17C0DE;
static const size_t kWrapperHeaderSize = 20;
static const uint8_t kBitcodeMagic[4] = {'B', 'C', 0xC0, 0xDE};

typedef struct {
    const uint8_t *name;
    size_t nameLength;
    const uint8_t *type;
    size_t typeLength;
    const uint8_t *hash;
    size_t hashLength;
    const uint8_t *moduleSize;
    size_t moduleSizeLength;
    const uint8_t *offsets;
    size_t offsetsLength;
} EntryTags;

// [offset, offset + size)가 [0, limit) 안인지. 더하기 넘침 없이 비교한다.
static BOOL within(uint64_t offset, uint64_t size, uint64_t limit)
{
    return offset <= limit && size <= limit - offset;
}

static uint16_t read16(const uint8_t *p)
{
    uint16_t value;
    memcpy(&value, p, sizeof value);
    return value;
}

static uint32_t read32(const uint8_t *p)
{
    uint32_t value;
    memcpy(&value, p, sizeof value);
    return value;
}

static uint64_t read64(const uint8_t *p)
{
    uint64_t value;
    memcpy(&value, p, sizeof value);
    return value;
}

static void keepFirst(const uint8_t **value, size_t *valueLength, const uint8_t *data, size_t length)
{
    if (*value == NULL) {
        *value = data;
        *valueLength = length;
    }
}

// 항목의 태그를 [p, end)에서 읽는다. 모르는 태그는 건너뛴다(새 도구가 태그를 더할 수 있음). 같은 태그는 처음 것을 쓴다.
static NSString *readTags(const uint8_t *p, const uint8_t *end, EntryTags *tags)
{
    memset(tags, 0, sizeof *tags);
    for (;;) {
        if ((size_t)(end - p) < kTagNameSize) {
            return @"tag past entry";
        }
        const uint8_t *name = p;
        p += kTagNameSize;
        if (memcmp(name, "ENDT", kTagNameSize) == 0) {
            return nil;
        }
        if ((size_t)(end - p) < kTagLengthSize) {
            return @"tag length past entry";
        }
        const size_t length = read16(p);
        p += kTagLengthSize;
        if ((size_t)(end - p) < length) {
            return @"tag value past entry";
        }
        if (memcmp(name, "NAME", kTagNameSize) == 0) {
            keepFirst(&tags->name, &tags->nameLength, p, length);
        } else if (memcmp(name, "TYPE", kTagNameSize) == 0) {
            keepFirst(&tags->type, &tags->typeLength, p, length);
        } else if (memcmp(name, "HASH", kTagNameSize) == 0) {
            keepFirst(&tags->hash, &tags->hashLength, p, length);
        } else if (memcmp(name, "MDSZ", kTagNameSize) == 0) {
            keepFirst(&tags->moduleSize, &tags->moduleSizeLength, p, length);
        } else if (memcmp(name, "OFFT", kTagNameSize) == 0) {
            keepFirst(&tags->offsets, &tags->offsetsLength, p, length);
        }
        p += length;
    }
}

static NSString *checkModule(const uint8_t *module, uint64_t size, const EntryTags *tags, BOOL checkHash)
{
    if (size < kWrapperHeaderSize) {
        return @"module smaller than the bitcode wrapper";
    }
    const uint32_t magic = read32(module);
    const uint32_t version = read32(module + 4);
    const uint32_t bitcodeOffset = read32(module + 8);
    const uint32_t bitcodeSize = read32(module + 12);
    if (magic != kWrapperMagic || version != 0) {
        return @"module is not a bitcode wrapper";
    }
    if (bitcodeOffset < kWrapperHeaderSize || bitcodeSize < sizeof kBitcodeMagic || !within(bitcodeOffset, bitcodeSize, size) ||
        memcmp(module + bitcodeOffset, kBitcodeMagic, sizeof kBitcodeMagic) != 0) {
        return @"bitcode outside the module or without its magic";
    }
    if (checkHash) {
        if (size > UINT32_MAX) {
            return @"module too large";
        }
        uint8_t digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(module, (CC_LONG)size, digest);
        if (memcmp(digest, tags->hash, kHashSize) != 0) {
            return @"hash does not match the module";
        }
    }
    return nil;
}

static NSString *checkEntry(const uint8_t *bytes, const uint8_t *entry, size_t entrySize, uint64_t sections[kSectionCount][2],
                            BOOL checkHash)
{
    EntryTags tags;
    NSString *failure = readTags(entry + kEntrySizeField, entry + entrySize, &tags);
    if (failure != nil) {
        return failure;
    }
    if (tags.name == NULL || tags.nameLength < 2 || tags.name[tags.nameLength - 1] != 0 ||
        memchr(tags.name, 0, tags.nameLength - 1) != NULL) {
        return @"name missing or not terminated";
    }
    if (tags.type == NULL || tags.typeLength != 1 || tags.type[0] > kMaxFunctionType) {
        return @"function type missing or unknown";
    }
    if (tags.hash == NULL || tags.hashLength != kHashSize || tags.moduleSize == NULL ||
        tags.moduleSizeLength != kModuleSizeTagLength || tags.offsets == NULL || tags.offsetsLength != kOffsetsTagLength) {
        return @"hash, module size or offsets missing";
    }
    // 메타데이터 항목의 안쪽 형식은 파일마다 달라(MA-47) 오프셋이 구역 안인지만 본다.
    if (read64(tags.offsets) > sections[kSectionPublicMetadata][1] || read64(tags.offsets + 8) > sections[kSectionPrivateMetadata][1]) {
        return @"metadata offset outside its section";
    }
    const uint64_t moduleOffset = read64(tags.offsets + 16);
    const uint64_t moduleSize = read64(tags.moduleSize);
    if (!within(moduleOffset, moduleSize, sections[kSectionModules][1])) {
        return @"module outside the module list";
    }
    return checkModule(bytes + sections[kSectionModules][0] + moduleOffset, moduleSize, &tags, checkHash);
}

NSString *VVMetalLibraryRejectionReason(const uint8_t *bytes, size_t length)
{
    if (length < sizeof kMagic || memcmp(bytes, kMagic, sizeof kMagic) != 0) {
        return nil;
    }
    if (length < kHeaderSize) {
        return @"header truncated";
    }
    if (read64(bytes + kFileSizeOffset) != length) {
        return [NSString stringWithFormat:@"file size %llu in the header, %zu given", read64(bytes + kFileSizeOffset), length];
    }
    uint64_t sections[kSectionCount][2];
    for (int s = 0; s < kSectionCount; s++) {
        sections[s][0] = read64(bytes + kSectionTableOffset + 16 * s);
        sections[s][1] = read64(bytes + kSectionTableOffset + 16 * s + 8);
        const uint64_t extra = s == kSectionFunctions ? kCountSize : 0;
        if (sections[s][0] < kHeaderSize || sections[s][1] > UINT64_MAX - extra ||
            !within(sections[s][0], sections[s][1] + extra, length)) {
            return [NSString stringWithFormat:@"%s outside the file", kSectionNames[s]];
        }
    }
    const BOOL checkHash = (bytes[kFileTypeByte] & kFileTypeMask) == kFileTypeExecute;
    const uint8_t *list = bytes + sections[kSectionFunctions][0];
    const uint32_t count = read32(list);
    size_t at = kCountSize;
    const size_t listEnd = kCountSize + sections[kSectionFunctions][1];
    for (uint32_t i = 0; i < count; i++) {
        if (!within(at, kEntrySizeField, listEnd)) {
            return [NSString stringWithFormat:@"function %u outside the function list", i];
        }
        const uint32_t entrySize = read32(list + at);
        if (entrySize < kEntrySizeField + kTagNameSize || !within(at, entrySize, listEnd)) {
            return [NSString stringWithFormat:@"function %u size %u", i, entrySize];
        }
        NSString *failure = checkEntry(bytes, list + at, entrySize, sections, checkHash);
        if (failure != nil) {
            return [NSString stringWithFormat:@"function %u: %@", i, failure];
        }
        at += entrySize;
    }
    return nil;
}

NSError *VVMetalInvalidLibraryError(NSString *reason)
{
    NSString *message = [@"Invalid library file: " stringByAppendingString:reason];
    return [NSError errorWithDomain:MTLLibraryErrorDomain code:MTLLibraryErrorUnsupported userInfo:@{NSLocalizedDescriptionKey : message}];
}
