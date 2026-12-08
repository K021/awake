#!/bin/bash
# awake pty 테스트 — «진짜 터미널» 아래에서만 드러나는 결함 계열.
#
# 배경: 2026-09-02 적대 리뷰가 BLOCKING 을 냈다. 잡 제어(set -m)로 Ctrl-C 를
# 고쳤더니 자식이 자기 프로세스 그룹을 갖게 됐고, bash 는 백그라운드 잡에
# 터미널 전경권을 주지 않으므로 자식이 «배경 프로세스 그룹»이 되어 터미널을
# 읽는 순간 SIGTTIN 으로 정지했다. 결과: `awake run cat`·`less`·`python3`·
# `ssh` 가 전부 멈추고 수면 차단 플래그가 켜진 채 영구 고착.
#
# 그런데 기존 테스트 18개는 전부 파이프로 stdin 을 줘서 이 계열을 «원리적으로»
# 잡을 수 없었다. 그래서 이 파일이 따로 있다.
#
# 실행: tests/pty.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AWAKE_ORIG_PATH="$PATH"   # (regressions.sh 주석 참조)
AWAKE="${AWAKE_BIN:-$ROOT/bin/awake}"
HARNESS="$ROOT/tests/pty-harness.py"

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"; printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq() { [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }
t()  { printf '\n\033[1m%s\033[0m\n' "$1"; }

run_case() {   # $1=시나리오 → 결과를 전역 R_* 로
  local tmp; tmp="$(mktemp -d)"
  export HOME="$tmp/home"; mkdir -p "$HOME"   # ⚠ HOME 격리 (regressions.sh 주석 참조)
  # ⚠ sudo 차단 — 안전을 «주입점»에 맡기면 안 된다. 주입점은 대상 바이너리가
  #   «협조할 때만» 작동한다. 구버전(371398d)은 uninstall 에서 $SUDO 가 아니라
  #   리터럴 `sudo` 로 `rm -f /etc/sudoers.d/awake` 를 실행한다 — AWAKE_SUDO="" 로
  #   껐다고 믿은 것이 안 꺼진다. 회귀 스위트는 uninstall 을 네 곳에서 부르므로,
  #   README 가 시키는 구버전 대조는 «사용자의 진짜 sudoers 규칙 삭제»를 네 번
  #   시도한다(살아남은 이유는 sudo 가 비밀번호를 요구했기 때문이지 하네스가
  #   막아서가 아니다). 그래서 환경 자체로 막는다.
  #   ⚠ 한계: /usr/bin/sudo 를 «절대경로»로 부르는 바이너리는 이걸로 못 막는다.
  mkdir -p "$tmp/shadow"
  printf '#!/bin/bash\nprintf "awake tests: sudo 는 하네스가 차단합니다\\n" >&2\nexit 1\n' >"$tmp/shadow/sudo"
  chmod +x "$tmp/shadow/sudo"
  PATH="$tmp/shadow:$AWAKE_ORIG_PATH"; export PATH
  # ⚠ 알림도 «주입»해야 한다 — BIN_OSASCRIPT 는 절대경로 기본값이라 PATH
  #   그림자로 못 막는다. 안 하면 스위트가 사용자 화면에 진짜 배너를 띄운다.
  export AWAKE_OSASCRIPT="$ROOT/tests/fake-osascript" FAKE_OSA_LOG="$tmp/osa.log"
  local out
  out="$(python3 "$HARNESS" "$AWAKE" "$tmp/state" "$tmp/flag" "$1" 2>/dev/null)"
  R_STOPPED="$(printf '%s\n' "$out" | awk -F= '/^CHILD_STOPPED=/{print $2}')"
  R_SAMEPG="$(printf '%s\n' "$out" | awk -F= '/^CHILD_SAME_PGID=/{print $2}')"
  R_COUNT="$(printf '%s\n' "$out" | awk -F= '/^CHILD_COUNT=/{print $2}')"
  R_FLAG="$(printf '%s\n' "$out" | awk -F= '/^FLAG_DURING=/{print $2}')"
  R_ECHO="$(printf '%s\n' "$out" | awk -F= '/^ECHO_ONLY=/{print $2}')"
  R_GOT="$(printf '%s\n' "$out" | awk -F= '/^SAW_GOT=/{print $2}')"
  R_FLAG_AFTER="$(printf '%s\n' "$out" | awk -F= '/^FLAG_AFTER=/{print $2}')"
  R_INT="$(printf '%s\n' "$out" | awk -F= '/^INT_EXITED=/{print $2}')"
  R_ALIVE="$(printf '%s\n' "$out" | awk -F= '/^CHILD_ALIVE_AFTER_INT=/{print $2}')"
  R_JOB_ALIVE="$(printf '%s\n' "$out" | awk -F= '/^JOB_ALIVE_AFTER_CTRLC=/{print $2}')"
  R_JOB_INT="$(printf '%s\n' "$out" | awk -F= '/^JOB_GOT_INT=/{print $2}')"
  R_ELAPSED="$(printf '%s\n' "$out" | awk -F= '/^ELAPSED=/{print $2}')"
  rm -rf "$tmp"
}

# ═════════════════════════════════════════════════════════════════════════════
t "P1 [BLOCKING·3차] 터미널 아래에서 자식이 정지하지 않는다 (SIGTTIN)"
run_case cat
eq "자식이 하나 뜬다"                    "1"   "$R_COUNT"
eq "자식이 T(stopped) 가 아니다"          "no"  "$R_STOPPED"
eq "자식이 부모와 같은 프로세스 그룹이다"  "yes" "$R_SAMEPG"
eq "실행 중 플래그는 1"                   "1"   "$R_FLAG"

# ═════════════════════════════════════════════════════════════════════════════
t "P2 터미널 입력이 «에코만» 되지 않고 실제로 자식에게 전달된다"
run_case cat
eq "입력이 자식에게 처리된다 (에코만이 아님)"  "no" "$R_ECHO"

# ═════════════════════════════════════════════════════════════════════════════
t "P3 /dev/tty 를 직접 읽는 명령이 동작한다 (ssh·sudo 비번 프롬프트 경로)"
run_case readtty
eq "자식이 정지하지 않는다"        "no"  "$R_STOPPED"
eq "/dev/tty 읽기가 성공한다"      "yes" "$R_GOT"

# ═════════════════════════════════════════════════════════════════════════════
t "P4 터미널에서 Ctrl-C(INT) 가 작업을 멈추고 플래그를 해제한다"
run_case interrupt
eq "자식이 정지 상태가 아니다"      "no"  "$R_STOPPED"
eq "INT 로 awake 가 종료한다"       "yes" "$R_INT"
eq "INT 후 자식이 남지 않는다"      "no"  "$R_ALIVE"
eq "INT 후 플래그가 해제된다"       "0"   "$R_FLAG_AFTER"

# ═════════════════════════════════════════════════════════════════════════════
t "P5 [MAJOR·방향리뷰] 터미널에서 kill(TERM) 이 «즉시» 처리된다"
# 원인: SIGTTIN 을 고치려고 tty 일 때 자식을 «전경»으로 돌렸더니, bash 가
#       전경 자식이 끝날 때까지 트랩을 미뤘다 → TERM 후 6.7초(sleep 의 남은
#       시간 전부) 동안 수면 차단이 안 풀렸다. 파이프 경로는 0.1초였다.
# 이 셀이 비어 있어서 «방금 고친 버그는 덮고 그 수정이 깨뜨린 성질은 안 덮는»
# 상태였다. 같은 커밋에 넣는다.
run_case term
eq "TERM 으로 awake 가 종료한다"     "yes" "$R_INT"
awk -v e="$R_ELAPSED" 'BEGIN{exit !(e<3)}' \
  && ok "TERM 이 3초 안에 처리된다 (${R_ELAPSED}초)" \
  || no "TERM 이 3초 안에 처리된다" "3초 미만" "${R_ELAPSED}초"
eq "TERM 후 자식이 남지 않는다"      "no"  "$R_ALIVE"
eq "TERM 후 플래그가 해제된다"       "0"   "$R_FLAG_AFTER"

# ═════════════════════════════════════════════════════════════════════════════
t "P6 [MAJOR·방향리뷰] 터미널 창을 닫아도(HUP) 즉시 정리된다"
run_case hup
eq "HUP 으로 awake 가 종료한다"      "yes" "$R_INT"
awk -v e="$R_ELAPSED" 'BEGIN{exit !(e<3)}' \
  && ok "HUP 이 3초 안에 처리된다 (${R_ELAPSED}초)" \
  || no "HUP 이 3초 안에 처리된다" "3초 미만" "${R_ELAPSED}초"
eq "HUP 후 자식이 남지 않는다"       "no"  "$R_ALIVE"
eq "HUP 후 플래그가 해제된다"        "0"   "$R_FLAG_AFTER"

# ═════════════════════════════════════════════════════════════════════════════
t "P7 [BLOCKING·4R] 진짜 Ctrl-C 가 «작업에» 닿는다 (셸이 세션 리더인 형태)"
# 4R 리뷰 지적: P1~P6 은 pty.fork() 로 awake 를 «세션 리더»로 만든다. 그러면
# awake 가 exit 할 때 커널이 전경 그룹에 SIGHUP 을 쏘고, 자식은 «SIGINT 가
# 전달돼서»가 아니라 그 SIGHUP 으로 죽는다 — 시그널 전달이 깨져 있어도 초록.
# 실제 터미널은 «셸»이 세션 리더다. 그 형태로 «작업이 INT 를 받았는가»를
# 직접 단언한다. (실측: trap - INT QUIT 는 no-op 이었고 자식이 INT 를 영구
#  무시했다 — awake 는 플래그를 내리고 나가는데 작업은 계속 돌았다.)
run_case interactive
eq "실행 중 플래그는 1"                    "1"   "$R_FLAG"
eq "작업이 «SIGINT 를 실제로 받았다»"       "yes" "$R_JOB_INT"
eq "Ctrl-C 후 작업이 살아남지 않는다"       "no"  "$R_JOB_ALIVE"
eq "Ctrl-C 후 플래그가 해제된다"            "0"   "$R_FLAG_AFTER"

# ═════════════════════════════════════════════════════════════════════════════
printf '\n────────────────────────────\n'
printf 'pty 테스트 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
