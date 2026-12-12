// _limits 배치 확인과 채우기 (WI-11.002, METAL-ANALYSIS MA-31·32).
//
// 필드 이름·타입·순서는 _MTLDevice의 ivar 타입 인코딩(공개 Objective-C 런타임 API, NFR-020 v2.5)에서 읽고,
// 오프셋은 인코딩 순서와 C 정렬 규칙으로 계산한다. 메서드 구현(코드)은 보지 않는다.
#import "VVMetalLimits.h"

#import <objc/runtime.h>
#include <string.h>

static const char *const kBaseClassName = "_MTLDevice";
static const char *const kLimitsIvarName = "_limits";
// 관찰한 배치(필드 수, 바이트). 이 밖이면 장치를 만들지 않는다. 필드는 이름으로 찾아 쓰므로 필드 수만 다른 배치도 같은 표로 채운다.
// 14·15·26은 65개(MA-31·114), 13(22H730)은 마지막 maxAccelerationStructureLevels가 없는 64개이고 크기는 같다(MA-114).
typedef struct {
    unsigned fields;
    size_t size;
} KnownLayout;
static const KnownLayout kKnownLayouts[] = {{65, 264}, {64, 264}};

typedef struct {
    const char *name;
    double value;
} LimitEntry;

// 선형·IOSurface 텍스처의 줄 길이·시작 정렬(WI-23.006, METAL-ANALYSIS MA-90·91). 번들은 이런 텍스처를 Vulkan 이미지에
// 복사로 연결하므로(MA-60, WI-20.006) 필요한 것은 Vulkan 복사 규칙뿐이다: 시작 위치와 줄 길이가 텍셀 크기의 배수(번들이
// 만들 때 검사함). 지원하는 형식의 가장 큰 텍셀(RGBA32Float, 16바이트)로 답하면 모든 형식에서 그 규칙을 만족한다.
// 예전 값 256(Feature Set Tables의 하한 수준)에서는 QuartzCore가 줄 길이가 256 배수가 아닌 IOSurface 층 내용을 텍스처로
// 만들지 않아 그 층이 빠졌다(WindowServer의 창·메뉴 막대 표면).
enum { kLinearTextureAlignmentBytes = 16 };

// 기본 한계값 표. Apple 공개 문서(Metal Feature Set Tables)의 macOS 하한 수준 값이다. compute에 쓰는 필드는
// Vulkan 장치에서 계산한 값으로 덮어쓴다(VVMetalFillLimits의 overrides, WI-11.003). 렌더·텍스처 필드는 M7 범위 밖이라
// 표 값을 그대로 둔다. 표에 없는 필드는 0이다(그 기능 없음).
static const LimitEntry kLimitTable[] = {
    {"maxColorAttachments", 8},
    {"maxVertexAttributes", 31},
    {"maxVertexBuffers", 31},
    {"maxVertexTextures", 128},
    {"maxVertexSamplers", 16},
    {"maxFragmentBuffers", 31},
    {"maxFragmentTextures", 128},
    {"maxFragmentSamplers", 16},
    {"maxComputeBuffers", 31},
    {"maxComputeTextures", 128},
    {"maxComputeSamplers", 16},
    {"maxTotalComputeThreadsPerThreadgroup", 1024},
    {"maxComputeThreadgroupMemory", 32768},
    {"maxComputeThreadgroupMemoryAlignmentBytes", 16},
    {"maxTextureWidth1D", 16384},
    {"maxTextureWidth2D", 16384},
    {"maxTextureHeight2D", 16384},
    {"maxTextureWidth3D", 2048},
    {"maxTextureHeight3D", 2048},
    {"maxTextureDepth3D", 2048},
    {"maxTextureDimensionCube", 16384},
    {"maxTextureLayers", 2048},
    {"maxTextureBufferWidth", 268435456},
    {"minConstantBufferAlignmentBytes", 256},
    {"minBufferNoCopyAlignmentBytes", 4096},
    {"linearTextureAlignmentBytes", kLinearTextureAlignmentBytes},
    {"deviceLinearTextureAlignmentBytes", kLinearTextureAlignmentBytes},
    {"deviceLinearReadOnlyTextureAlignmentBytes", kLinearTextureAlignmentBytes},
    {"iosurfaceTextureAlignmentBytes", kLinearTextureAlignmentBytes},
    {"iosurfaceReadOnlyTextureAlignmentBytes", kLinearTextureAlignmentBytes},
    {"maxFunctionConstantIndices", 65536},
    {"maxInterpolatedComponents", 124},
    {"maxViewportCount", 16},
    {"maxTessellationFactor", 64},
    {"maxLineWidth", 1},
    {"maxPointSize", 511},
    {"maxVisibilityQueryOffset", 65528},
    {"maxBufferLength", 1073741824.0},
};

typedef void (^FieldVisitor)(const char *name, size_t nameLength, char type, size_t offset);

// 인코딩 {?="이름"타입...}을 따라가며 필드마다 visitor를 부른다. 전체 크기를 돌려주고, 형식이 다르면 0.
static size_t walkLimitFields(const char *encoding, unsigned *fieldCount, FieldVisitor _Nullable visitor)
{
    if (encoding == NULL || strncmp(encoding, "{?=", 3) != 0) {
        return 0;
    }
    size_t offset = 0;
    unsigned fields = 0;
    const char *p = encoding + 3;
    while (*p == '"') {
        const char *name = p + 1;
        const char *end = strchr(name, '"');
        if (end == NULL) {
            return 0;
        }
        const char type = end[1];
        const size_t size = type == 'Q' ? 8 : (type == 'I' || type == 'f') ? 4 : 0;
        if (size == 0) {
            return 0;
        }
        offset = (offset + size - 1) / size * size;
        if (visitor != nil) {
            visitor(name, (size_t)(end - name), type, offset);
        }
        offset += size;
        fields++;
        p = end + 2;
    }
    if (strcmp(p, "}") != 0) {
        return 0;
    }
    // 구조체 전체 크기는 가장 큰 멤버(Q, 8바이트) 정렬로 올림한다.
    *fieldCount = fields;
    return (offset + 7) / 8 * 8;
}

static Ivar limitsIvar(void)
{
    Class base = objc_getClass(kBaseClassName);
    return base != Nil ? class_getInstanceVariable(base, kLimitsIvarName) : NULL;
}

BOOL VVMetalLimitsLayoutIsKnown(NSString **reason)
{
    Ivar ivar = limitsIvar();
    if (ivar == NULL) {
        if (reason != NULL) {
            *reason = @"_MTLDevice._limits 없음";
        }
        return NO;
    }
    unsigned fields = 0;
    const size_t size = walkLimitFields(ivar_getTypeEncoding(ivar), &fields, nil);
    for (size_t i = 0; i < sizeof kKnownLayouts / sizeof kKnownLayouts[0]; i++) {
        if (fields == kKnownLayouts[i].fields && size == kKnownLayouts[i].size) {
            return YES;
        }
    }
    if (reason != NULL) {
        *reason = [NSString stringWithFormat:@"_limits 배치가 다름(필드 %u개, %zu바이트, 아는 배치 65·64개, 264바이트)", fields, size];
    }
    return NO;
}

uint64_t VVMetalLimitValue(const char *name)
{
    for (size_t i = 0; i < sizeof kLimitTable / sizeof kLimitTable[0]; i++) {
        if (strcmp(kLimitTable[i].name, name) == 0) {
            return (uint64_t)kLimitTable[i].value;
        }
    }
    return 0;
}

static const LimitEntry *findLimit(const char *name, size_t length)
{
    for (size_t i = 0; i < sizeof kLimitTable / sizeof kLimitTable[0]; i++) {
        if (strlen(kLimitTable[i].name) == length && strncmp(kLimitTable[i].name, name, length) == 0) {
            return &kLimitTable[i];
        }
    }
    return NULL;
}

static const VVMetalLimitOverride *findOverride(const VVMetalLimitOverride *overrides, size_t count, const char *name,
                                               size_t length)
{
    for (size_t i = 0; i < count; i++) {
        if (strlen(overrides[i].name) == length && strncmp(overrides[i].name, name, length) == 0) {
            return &overrides[i];
        }
    }
    return NULL;
}

unsigned VVMetalFillLimits(id device, const VVMetalLimitOverride *overrides, size_t overrideCount)
{
    Ivar ivar = limitsIvar();
    if (ivar == NULL) {
        return 0;
    }
    uint8_t *base = (uint8_t *)(__bridge void *)device + ivar_getOffset(ivar);
    unsigned fields = 0;
    // 배치 확인을 통과한 뒤라 크기는 아는 값 중 하나다. 그 크기만큼만 지운다.
    const size_t size = walkLimitFields(ivar_getTypeEncoding(ivar), &fields, nil);
    if (size == 0) {
        return 0;
    }
    memset(base, 0, size);
    __block unsigned written = 0;
    walkLimitFields(ivar_getTypeEncoding(ivar), &fields, ^(const char *name, size_t nameLength, char type, size_t offset) {
        const VVMetalLimitOverride *override = findOverride(overrides, overrideCount, name, nameLength);
        const LimitEntry *limit = findLimit(name, nameLength);
        if (override == NULL && limit == NULL) {
            return;
        }
        const double chosen = override != NULL ? override->value : limit->value;
        if (type == 'f') {
            const float value = (float)chosen;
            memcpy(base + offset, &value, sizeof value);
        } else if (type == 'I') {
            const uint32_t value = (uint32_t)chosen;
            memcpy(base + offset, &value, sizeof value);
        } else {
            const uint64_t value = (uint64_t)chosen;
            memcpy(base + offset, &value, sizeof value);
        }
        written++;
    });
    return written;
}
