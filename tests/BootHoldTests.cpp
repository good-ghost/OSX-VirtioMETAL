#include "TestMain.hpp"

#include "vv/BootHold.hpp"

#include <string>

using vv::BootHoldEnd;
using vv::bootHoldEndClearsFramebuffer;
using vv::bootHoldEndName;
using vv::bootHoldMsFromBootArg;

VV_TEST(bootHold_missingBootArg_usesDefault)
{
    VV_EXPECT(bootHoldMsFromBootArg(false, 0) == vv::kBootHoldDefaultMs);
    VV_EXPECT(bootHoldMsFromBootArg(false, 5000) == vv::kBootHoldDefaultMs);
}

VV_TEST(bootHold_zeroOrNegative_disables)
{
    VV_EXPECT(bootHoldMsFromBootArg(true, 0) == 0);
    VV_EXPECT(bootHoldMsFromBootArg(true, -1) == 0);
}

VV_TEST(bootHold_value_isClampedToMax)
{
    VV_EXPECT(bootHoldMsFromBootArg(true, 1) == 1);
    VV_EXPECT(bootHoldMsFromBootArg(true, 30000) == 30000);
    VV_EXPECT(bootHoldMsFromBootArg(true, 60000) == vv::kBootHoldMaxMs);
    VV_EXPECT(bootHoldMsFromBootArg(true, 60001) == vv::kBootHoldMaxMs);
}

// MA-116 결함 1: 시간 초과로 끝날 때 지우면 WindowServer가 이미 그린 화면 일부가 검게 남는다.
VV_TEST(bootHold_timeout_keepsFramebuffer)
{
    VV_EXPECT(!bootHoldEndClearsFramebuffer(BootHoldEnd::Timeout));
}

VV_TEST(bootHold_modeSetAndStop_clearFramebuffer)
{
    VV_EXPECT(bootHoldEndClearsFramebuffer(BootHoldEnd::ModeSet));
    VV_EXPECT(bootHoldEndClearsFramebuffer(BootHoldEnd::Stop));
}

VV_TEST(bootHold_endNames_areStable)
{
    VV_EXPECT(std::string(bootHoldEndName(BootHoldEnd::ModeSet)) == "mode-set");
    VV_EXPECT(std::string(bootHoldEndName(BootHoldEnd::Timeout)) == "timeout");
    VV_EXPECT(std::string(bootHoldEndName(BootHoldEnd::Stop)) == "stop");
}
