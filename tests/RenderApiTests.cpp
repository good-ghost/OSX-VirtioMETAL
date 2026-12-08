#include "TestMain.hpp"

#include "vv/BlobTable.hpp"
#include "vv/Capset.hpp"
#include "vv/RenderApi.h"
#include "vv/RenderContexts.hpp"
#include "vv/VirtioGpuSpec.hpp"

namespace g = vv::virtio::gpu;

VV_TEST(renderApi_layout_isStable)
{
    // 사용자 공간과 커널이 따로 빌드되므로 배치가 바뀌면 안 된다. 바꾸려면 kVVRenderApiVersion을 올린다.
    VV_EXPECT(sizeof(VVRenderDeviceInfo) == 56);
    VV_EXPECT(offsetof(VVRenderDeviceInfo, capsetBytes) == 12);
    VV_EXPECT(offsetof(VVRenderDeviceInfo, pageBytes) == 36);
    VV_EXPECT(offsetof(VVRenderDeviceInfo, windowBytes) == 40);
    VV_EXPECT(kVVRenderSelectorCount == 8 && kVVRenderWait == 7);
}

VV_TEST(renderApi_constants_matchDevice)
{
    VV_EXPECT(static_cast<uint32_t>(kVVRenderBlobHost3d) == g::kBlobMemHost3d);
    VV_EXPECT(static_cast<uint32_t>(kVVRenderBlobMappable) == g::kBlobFlagMappable);
    VV_EXPECT(static_cast<uint32_t>(kVVRenderBlobShareable) == g::kBlobFlagShareable);
    VV_EXPECT(static_cast<uint32_t>(kVVRenderCacheCached) == g::kMapCacheCached);
    VV_EXPECT(static_cast<uint32_t>(kVVRenderCacheUncached) == g::kMapCacheUncached);
    VV_EXPECT(static_cast<uint32_t>(kVVRenderCacheWriteCombine) == g::kMapCacheWriteCombine);
}
