#!/usr/bin/env bash
# 새 macOS 빌드를 지원 목록에 더하기 전의 점검을 한 번에 한다 (WI-29.014, REQ-133, NFR-022). 호스트(Linux)에서 실행한다.
# 지원 중인 빌드의 회귀에도 쓴다. 순서와 판단 기준은 docs/DEBUGGING.md §4.1에 있다.
#   1. 회귀 묶음(개발 VM의 tests/metal/regkit.sh 산출물)을 시험 VM에 복사해 실행하고 결과를 가져온다
#   2. Metal 인터페이스를 기준 빌드와 비교한다(tests/metal/iface-compare.py)
#   3. 그 빌드의 컴파일러가 만든 시험 셰이더 AIR를 리눅스 변환기로 다시 변환하고 spirv-val로 검사한다(converter/run-dumps.sh)
#   4. 회귀 결과를 기준(tests/metal/regress-baseline.txt)과 비교한다
#
# 사용법: scripts/host/vv-new-build.sh [옵션] <사용자>@<VM 주소>
#         scripts/host/vv-new-build.sh [옵션] --check <결과 폴더>      이미 가져온 결과로 2~4만 다시 함
#   --kit 파일             회귀 묶음 (기본: build/regkit.tgz)
#   --out 폴더             결과를 둘 폴더 (기본: build/new-build). 그 아래 <빌드 번호>/에 쌓는다
#   --assume-build 빌드    목록에 없는 새 빌드: VM의 디버그 번들에 이 빌드로 보이게 한다
#   --app                  허용 목록으로 연 앱 시험도 한다(VM에 암호 없는 sudo 필요)
#   --linux-run "명령"     변환기 도구(llvm-config-19, spirv-val)가 있는 환경을 여는 앞머리. 예: "distrobox enter gen-dev --"
#   --no-convert           3을 하지 않는다
#   -o 옵션, -i 키 파일    ssh·scp에 그대로 넘긴다
# 종료 코드: 0 = 모두 기준과 같음, 1 = 다른 것이 있음, 2 = 사용법 오류·준비 안 됨·접속 실패.
set -euo pipefail

readonly ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
readonly CONNECT_TIMEOUT=10
readonly KEEPALIVE=20

die() { echo "vv-new-build.sh: $*" >&2; exit 2; }
usage() { sed -n '/^# 사용법:/,/^# 종료 코드/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//' >&2; exit 2; }

kit="$ROOT/build/regkit.tgz"
out="$ROOT/build/new-build"
target="" check_dir="" convert=1
linux_run=() run_args=()
ssh_options=(-o "ConnectTimeout=$CONNECT_TIMEOUT" -o "ServerAliveInterval=$KEEPALIVE")
while (( $# > 0 )); do
    case $1 in
        --kit) kit=${2:?--kit needs a file}; shift 2 ;;
        --out) out=${2:?--out needs a folder}; shift 2 ;;
        --check) check_dir=${2:?--check needs a folder}; shift 2 ;;
        --assume-build) [[ ${2:-} =~ ^[0-9A-Za-z]+$ ]] || usage; run_args+=(--assume-build "$2"); shift 2 ;;
        --app) run_args+=(--app); shift ;;
        --linux-run) read -r -a linux_run <<<"${2:?--linux-run needs a command}"; shift 2 ;;
        --no-convert) convert=0; shift ;;
        -o|-i) ssh_options+=("$1" "${2:?$1 needs a value}"); shift 2 ;;
        -*) usage ;;
        *) [[ -z $target ]] || usage; target=$1; shift ;;
    esac
done

if [[ -z $check_dir ]]; then
    [[ $target == *@* ]] || usage
    [[ -f $kit ]] || die "$kit not found (make it on the macOS build machine: tests/metal/regkit.sh)"
    echo "== 1. VM에서 실행: $target"
    ssh "${ssh_options[@]}" "$target" 'rm -rf regkit && tar -xzf -' < "$kit" || die "cannot copy the kit to $target"
    status=0
    ssh "${ssh_options[@]}" "$target" "bash regkit/run.sh ${run_args[*]}" || status=$?
    (( status == 0 || status == 1 )) || die "the run on $target failed (exit code $status)"
    fetched=$(mktemp -d)
    trap 'rm -rf "$fetched"' EXIT
    ssh "${ssh_options[@]}" "$target" 'tar -czf - -C regkit out iface-base.txt iface-base.build' | tar -xzf - -C "$fetched" || die "cannot fetch the results"
    build=$(sed -n 's/^build=//p' "$fetched/out/info.txt")
    [[ $build =~ ^[0-9A-Za-z]+$ ]] || die "unexpected build number in the results"
    check_dir="$out/$build"
    rm -rf "$check_dir"; mkdir -p "$out"
    mv "$fetched/out" "$check_dir"; mv "$fetched"/iface-base.* "$check_dir/"
else
    [[ -z $target ]] || usage
fi
[[ -f $check_dir/info.txt && -f $check_dir/iface.txt ]] || die "$check_dir has no results"

different=0 reviews=0
differs() { echo "  다름: $*"; different=1; }
# 지원 중인 빌드에도 있는 차이(13의 _limits 64필드, 26의 새 필수 메서드)라 실패로 세지 않고, 새 빌드면 사람이 소스와 대조한다.
review() { echo "  확인할 것: $*"; reviews=$((reviews + 1)); }

echo "== 2. 인터페이스 비교 (기준 $(cat "$check_dir/iface-base.build"))"
python3 -I "$ROOT/tests/metal/iface-compare.py" "$check_dir/iface-base.txt" "$check_dir/iface.txt" > "$check_dir/iface-compare.txt"
grep -E "^_limits same|^bitcodeData|not available in target|must implement" "$check_dir/iface-compare.txt" | cut -c1-200 | sed 's/^/  /' || true
grep -q "^_limits same type encoding: True" "$check_dir/iface-compare.txt" || review "_limits 배치(번들의 VVMetalLimits.m이 받는 배치인지 확인)"
! grep -q "^bitcodeData in target: none" "$check_dir/iface-compare.txt" || differs "함수 객체에 bitcodeData가 없음"
! grep -E "not implemented by _MTLDevice: " "$check_dir/iface-compare.txt" | grep -qv ": none$" || differs "_MTLDevice가 구현하지 않은 장치 필수 메서드"
! grep -q "must implement" "$check_dir/iface-compare.txt" || review "번들의 객체가 새로 구현해야 할 수 있는 필수 메서드(번들 소스와 대조)"
echo "  전체: $check_dir/iface-compare.txt"

echo "== 3. 시험 셰이더 AIR 재변환"
if [[ ! -f $check_dir/regress.txt ]]; then
    differs "Metal 장치가 없어 3·4를 하지 못함(새 빌드는 디버그 번들과 --assume-build로 다시 실행)"
    exit 1
fi
if (( convert )); then
    status=0
    "${linux_run[@]}" "$ROOT/converter/run-dumps.sh" "$(realpath "$check_dir/air")" "$(realpath "$check_dir")/spirv" > "$check_dir/convert.txt" 2>&1 < /dev/null || status=$?
    (( status != 2 )) || { tail -3 "$check_dir/convert.txt" >&2; die "converter tools not ready (converter/build.sh, --linux-run, or --no-convert)"; }
    grep -E "^converted|^spirv-val:" "$check_dir/convert.txt" | sed 's/^/  /' || true
    read -r converted total < <(sed -nE 's/^converted ([0-9]+) of ([0-9]+).*/\1 \2/p' "$check_dir/convert.txt") || differs "변환 결과를 읽지 못함($check_dir/convert.txt)"
    [[ ${converted:-0} -gt 0 && ${converted:-0} == "${total:-}" && $status == 0 ]] || differs "변환 또는 spirv-val 실패($check_dir/convert.txt)"
else
    echo "  건너뜀(--no-convert)"
fi

echo "== 4. 회귀 비교"
passed=0
while IFS='|' read -r name expected; do
    [[ -n ${name// /} && $name != \#* ]] || continue
    name=${name// /}; expected=${expected# }
    line=$(grep -E "^$name \|" "$check_dir/regress.txt" || true)
    if [[ $line == *"| rc=0 |"* && $line == *"| $expected" ]]; then
        passed=$((passed + 1))
    else
        differs "$name: 기준 '$expected', 결과 '${line:-없음}'"
    fi
done < "$ROOT/tests/metal/regress-baseline.txt"
echo "  기준과 같음: $passed"
if grep -q '^app |' "$check_dir/regress.txt"; then
    grep '^app |' "$check_dir/regress.txt" | sed 's/^/  /'
    grep -qE '^app \| rc=0 .*device=Virtio GPU devices=1 .*compute=ok' "$check_dir/regress.txt" || differs "허용 목록으로 연 앱이 장치를 쓰지 못함"
fi
grep -q '^new_crash_reports=0$' "$check_dir/info.txt" || differs "시험 중 충돌 보고서($(grep '^new_crash' "$check_dir/info.txt" || echo 없음))"

if (( different )); then echo "RESULT $(sed -n 's/^build=//p' "$check_dir/info.txt"): 다른 것이 있음"; exit 1; fi
echo "RESULT $(sed -n 's/^build=//p' "$check_dir/info.txt"): 모두 기준과 같음 (인터페이스에서 확인할 것 $reviews)"
