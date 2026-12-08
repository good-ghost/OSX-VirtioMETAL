#include "TestMain.hpp"

#include "vv/VirtioGpuSpec.hpp"
#include "vv/VirtioPciLayout.hpp"

namespace p = vv::virtio::pci;
using vv::pci::VirtioCap;

namespace {

constexpr uint32_t kGpuCfgBytes = sizeof(vv::virtio::gpu::Config);

// WI-1.001 실측 (QEMU 10.0.13 virtio-vga): BAR0 8 MiB, BAR2 16 KiB
constexpr uint64_t kObservedBars[p::kBarCount] = {0x800000, 0, 0x4000, 0, 0x1000, 0};

constexpr VirtioCap kObservedCaps[] = {
    {0xc8, p::capType::kPciCfg, 0, 0, 0, 0},
    {0xb4, p::capType::kNotifyCfg, 2, 0x3000, 0x1000, 4},
    {0xa4, p::capType::kDeviceCfg, 2, 0x2000, 0x1000, 0},
    {0x94, p::capType::kIsrCfg, 2, 0x1800, 0x800, 0},
    {0x84, p::capType::kCommonCfg, 2, 0x1000, 0x800, 0},
};

} // namespace

VV_TEST(layout_observedDevice_allRegionsInBar2)
{
    p::Layout layout;
    const auto error = p::buildLayout(kObservedCaps, 5, kObservedBars, kGpuCfgBytes, layout);
    VV_EXPECT(error == p::LayoutError::None);
    VV_EXPECT(layout.common.present && layout.common.bar == 2 && layout.common.offset == 0x1000);
    VV_EXPECT(layout.isr.offset == 0x1800 && layout.device.offset == 0x2000 && layout.notify.offset == 0x3000);
    VV_EXPECT(layout.notifyOffMultiplier == 4);
}

VV_TEST(layout_missingCommon_reported)
{
    p::Layout layout;
    VV_EXPECT(p::buildLayout(kObservedCaps, 4, kObservedBars, kGpuCfgBytes, layout) == p::LayoutError::MissingCommon);
}

VV_TEST(layout_capOutsideBar_skippedThenNextUsed)
{
    const VirtioCap caps[] = {
        {0x40, p::capType::kCommonCfg, 2, 0x3C00, 0x800, 0},  // 끝 0x4400 > 0x4000: 건너뜀
        {0x50, p::capType::kCommonCfg, 2, 0x1000, 0x800, 0},  // 이것을 쓴다
        {0x60, p::capType::kNotifyCfg, 2, 0x3000, 0x1000, 4},
        {0x70, p::capType::kIsrCfg, 2, 0x1800, 0x800, 0},
        {0x80, p::capType::kDeviceCfg, 2, 0x2000, 0x1000, 0},
    };
    p::Layout layout;
    VV_EXPECT(p::buildLayout(caps, 5, kObservedBars, kGpuCfgBytes, layout) == p::LayoutError::None);
    VV_EXPECT(layout.common.offset == 0x1000);
}

VV_TEST(layout_tooShortRegions_rejected)
{
    const VirtioCap caps[] = {
        {0x40, p::capType::kCommonCfg, 2, 0x1000, 55, 0},  // 56바이트 미만
        {0x60, p::capType::kNotifyCfg, 2, 0x3000, 0x1000, 4},
        {0x70, p::capType::kIsrCfg, 2, 0x1800, 0x800, 0},
        {0x80, p::capType::kDeviceCfg, 2, 0x2000, kGpuCfgBytes - 1, 0},
    };
    p::Layout layout;
    VV_EXPECT(p::buildLayout(caps, 4, kObservedBars, kGpuCfgBytes, layout) == p::LayoutError::MissingCommon);
}

VV_TEST(layout_barMissing_rejected)
{
    const uint64_t noBar2[p::kBarCount] = {0x800000, 0, 0, 0, 0, 0};
    p::Layout layout;
    VV_EXPECT(p::buildLayout(kObservedCaps, 5, noBar2, kGpuCfgBytes, layout) == p::LayoutError::MissingCommon);
}

VV_TEST(layout_notifyMultiplier_rules)
{
    VV_EXPECT(p::isValidNotifyMultiplier(0));
    VV_EXPECT(p::isValidNotifyMultiplier(2));
    VV_EXPECT(p::isValidNotifyMultiplier(4));
    VV_EXPECT(p::isValidNotifyMultiplier(4096));
    VV_EXPECT(!p::isValidNotifyMultiplier(1));
    VV_EXPECT(!p::isValidNotifyMultiplier(3));
    VV_EXPECT(!p::isValidNotifyMultiplier(6));

    VirtioCap caps[5];
    for (int i = 0; i < 5; ++i) {
        caps[i] = kObservedCaps[i];
    }
    caps[1].notifyOffMultiplier = 3;
    p::Layout layout;
    VV_EXPECT(p::buildLayout(caps, 5, kObservedBars, kGpuCfgBytes, layout) == p::LayoutError::BadNotifyMultiplier);
}

VV_TEST(layout_notifyOffset_boundsChecked)
{
    p::Layout layout;
    p::buildLayout(kObservedCaps, 5, kObservedBars, kGpuCfgBytes, layout);
    uint32_t offset = 0;
    VV_EXPECT(p::notifyOffsetFor(layout, 0, offset) && offset == 0);
    VV_EXPECT(p::notifyOffsetFor(layout, 1, offset) && offset == 4);
    VV_EXPECT(p::notifyOffsetFor(layout, 1023, offset) && offset == 4092);  // 마지막 2바이트까지 들어간다
    VV_EXPECT(!p::notifyOffsetFor(layout, 1024, offset));                   // 0x1000 = 영역 끝
}

VV_TEST(layout_chooseQueueSize_powerOfTwoWithinDeviceMax)
{
    VV_EXPECT(p::chooseQueueSize(64, 256) == 64);
    VV_EXPECT(p::chooseQueueSize(64, 16) == 16);
    VV_EXPECT(p::chooseQueueSize(64, 48) == 32);   // 장치 최대가 2의 거듭제곱이 아니어도 그 이하로
    VV_EXPECT(p::chooseQueueSize(64, 0) == 0);     // 큐 없음
    VV_EXPECT(p::chooseQueueSize(0, 256) == 0);
    VV_EXPECT(p::chooseQueueSize(1, 256) == 1);
    VV_EXPECT(p::chooseQueueSize(65535, 32768) == 32768);
}

namespace {

// WI-7.001 실측 (hostmem=256M): MSI-X가 BAR1, hostmem이 BAR4
constexpr uint64_t kHostmemBars[p::kBarCount] = {0x800000, 0x1000, 0x4000, 0, 0x10000000, 0};
constexpr uint8_t kHostVisible = vv::virtio::gpu::kShmIdHostVisible;

VirtioCap sharedCap(uint8_t bar, uint64_t offset, uint64_t length, uint8_t id = kHostVisible)
{
    VirtioCap cap{};
    cap.cfgType = p::capType::kSharedMemoryCfg;
    cap.bar = bar;
    cap.id = id;
    cap.offset = static_cast<uint32_t>(offset);
    cap.offsetHi = static_cast<uint32_t>(offset >> 32);
    cap.length = static_cast<uint32_t>(length);
    cap.lengthHi = static_cast<uint32_t>(length >> 32);
    return cap;
}

p::SharedRegionError findShared(const VirtioCap &cap, const uint64_t (&bars)[p::kBarCount], p::SharedRegion &out)
{
    p::Layout layout;
    VV_EXPECT(p::buildLayout(kObservedCaps, 5, bars, kGpuCfgBytes, layout) == p::LayoutError::None);
    return p::findSharedRegion(&cap, 1, kHostVisible, layout, bars, out);
}

} // namespace

VV_TEST(shared_observedWindow_accepted)
{
    p::SharedRegion region;
    VV_EXPECT(findShared(sharedCap(4, 0, 0x10000000), kHostmemBars, region) == p::SharedRegionError::None);
    VV_EXPECT(region.bar == 4 && region.offset == 0 && region.length == 0x10000000);
}

VV_TEST(shared_above4GiB_accepted)
{
    const uint64_t bars[p::kBarCount] = {0x800000, 0x1000, 0x4000, 0, uint64_t{1} << 35, 0};
    p::SharedRegion region;
    const uint64_t offset = uint64_t{1} << 33;
    VV_EXPECT(findShared(sharedCap(4, offset, offset), bars, region) == p::SharedRegionError::None);
    VV_EXPECT(region.offset == offset && region.length == offset);
}

VV_TEST(shared_missing_or_otherId)
{
    p::SharedRegion region;
    VV_EXPECT(p::findSharedRegion(kObservedCaps, 5, kHostVisible, p::Layout{}, kObservedBars, region) ==
              p::SharedRegionError::Missing);
    VV_EXPECT(findShared(sharedCap(4, 0, 0x1000, 2), kHostmemBars, region) == p::SharedRegionError::Missing);
    VV_EXPECT(region.length == 0);
}

VV_TEST(shared_badRanges_rejected)
{
    p::SharedRegion region;
    using E = p::SharedRegionError;
    VV_EXPECT(findShared(sharedCap(4, 0, 0), kHostmemBars, region) == E::Empty);
    VV_EXPECT(findShared(sharedCap(4, 0, 0x10001000), kHostmemBars, region) == E::OutsideBar);
    VV_EXPECT(findShared(sharedCap(4, 0x1000, 0x10000000), kHostmemBars, region) == E::OutsideBar);
    VV_EXPECT(findShared(sharedCap(3, 0, 0x1000), kHostmemBars, region) == E::OutsideBar);   // 없는 BAR
    VV_EXPECT(findShared(sharedCap(4, UINT64_MAX - 0xFFF, 0x1000), kHostmemBars, region) == E::Overflow);
    VV_EXPECT(findShared(sharedCap(4, 0x1000, UINT64_MAX), kHostmemBars, region) == E::Overflow);
    VV_EXPECT(findShared(sharedCap(4, uint64_t{1} << 32, 0x1000), kHostmemBars, region) == E::OutsideBar);
    VV_EXPECT(findShared(sharedCap(4, 0x800, 0x1000), kHostmemBars, region) == E::Misaligned);
    VV_EXPECT(findShared(sharedCap(4, 0, 0x1800), kHostmemBars, region) == E::Misaligned);
    VV_EXPECT(findShared(sharedCap(2, 0, 0x1000), kHostmemBars, region) == E::RegisterBar);
    VV_EXPECT(region.length == 0);
}

VV_TEST(shared_doesNotAffect2dLayout)
{
    // 공유 메모리 capability가 잘못돼도 레지스터 영역 선택은 그대로다 (REQ-010 v1.5).
    VirtioCap caps[6];
    for (int i = 0; i < 5; ++i) {
        caps[i] = kObservedCaps[i];
    }
    caps[5] = sharedCap(4, 0, 0);
    p::Layout layout;
    VV_EXPECT(p::buildLayout(caps, 6, kHostmemBars, kGpuCfgBytes, layout) == p::LayoutError::None);
    VV_EXPECT(layout.common.bar == 2 && layout.notify.offset == 0x3000);
}
