// Finder로 연 앱의 허용 목록 판단 (WI-27.004, REQ-125). 번들의 VVMetalAllowList.h를 그대로 시험한다.
#include "TestMain.hpp"

#include <cstring>
#include <string>

#include "../bundle/src/VVMetalAllowList.h"

VV_TEST(allowList_ownerMustBeRootAndNotWritableByOthers)
{
    VV_EXPECT(VVMetalAllowListOwnerIsTrusted(0, S_IFREG | 0644));
    VV_EXPECT(VVMetalAllowListOwnerIsTrusted(0, S_IFDIR | 0755));
    VV_EXPECT(!VVMetalAllowListOwnerIsTrusted(501, S_IFREG | 0644));
    VV_EXPECT(!VVMetalAllowListOwnerIsTrusted(0, S_IFREG | 0664));
    VV_EXPECT(!VVMetalAllowListOwnerIsTrusted(0, S_IFREG | 0646));
}

VV_TEST(allowList_systemBundleIdsAreRefused)
{
    VV_EXPECT(VVMetalBundleIdIsSystem("com.apple.Safari"));
    VV_EXPECT(VVMetalBundleIdIsSystem("com.apple.WindowServer"));
    VV_EXPECT(!VVMetalBundleIdIsSystem("com.example.App"));
    VV_EXPECT(!VVMetalBundleIdIsSystem("com.applefan.App"));
}

VV_TEST(allowList_matchesWholeLinesOnly)
{
    const std::string text = "# comment\n  com.example.App  \n\norg.test.Tool\r\n#com.example.Hidden\n";
    const auto contains = [&](const char *id) { return VVMetalAllowListContains(text.data(), text.size(), id); };
    VV_EXPECT(contains("com.example.App"));
    VV_EXPECT(contains("org.test.Tool"));
    VV_EXPECT(!contains("com.example"));
    VV_EXPECT(!contains("com.example.App2"));
    VV_EXPECT(!contains("com.example.Hidden"));
    VV_EXPECT(!contains("# comment"));
    VV_EXPECT(!contains(""));
    VV_EXPECT(!contains("COM.EXAMPLE.APP"));
}

VV_TEST(allowList_lastLineWithoutNewlineAndEmptyText)
{
    const std::string text = "a.b.c\nx.y.z";
    VV_EXPECT(VVMetalAllowListContains(text.data(), text.size(), "x.y.z"));
    VV_EXPECT(!VVMetalAllowListContains("", 0, "x.y.z"));
    const std::string longId(kVVMetalBundleIdMaxLength + 1, 'a');
    const std::string longText = longId + "\n";
    VV_EXPECT(!VVMetalAllowListContains(longText.data(), longText.size(), longId.c_str()));
}
