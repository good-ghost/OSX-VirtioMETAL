#include "TestMain.hpp"

#include "vv/Capset.hpp"

namespace g = vv::virtio::gpu;

VV_TEST(capset_count_isBounded)
{
    VV_EXPECT(g::capsetsToQuery(0) == 0);
    VV_EXPECT(g::capsetsToQuery(3) == 3);
    VV_EXPECT(g::capsetsToQuery(g::kMaxCapsets) == g::kMaxCapsets);
    VV_EXPECT(g::capsetsToQuery(UINT32_MAX) == g::kMaxCapsets);
}

VV_TEST(capset_venusSize_isBounded)
{
    VV_EXPECT(!g::isUsableVenusSize(0));
    VV_EXPECT(!g::isUsableVenusSize(3));
    VV_EXPECT(g::isUsableVenusSize(4));
    VV_EXPECT(g::isUsableVenusSize(160));
    VV_EXPECT(g::isUsableVenusSize(g::kMaxVenusCapsetBytes));
    VV_EXPECT(!g::isUsableVenusSize(g::kMaxVenusCapsetBytes + 1));
    VV_EXPECT(!g::isUsableVenusSize(UINT32_MAX));
}

VV_TEST(capset_wireVersion_littleEndianAndBounds)
{
    const uint8_t data[] = {0x01, 0x02, 0x03, 0x84, 0xFF};
    VV_EXPECT(g::venusWireVersion(data, 5) == 0x84030201u);
    VV_EXPECT(g::venusWireVersion(data, 4) == 0x84030201u);
    VV_EXPECT(g::venusWireVersion(data, 3) == 0);
    VV_EXPECT(g::venusWireVersion(nullptr, 160) == 0);
}
