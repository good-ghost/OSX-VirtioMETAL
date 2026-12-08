#!/bin/bash
# 변환 실패 진단 수집 (WI-16.001, REQ-118). sudo 불필요.
#   debug 번들이 VVMETAL_DUMP_FAILED=1이거나 WindowServer로 허용됐을 때 변환에 실패한 함수를 남긴다
#   (bundle/src/VVMetalFailureDump.h). 이 스크립트는 그 기록을 한 폴더로 모은다.
#   - 로그(category "dump")의 failed 줄: 실패 목록(이름, 크기, 남긴 곳, 이유) → <출력>/failed.txt
#   - 파일로 남긴 것(/private/tmp/vvmetal-failed 등): 읽을 수 있는 것을 <출력>으로 복사
#   - 파일로 남기지 못해 로그 조각(chunk)으로 남긴 것: 이어 붙여 base64를 풀어 <출력>/<이름>.bc로 만든다
#   만든 .bc는 분석 입력이다(Apple 셰이더, 저장소에 넣지 않음, MA-56).
# 사용: scripts/metal-failed.sh <출력 폴더> [기간]   기간은 log show --last 형식(기본 1h)
set -euo pipefail

readonly OUT_DIR="${1:?usage: scripts/metal-failed.sh <output dir> [period]}"
readonly PERIOD="${2:-1h}"
readonly SUBSYSTEM="local.virtiovga.VirtioMetal"
readonly SHARED_DIR="/private/tmp/vvmetal-failed"

mkdir -p "$OUT_DIR"
raw="$(mktemp)"
trap 'rm -f "$raw"' EXIT

/usr/bin/log show --last "$PERIOD" --style compact \
    --predicate "subsystem == \"$SUBSYSTEM\" AND category == \"dump\"" >"$raw" 2>/dev/null || true

# 본문만 남긴다: "... [local.virtiovga.VirtioMetal:dump] <본문>"
sed -n 's/.*\[local\.virtiovga\.VirtioMetal:dump\] //p' "$raw" >"$raw.body"
grep '^failed ' "$raw.body" >"$OUT_DIR/failed.txt" || true
grep -v '^failed \|^chunk ' "$raw.body" >"$OUT_DIR/dump-notes.txt" || true

# 로그 조각 복원: chunk <이름> <i>/<n> <base64>. 같은 이름의 조각을 번호 순으로 이어 붙인다.
restored=0
incomplete=0
for name in $(awk '$1 == "chunk" { print $2 }' "$raw.body" | sort -u); do
    parts="$(awk -v n="$name" '$1 == "chunk" && $2 == n { split($3, p, "/"); print p[2]; exit }' "$raw.body")"
    have="$(awk -v n="$name" '$1 == "chunk" && $2 == n { split($3, p, "/"); print p[1] }' "$raw.body" | sort -u | wc -l | tr -d ' ')"
    if [ "$have" != "$parts" ]; then
        echo "incomplete: $name ($have/$parts parts)" >&2
        incomplete=$((incomplete + 1))
        continue
    fi
    awk -v n="$name" '$1 == "chunk" && $2 == n { split($3, p, "/"); print p[1], $4 }' "$raw.body" |
        sort -n -u | awk '{ printf "%s", $2 }' | /usr/bin/base64 -D >"$OUT_DIR/$name.bc"
    restored=$((restored + 1))
done
rm -f "$raw.body"

copied=0
if [ -d "$SHARED_DIR" ]; then
    for f in "$SHARED_DIR"/*.bc "$SHARED_DIR"/*.txt; do
        [ -r "$f" ] || continue
        cp "$f" "$OUT_DIR/"
        copied=$((copied + 1))
    done
fi

echo "failed entries: $(wc -l <"$OUT_DIR/failed.txt" | tr -d ' ')"
echo "restored from log: $restored (incomplete $incomplete)"
echo "copied from $SHARED_DIR: $copied files"
if [ -s "$OUT_DIR/dump-notes.txt" ]; then
    echo "notes:"
    sort "$OUT_DIR/dump-notes.txt" | uniq -c | sed 's/^/  /'
fi
# 파일이 프로세스 임시 폴더에만 남았다면 그 경로가 failed.txt의 at= 값에 있다(다른 사용자 폴더는 sudo로 복사).
[ "$incomplete" -eq 0 ]
