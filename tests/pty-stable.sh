#!/bin/bash
# pty 하네스 «측정 시점» 오라클 — 5R BLOCKING-2.
#
# 무엇이 문제였나 (5R 정확성 리뷰 실측)
# --------------------------------------
# P7 「Ctrl-C 후 플래그가 해제된다」가 무작위로 빨간색이 됐다. 그런데 «제품»은
# 정상이었다 — 조금만 더 기다리면 항상 0 이 된다. 원인은 하네스의 측정 시점이다:
#
#     하네스는 «작업이 죽는 순간» 루프를 break 하고 곧바로 플래그를 읽는다.
#     그 시점의 awake 는 아직 run_signal → run_cleanup(락 획득 → flag_set 0,
#     pmset fork) 중이다. 계약은 「awake 가 나갈 때 플래그가 내려가 있다」이므로
#     재야 할 시점은 «작업 사망»이 아니라 «awake 종료»다.
#
# 왜 BLOCKING 이었나: run-all.sh 는 set -e 라 pty 에서 죽으면 그 뒤 스위트가
# «아예 안 돈다» — 「전부 초록」이 무작위로 거짓이 된다. 게다가 P7 은 4R BLOCKING
# 수정의 유일한 인증 오라클이다. 무작위로 빨간 오라클은 아무것도 인증하지 못하고,
# 다음 라운드에서 「원래 flaky 함」으로 진짜 회귀를 넘기게 된다.
#
# 왜 «부하»가 아니라 «지연 주입»인가
# ----------------------------------
# 처음엔 CPU 부하로 재현하려 했다. 그건 오라클이 될 수 없었다 —
#   · 기계 상태에 따라 되기도 안 되기도 했다(같은 스크립트가 10/10 통과 →
#     이어서 9/10 실패). 「지금 통과」하는 오라클은 착수 자체가 거부된다.
#   · 부하 프로세스가 누수됐다(실측: yes 12개가 30분간 CPU 를 태우고 있었다).
# 그래서 fake-pmset 에 «해제할 때만» 걸리는 지연을 주입해 경쟁을 강제한다.
# 100% 재현되고 부작용이 없다.
#   ⚠ 지연을 «켜기»에도 걸면 셋업이 무너져, 재려던 경쟁이 아니라 「플래그가
#     애초에 안 켜짐」을 재게 된다 — 실측으로 3회 전부 위양성 통과가 나왔다.
#     그래서 FAKE_PMSET_DELAY_WHEN=0 으로 좁힌다. 아래 사전조건 단언이 그 방어다.
#
# 실행: tests/pty-stable.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AWAKE="${AWAKE_BIN:-$ROOT/bin/awake}"
AWAKE_ORIG_PATH="$PATH"   # setup 이 매번 prepend 해도 PATH 가 자라지 않도록

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"
       printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq() { [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }
t()  { printf '\n\033[1m%s\033[0m\n' "$1"; }

# 한 판 돌리고 KEY=VALUE 를 변수로 받는다
run_case() {
  TMP="$(mktemp -d)"
  # ⚠ 이 스위트도 다른 스위트와 «같은» 격리를 걸어야 한다. 6R 게이트 실측:
  #   하네스 오라클이 손목록만 봐서 여기가 목록 «밖»이었고, 그래서 진짜
  #   /bin/launchctl 과 리뷰어의 «진짜 홈»의 LaunchAgent 경로를 겨누고 있었다.
  export HOME="$TMP/home"; mkdir -p "$HOME" "$TMP/shadow"
  printf '#!/bin/bash\nprintf "awake tests: sudo 는 하네스가 차단합니다\\n" >&2\nexit 1\n' >"$TMP/shadow/sudo"
  chmod +x "$TMP/shadow/sudo"
  PATH="$TMP/shadow:$AWAKE_ORIG_PATH"; export PATH
  export AWAKE_AGENT_PLIST="$TMP/agent.plist" AWAKE_LAUNCHCTL="$ROOT/tests/fake-launchctl"
  local out
  # ⚠ 알림 주입 — 안 하면 하네스가 사용자 화면에 진짜 배너를 띄운다
  out="$(env AWAKE_OSASCRIPT="$ROOT/tests/fake-osascript" FAKE_OSA_LOG="$TMP/osa.log" \
         "$@" python3 "$ROOT/tests/pty-harness.py" \
         "$AWAKE" "$TMP/state" "$TMP/flag" interactive 2>/dev/null || true)"
  R_DURING="$(printf '%s\n' "$out" | sed -n 's/^FLAG_DURING=//p')"
  R_AFTER="$(printf '%s\n'  "$out" | sed -n 's/^FLAG_AFTER=//p')"
  R_ALIVE="$(printf '%s\n'  "$out" | sed -n 's/^JOB_ALIVE_AFTER_CTRLC=//p')"
  R_EXITED="$(printf '%s\n' "$out" | sed -n 's/^AWAKE_EXITED=//p')"
  rm -rf "$TMP"; PATH="$AWAKE_ORIG_PATH"
}

t "S1 해제가 «느려도» 하네스는 awake 가 나간 뒤에 읽는다 (2초 지연 주입)"
run_case FAKE_PMSET_DELAY=2 FAKE_PMSET_DELAY_WHEN=0
# ⚠ 사전조건 — 이게 깨지면 「통과」는 의미가 없다(측정 실패이지 성공이 아니다).
eq "사전조건: 실행 중 플래그가 켜져 있었다" "1"  "$R_DURING"
eq "사전조건: 작업이 Ctrl-C 로 죽었다"      "no" "$R_ALIVE"
eq "awake 가 «실제로» 종료된 뒤에 읽는다" "yes" "$R_EXITED"
eq "해제가 2초 걸려도 플래그 0 으로 관측된다" "0" "$R_AFTER"

t "S2 대조군 — 지연이 없을 때도 그대로 동작한다 (과잉 대기·행 금지)"
start=$(date +%s)
run_case AWAKE_PTY_NOOP=1
el=$(( $(date +%s) - start ))
eq "사전조건: 실행 중 플래그가 켜져 있었다" "1"  "$R_DURING"
eq "작업이 죽고 플래그가 해제된다"          "0"  "$R_AFTER"
[ "$el" -lt 30 ] && ok "한 판이 30초 안에 끝난다 (${el}초)" \
                 || no "한 판이 30초 안에 끝난다" "30초 미만" "${el}초"

printf '\n────────────────────────────\n'
printf 'pty 측정시점 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
