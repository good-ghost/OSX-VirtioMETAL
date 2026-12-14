// 허용 프로세스 판단 (WI-11.002, REQ-094, NFR-022).
#include <unistd.h>
#import "VVMetalPolicy.h"

#import "VVMetalAllowList.h"
#import "VVMetalBuilds.h"
#import "VVMetalLimits.h"

#include <fcntl.h>
#include <libgen.h>

#include <IOKit/IOKitLib.h>
#include <limits.h>
#include <mach-o/dyld.h>
#import <objc/runtime.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>

static const char *const kLogSubsystem = "local.virtiovga.VirtioMetal";
static const char *const kLogCategory = "device";
// Q-19, REQ-094: 이 값이 1인 프로세스만 장치를 만든다.
static const char *const kEnableEnvironmentName = "VVMETAL_ENABLE";
// 관찰 기록을 켜는 환경 변수(WI-14.002, REQ-115). 허용된 프로세스에서만 뜻이 있다.
static const char *const kObserveEnvironmentName = "VVMETAL_OBSERVE";
// WindowServer를 허용하는 커널 서비스 속성(kext/include/vv/MetalPolicy.hpp kWindowServerAllowedKey, REQ-116, Q-22).
static CFStringRef const kWindowServerAllowedKey = CFSTR("VVMetalWindowServer");
// 매핑할 수 있는 호스트 창(같은 헤더의 kWindowQuotaKey·kWindowServerQuotaKey, WI-29.006). 속성이 없는 예전 커널은 128 MiB였다.
static CFStringRef const kWindowQuotaKey = CFSTR("VVMetalWindowQuota");
static CFStringRef const kWindowServerQuotaKey = CFSTR("VVMetalWindowServerQuota");
static const uint64_t kDefaultWindowQuota = 128ull * 1024 * 1024;
// WindowServer 실행 파일(네 빌드 모두 같은 경로, `ps`로 확인, WI-28.007). 비교는 실제 경로(realpath)끼리 한다.
static const char *const kWindowServerExecutable = "/System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer";
// 커널 서비스 클래스(kext/src/VVMetalAccelerator.hpp). Metal이 번들을 찾았다면 있어야 한다(REQ-090).
static const char *const kKernelServiceClass = "VVMetalAccelerator";
// MTLAddDevice가 확인하는 비공개 프로토콜(MA-21).
static const char *const kDeviceSPIProtocol = "MTLDeviceSPI";
// 파이프라인을 만들 때 함수 객체에서 AIR을 받는 클래스와 선택자(MA-36, REQ-098, WI-11.007).
static const char *const kFunctionClass = "_MTLFunctionInternal";
static const char *const kBitcodeSelector = "bitcodeData";
// kern.osversion 버퍼 크기(빌드 문자열은 10자 안팎).
enum { kOSBuildBufferSize = 32 };

os_log_t VVMetalLog(void)
{
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create(kLogSubsystem, kLogCategory);
    });
    return log;
}

static BOOL environmentFlagIsOne(const char *name)
{
    const char *value = getenv(name);
    return value != NULL && strcmp(value, "1") == 0;
}

static BOOL readOSBuild(char *buffer, size_t size)
{
#ifdef VV_DEBUG
    // 디버그 빌드 시험용: 다른 빌드에서의 거절 경로(NFR-022)를 실제 OS를 바꾸지 않고 확인한다.
    const char *override = getenv("VVMETAL_TEST_OS_BUILD");
    if (override != NULL) {
        strlcpy(buffer, override, size);
        return YES;
    }
#endif
    size_t length = size;
    return sysctlbyname("kern.osversion", buffer, &length, NULL, 0) == 0;
}

static BOOL kernelServiceIsPublished(void)
{
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kKernelServiceClass));
    if (service == IO_OBJECT_NULL) {
        return NO;
    }
    IOObjectRelease(service);
    return YES;
}

// 이 프로세스가 WindowServer인지. 실행 파일 경로만 비교하므로 IOKit·Metal을 부르지 않는다(번들은 거의 모든 GUI
// 프로세스에 로드되므로 허용하지 않은 프로세스에서는 가벼워야 한다, MA-16·18).
static BOOL processIsWindowServer(void)
{
    static BOOL isWindowServer;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
#ifdef VV_DEBUG
        // 디버그 빌드 시험용: WindowServer를 건드리지 않고 WindowServer 판단 경로(커널 속성 확인)를 시험한다.
        if (environmentFlagIsOne("VVMETAL_TEST_AS_WINDOWSERVER")) {
            isWindowServer = YES;
            return;
        }
#endif
        char path[PATH_MAX];
        uint32_t size = sizeof path;
        char resolved[PATH_MAX];
        char expected[PATH_MAX];
        isWindowServer = _NSGetExecutablePath(path, &size) == 0 && realpath(path, resolved) != NULL &&
                         realpath(kWindowServerExecutable, expected) != NULL && strcmp(resolved, expected) == 0;
    });
    return isWindowServer;
}

// 커널이 WindowServer 허용 속성을 두었는지(vvideo_metal_ws=1, WI-14.002).
static BOOL kernelAllowsWindowServer(void)
{
    io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kKernelServiceClass));
    if (service == IO_OBJECT_NULL) {
        return NO;
    }
    CFTypeRef value = IORegistryEntryCreateCFProperty(service, kWindowServerAllowedKey, kCFAllocatorDefault, 0);
    IOObjectRelease(service);
    const BOOL allowed = value != NULL && CFGetTypeID(value) == CFBooleanGetTypeID() && CFBooleanGetValue((CFBooleanRef)value);
    if (value != NULL) {
        CFRelease(value);
    }
    return allowed;
}

uint64_t VVMetalWindowQuota(void)
{
    static uint64_t quota;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        quota = kDefaultWindowQuota;
        io_service_t service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching(kKernelServiceClass));
        if (service == IO_OBJECT_NULL) {
            return;
        }
        CFTypeRef value = IORegistryEntryCreateCFProperty(service, VVMetalAllowedAsWindowServer() ? kWindowServerQuotaKey : kWindowQuotaKey,
                                                          kCFAllocatorDefault, 0);
        IOObjectRelease(service);
        int64_t bytes = 0;
        if (value != NULL && CFGetTypeID(value) == CFNumberGetTypeID() &&
            CFNumberGetValue((CFNumberRef)value, kCFNumberSInt64Type, &bytes) && bytes > 0) {
            quota = (uint64_t)bytes;
        }
        if (value != NULL) {
            CFRelease(value);
        }
    });
    return quota;
}

// 시스템 실행 파일의 위치. 여기 있는 프로세스는 허용 목록으로 허용하지 않는다(R-22).
static const char *const kSystemExecutablePrefix = "/System/";

static BOOL pathIsTrusted(const char *path, BOOL wantDirectory)
{
    struct stat info;
    if (lstat(path, &info) != 0) {
        return NO;
    }
    const BOOL kindMatches = wantDirectory ? S_ISDIR(info.st_mode) : S_ISREG(info.st_mode);
    return kindMatches && VVMetalAllowListOwnerIsTrusted(info.st_uid, info.st_mode);
}

// 이 프로세스가 허용 목록(VV_METAL_ALLOW_LIST_PATH, Q-28)에 있는지(WI-27.004, REQ-125). 목록 파일이 없으면(보통) lstat 하나로
// 끝난다(번들은 거의 모든 GUI 프로세스에 로드되므로 가벼워야 한다, MA-16·18). 결과는 프로세스마다 한 번만 계산한다.
static BOOL allowedByList(void)
{
    static BOOL allowed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        struct stat info;
        if (lstat(VV_METAL_ALLOW_LIST_PATH, &info) != 0) {
            return;  // 목록 없음
        }
        char folder[PATH_MAX];
        strlcpy(folder, VV_METAL_ALLOW_LIST_PATH, sizeof folder);
        if (!pathIsTrusted(VV_METAL_ALLOW_LIST_PATH, NO) || !pathIsTrusted(dirname(folder), YES)) {
            os_log_error(VVMetalLog(), "allow list ignored: %{public}s is not a root-owned file in a root-owned folder",
                         VV_METAL_ALLOW_LIST_PATH);
            return;
        }
        char path[PATH_MAX];
        uint32_t size = sizeof path;
        char resolved[PATH_MAX];
        if (_NSGetExecutablePath(path, &size) != 0 || realpath(path, resolved) == NULL ||
            strncmp(resolved, kSystemExecutablePrefix, strlen(kSystemExecutablePrefix)) == 0) {
            return;  // 시스템 실행 파일(WindowServer 포함)은 목록으로 허용하지 않는다
        }
        CFBundleRef bundle = CFBundleGetMainBundle();
        CFStringRef identifier = bundle != NULL ? CFBundleGetIdentifier(bundle) : NULL;
        char bundleId[kVVMetalBundleIdMaxLength + 1];
        if (identifier == NULL || !CFStringGetCString(identifier, bundleId, sizeof bundleId, kCFStringEncodingUTF8) ||
            VVMetalBundleIdIsSystem(bundleId)) {
            return;
        }
        const int fd = open(VV_METAL_ALLOW_LIST_PATH, O_RDONLY | O_NOFOLLOW);
        if (fd < 0) {
            return;
        }
        char text[kVVMetalAllowListMaxBytes];
        ssize_t length = -1;
        // 연 파일을 다시 확인한다(확인과 열기 사이에 바뀌었을 수 있음)
        if (fstat(fd, &info) == 0 && S_ISREG(info.st_mode) && VVMetalAllowListOwnerIsTrusted(info.st_uid, info.st_mode) &&
            info.st_size <= (off_t)sizeof text) {
            length = read(fd, text, sizeof text);
        }
        close(fd);
        if (length < 0) {
            os_log_error(VVMetalLog(), "allow list ignored: %{public}s unreadable or larger than %d bytes", VV_METAL_ALLOW_LIST_PATH,
                         kVVMetalAllowListMaxBytes);
            return;
        }
        allowed = VVMetalAllowListContains(text, (size_t)length, bundleId);
        if (allowed) {
            os_log(VVMetalLog(), "allow list: %{public}s is listed", bundleId);
        }
    });
    return allowed;
}

// WindowServer로 허용했으면 관찰 기록도 켠다(WindowServer에는 환경 변수를 줄 수 없다).
static BOOL gAllowedAsWindowServer;

BOOL VVMetalAllowedAsWindowServer(void)
{
    return gAllowedAsWindowServer;
}

BOOL VVMetalObservationRequested(void)
{
    return gAllowedAsWindowServer || environmentFlagIsOne(kObserveEnvironmentName);
}

#ifdef VV_DEBUG
static const bool kDebugBundle = true;
#else
static const bool kDebugBundle = false;
#endif

// 켬 조건 시험 표시(VV_METAL_WS_TEST_MARKER_PATH). root 소유 일반 파일일 때만 있다고 본다(일반 사용자가 만들 수 없게).
static bool windowServerTestMarkerPresent(void)
{
    struct stat info;
    return lstat(VV_METAL_WS_TEST_MARKER_PATH, &info) == 0 && S_ISREG(info.st_mode) && info.st_uid == 0;
}

BOOL VVMetalProcessIsAllowed(void)
{
    if (!environmentFlagIsOne(kEnableEnvironmentName) && !processIsWindowServer() && allowedByList()) {
        // Finder로 연 앱(WI-27.004, REQ-125): 허용 목록에 있으면 환경 변수와 같이 다룬다. 아래의 OS 빌드 등 조건은 같다.
    } else if (!environmentFlagIsOne(kEnableEnvironmentName)) {
        // WindowServer는 환경 변수를 줄 수 없으므로 커널 속성으로 허용한다(REQ-116). 경로 비교가 먼저라
        // WindowServer가 아닌 프로세스는 IOKit을 부르지 않는다.
        if (!processIsWindowServer() || !kernelAllowsWindowServer()) {
            // 허용하지 않은 프로세스가 대부분이라 debug 수준으로만 남긴다(기본 설정에서는 저장되지 않음).
            os_log_debug(VVMetalLog(), "device refused: %{public}s is not 1", kEnableEnvironmentName);
            return NO;
        }
#ifdef VV_DEBUG
        // 조사용(WI-26.001): 문 파일이 있으면 켬 조건이어도 WindowServer에 장치를 주지 않는다. 커널 쪽 켬 조건은
        // 그대로 둔 채 번들만 빼서, 부트 로고 결함이 번들 경로인지 커널·프레임버퍼 경로인지 가른다.
        if (access("/private/var/tmp/vvmetal-deny-windowserver", F_OK) == 0) {
            os_log(VVMetalLog(), "windowserver: refused by /private/var/tmp/vvmetal-deny-windowserver (debug)");
            return NO;
        }
#endif
        gAllowedAsWindowServer = YES;
        os_log(VVMetalLog(), "windowserver: allowed by kernel property VVMetalWindowServer");
    }
    char build[kOSBuildBufferSize] = "";
    if (!readOSBuild(build, sizeof build)) {
        os_log_error(VVMetalLog(), "device refused: kern.osversion unreadable");
        return NO;
    }
    // NFR-022, REQ-128: 비공개 인터페이스를 확인한 빌드 목록(VVMetalBuilds.h).
    if (!VVMetalBuildInList(VV_METAL_SUPPORTED_BUILDS, build)) {
        os_log_error(VVMetalLog(), "device refused: macOS build %{public}s is not supported (supported %{public}s)", build,
                     VV_METAL_SUPPORTED_BUILDS);
        return NO;
    }
    // Q-30 결정 C: WindowServer 합성은 켬 조건 시험을 통과한 빌드에서만 허용한다. 커널 쪽 켬 조건이 있어도 다른 빌드의
    // WindowServer는 장치를 받지 않고 M7처럼 그린다. 목록 밖 빌드의 켬 조건 시험은 디버그 번들과 root 소유 시험 표시
    // 파일이 있을 때만 허용한다(WI-29.001, REQ-130, R-29).
    if (gAllowedAsWindowServer && !VVMetalWindowServerBuildAllowed(build, kDebugBundle, windowServerTestMarkerPresent())) {
        gAllowedAsWindowServer = NO;
        os_log_error(VVMetalLog(), "device refused: WindowServer compositing is not allowed on build %{public}s (allowed %{public}s)",
                     build, VV_METAL_WINDOWSERVER_BUILDS);
        return NO;
    }
    if (gAllowedAsWindowServer && !VVMetalBuildInList(VV_METAL_WINDOWSERVER_BUILDS, build)) {
        os_log(VVMetalLog(), "windowserver: build %{public}s allowed by test marker %{public}s (debug bundle)", build,
               VV_METAL_WS_TEST_MARKER_PATH);
    }
    if (objc_getProtocol(kDeviceSPIProtocol) == NULL) {
        os_log_error(VVMetalLog(), "device refused: protocol %{public}s not found", kDeviceSPIProtocol);
        return NO;
    }
    Class functionClass = objc_getClass(kFunctionClass);
    if (functionClass == Nil || ![functionClass instancesRespondToSelector:sel_registerName(kBitcodeSelector)]) {
        os_log_error(VVMetalLog(), "device refused: -[%{public}s %{public}s] not found", kFunctionClass, kBitcodeSelector);
        return NO;
    }
    NSString *reason = nil;
    if (!VVMetalLimitsLayoutIsKnown(&reason)) {
        os_log_error(VVMetalLog(), "device refused: %{public}@", reason);
        return NO;
    }
    if (!kernelServiceIsPublished()) {
        os_log_error(VVMetalLog(), "device refused: kernel service %{public}s not published", kKernelServiceClass);
        return NO;
    }
    os_log(VVMetalLog(), "device allowed: build %{public}s", build);
    return YES;
}

#ifdef VV_DEBUG
BOOL VVMetalTestInitFailure(void)
{
    return environmentFlagIsOne("VVMETAL_TEST_INIT_FAIL");
}
#endif
