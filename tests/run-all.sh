#!/bin/bash
# 전체 테스트 실행.
#
# 각 스위트가 «실제로 낸» 통과 수를 tests/.counts 에 기록한다. tests/docs.sh 가
# 그 파일과 README 의 주장을 대조한다 — 사람이 세어 옮겨 적으면 반드시 낡기
# 때문이다(실측: README 가 304케이스·pty 19·coverage 127 을 주장하는 동안 실제는
# 338·23·143 이었고, 같은 문서 안에서 「23건 실패」와 「53건 실패」가 충돌했다).
set -e
R="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COUNTS="$R/.counts"
# ⚠ 예전에는 스위트마다 이 파일에 append 했다. 두 세션이 동시에 돌리면 줄이
#   뒤섞여 docs.sh 가 «거짓 초록»을 냈다(7R 실측: 실제로 그 상태가 발견됐다).
#   그래서 한 런의 결과를 모아 «마지막에 한 번» 쓴다 — 겹쳐도 온전한 한 벌만 남는다.
COUNTS_ACC=""

# 스위트를 돌리고 마지막 「통과 N · 실패 M」 줄에서 N 을 뽑아 기록한다.
run_suite() {
  local key="$1" file="$2" out rc=0
  out="$(bash "$R/$file" 2>&1)" || rc=$?
  printf '%s\n' "$out"
  COUNTS_ACC="$COUNTS_ACC$(printf '%s=%s\n' "$key" \
    "$(printf '%s\n' "$out" | awk '/통과 [0-9]+ · 실패/ {for (i = 1; i <= NF; i++) if ($i == "통과") n = $(i+1)} END {print n+0}')")
"
  return $rc
}

run_suite core        test.sh
run_suite regressions regressions.sh
run_suite coverage    coverage.sh
run_suite pty         pty.sh
run_suite sudo        sudo.sh
run_suite gate4r      gate4r.sh
run_suite gate5r      gate5r.sh
run_suite ptystable   pty-stable.sh
run_suite gate5t      gate5t.sh
run_suite gate5c      gate5c.sh
run_suite gate6       gate6.sh
run_suite gate6b      gate6b.sh
run_suite gate7       gate7.sh
run_suite gate7b      gate7b.sh
run_suite gate7c      gate7c.sh

printf '%s' "$COUNTS_ACC" >"$COUNTS"   # 한 번에 — 동시 실행이 섞이지 않는다

bash "$R/mutation.sh"
bash "$R/harness.sh"
bash "$R/docs.sh"
