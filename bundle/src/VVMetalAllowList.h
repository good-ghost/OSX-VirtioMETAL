// Finder로 연 앱의 허용 목록 (WI-27.004, REQ-125, Q-28 결정 "root 소유 허용 목록 파일").
// 판단에 쓰는 순수 함수만 둔다. 번들(VVMetalPolicy.m)과 단위 시험(tests/MetalAllowListTests.cpp)이 같은 코드를 쓴다.
// 파일 형식: 한 줄에 번들 ID 하나. 앞뒤 공백은 무시하고, 빈 줄과 '#'로 시작하는 줄은 건너뛴다.
#ifndef VV_METAL_ALLOW_LIST_H
#define VV_METAL_ALLOW_LIST_H

#include <stdbool.h>
#include <stddef.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>

// 목록 파일. pkg가 만드는 폴더(root 소유) 안이다.
#define VV_METAL_ALLOW_LIST_PATH "/Library/Application Support/VirtioVGA/metal-apps.txt"
// 읽을 최대 크기. 번들 ID 수십 개면 1 KB 안팎이다. 넘으면 목록 전체를 무시한다.
enum { kVVMetalAllowListMaxBytes = 64 * 1024 };
// 번들 ID 최대 길이(CFBundleIdentifier는 보통 수십 자).
enum { kVVMetalBundleIdMaxLength = 255 };

// 목록 파일(또는 그 폴더)을 믿을 수 있는지: root 소유이고 그룹·다른 사용자가 쓸 수 없어야 한다. 일반 사용자가 목록을
// 고쳐 허용 범위를 넓히지 못하게 한다(PHASE-PLAN-27 P27-R3).
static inline bool VVMetalAllowListOwnerIsTrusted(uid_t owner, mode_t mode)
{
    return owner == 0 && (mode & (S_IWGRP | S_IWOTH)) == 0;
}

// 시스템 앱(Apple 번들 ID)은 목록에 있어도 허용하지 않는다(R-22: 결함이 시스템 전체로 퍼지지 않게).
static inline bool VVMetalBundleIdIsSystem(const char *bundleId)
{
    static const char kApplePrefix[] = "com.apple.";
    return strncmp(bundleId, kApplePrefix, sizeof kApplePrefix - 1) == 0;
}

static inline bool VVMetalIsSpace(char c)
{
    return c == ' ' || c == '\t' || c == '\r';
}

// 목록 텍스트에 bundleId 줄이 있는지(정확히 같은 줄). 대소문자를 구별한다(CFBundleIdentifier 비교와 같음).
static inline bool VVMetalAllowListContains(const char *text, size_t length, const char *bundleId)
{
    const size_t idLength = strlen(bundleId);
    if (idLength == 0 || idLength > kVVMetalBundleIdMaxLength) {
        return false;
    }
    size_t start = 0;
    while (start < length) {
        size_t end = start;
        while (end < length && text[end] != '\n') {
            ++end;
        }
        size_t first = start;
        size_t last = end;
        while (first < last && VVMetalIsSpace(text[first])) {
            ++first;
        }
        while (last > first && VVMetalIsSpace(text[last - 1])) {
            --last;
        }
        if (last > first && text[first] != '#' && last - first == idLength && memcmp(text + first, bundleId, idLength) == 0) {
            return true;
        }
        start = end + 1;
    }
    return false;
}

#endif
