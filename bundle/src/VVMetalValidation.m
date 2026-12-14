// Metal 검증 레이어 연결 구현 (WI-29.011).
// Apple 드라이버는 상위 클래스(MTLIOAccelDevice)가 감싼 장치를 만들어 주지만, 우리 장치의 상위 클래스(_MTLDevice)의 구현은 nil이다.
// 감싸는 클래스와 초기화 이름은 런타임 메타데이터로 확인했다(NFR-020, MA-138).
#import "VVMetalValidation.h"

#import <dlfcn.h>
#import <objc/message.h>

#import "VVMetalPolicy.h"

static NSString *const kToolsFramework = @"/System/Library/PrivateFrameworks/MetalTools.framework";
static NSString *const kDebugDeviceClass = @"MTLDebugDevice";
static NSString *const kWrapSelector = @"initWithBaseObject:parent:";
// Metal이 내보내는 함수: 셰이더(GPU) 검증이 켜졌는지. 없는 버전이면 환경 변수로 판단한다.
static const char *const kShaderValidationFunction = "MTLGPUDebugEnabled";
static const char *const kShaderValidationVariable = "MTL_SHADER_VALIDATION";
static const char *const kLayerVariables[] = {"MTL_DEBUG_LAYER", "METAL_DEVICE_WRAPPER_TYPE"};

static const char *const kValidationFunction = "MTLValidationEnabled";  // Metal이 내보냄: API 검증이 켜졌는지

static BOOL variableIsOn(const char *name)
{
    const char *value = getenv(name);
    return value != NULL && value[0] != '\0' && strcmp(value, "0") != 0;
}

static BOOL shaderValidationEnabled(void)
{
    BOOL (*enabled)(void) = (BOOL(*)(void))dlsym(RTLD_DEFAULT, kShaderValidationFunction);
    return enabled != NULL ? enabled() : variableIsOn(kShaderValidationVariable);
}

static BOOL layerRequestedByEnvironment(void)
{
    for (size_t i = 0; i < sizeof kLayerVariables / sizeof kLayerVariables[0]; i++) {
        if (variableIsOn(kLayerVariables[i])) {
            return YES;
        }
    }
    return NO;
}

BOOL VVMetalValidationEnabled(void)
{
    BOOL (*enabled)(void) = (BOOL(*)(void))dlsym(RTLD_DEFAULT, kValidationFunction);
    return (enabled != NULL && enabled()) || layerRequestedByEnvironment() || shaderValidationEnabled();
}

id VVMetalValidationDevice(id<MTLDevice> device)
{
    if (shaderValidationEnabled()) {
        // Metal이 우리가 준 장치를 셰이더 검증 장치로 한 번 더 감싸고, 드라이버 컴파일러가 만든 계측 정보를 파이프라인에 요구한다.
        // 우리에게는 없어 앱이 예외로 끝나므로, 장치를 숨긴다.
        os_log_error(VVMetalLog(), "device hidden: Metal shader validation (MTL_SHADER_VALIDATION) is not supported; "
                                   "use API validation (MTL_DEBUG_LAYER) alone");
        return nil;
    }
    Class wrapperClass = NSClassFromString(kDebugDeviceClass);
    if (wrapperClass == Nil) {
        [[NSBundle bundleWithPath:kToolsFramework] load];
        wrapperClass = NSClassFromString(kDebugDeviceClass);
    }
    const SEL wrap = NSSelectorFromString(kWrapSelector);
    if (![wrapperClass instancesRespondToSelector:wrap]) {
        os_log_error(VVMetalLog(), "Metal API validation is not available on this system (no %{public}@)", kDebugDeviceClass);
        return device;
    }
    id wrapped = ((id(*)(id, SEL, id, id))objc_msgSend)([wrapperClass alloc], wrap, device, nil);
    if (wrapped == nil) {
        os_log_error(VVMetalLog(), "Metal API validation could not wrap the device");
    }
    return wrapped ?: device;
}
