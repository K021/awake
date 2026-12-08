#!/bin/bash
# 6차 리뷰(실사용 여정) 발견의 오라클.
#
# ⚠ 수리 «전»에 썼다. 리뷰어가 밟은 여정을 그대로 옮겼고, 각 항목은 수리 전
#    코드에서 실제로 FAIL 함을 확인했다.
#
# 이 라운드가 드러낸 것
# ---------------------
# 1~5차는 «코드가 옳은 일을 하는가»를 다졌다. 그건 대체로 잘 돼 있었다.
# 남은 결함은 거의 전부 «옳은 일을 한 뒤 사용자에게 무엇을 말하는가»에 있다:
#   · 틀린 원인 단정 — 상태 디렉토리에 못 쓰는 것을 「다른 프로세스가 락을 쥠」이라 함
#   · 지킬 수 없는 약속 — 배터리 5%에서 "2시간 뒤 자동 해제"라 하고 60초 만에 취소
#   · 사건의 흔적 소거 — 가드가 리스를 «지워서» 살아있는 작업이 status 에서 사라짐
#   · 조용한 무시 — 문서가 광고하는 주입점이 말없이 무효가 됨
#
# 이 계열은 유닛 테스트가 원리적으로 못 잡는다. 「명령이 성공했는가」가 아니라
# 「사용자가 다음에 무엇을 할 수 있는가」를 재야 하기 때문이다.
#
# 실행: tests/gate6.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AWAKE_ORIG_PATH="$PATH"
AWAKE="${AWAKE_BIN:-$ROOT/bin/awake}"

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"
       printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq()  { [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) no "$1" "«$3» 포함" "[$(printf '%s' "$2" | tr '\n' '|' | cut -c1-160)]" ;; esac; }
lacks(){ case "$2" in *"$3"*) no "$1" "«$3» 없음" "[$(printf '%s' "$2" | tr '\n' '|' | cut -c1-160)]" ;; *) ok "$1" ;; esac; }
t()   { printf '\n\033[1m%s\033[0m\n' "$1"; }

setup() {
  TMP="$(mktemp -d)"
  export HOME="$TMP/home"; mkdir -p "$HOME" "$TMP/shadow"
  printf '#!/bin/bash\nexit 1\n' >"$TMP/shadow/sudo"; chmod +x "$TMP/shadow/sudo"
  PATH="$TMP/shadow:$AWAKE_ORIG_PATH"; export PATH
  printf '0\n' >"$TMP/flag"
  export FAKE_PMSET_STATE="$TMP/flag" AWAKE_PMSET="$ROOT/tests/fake-pmset" AWAKE_SUDO="" \
         AWAKE_STATE_DIR="$TMP/state" AWAKE_OSASCRIPT="$ROOT/tests/fake-osascript" \
         FAKE_OSA_LOG="$TMP/osa.log" AWAKE_AGENT_PLIST="$TMP/agent.plist" \
         AWAKE_LAUNCHCTL="$ROOT/tests/fake-launchctl" AWAKE_LOCK_TIMEOUT=2
  unset FAKE_PMSET_SOURCE FAKE_PMSET_BATT FAKE_PMSET_FAIL_ON 2>/dev/null || true
}
teardown() { chmod -R u+w "$TMP" 2>/dev/null || true; rm -rf "$TMP"; PATH="$AWAKE_ORIG_PATH"; }
flag() { tr -d '[:space:]' <"$FAKE_PMSET_STATE"; }

# ═══════════════════════════════════════════════════════════════════════════
t "J1 BLOCKING — 상태 디렉토리에 못 쓰면 «원인»을 맞게 말하고 «탈출구»를 준다"
# 여정: 밤새 에이전트를 돌리다 로그가 디스크를 채운다. 아침에 off 를 치면
#       「다른 awake 프로세스가 락을 붙잡고 있습니다」라고 한다 — 그런 프로세스는
#       없다. force-off 도 같은 말로 실패한다. 워치독도 같은 락에서 막힌다.
#       유효한 유일한 복구(sudo pmset -a disablesleep 0)는 어떤 메시지에도 없다.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  eq "사전조건: 플래그가 켜졌다" "1" "$(flag)"
  chmod 500 "$AWAKE_STATE_DIR"
  err="$("$AWAKE" off 2>&1 >/dev/null || true)"
  lacks "락 경합이라고 «단정»하지 않는다"      "$err" "다른 awake 프로세스가 락을"
  has   "쓰기 불가를 원인으로 지목한다"        "$err" "상태 디렉토리"
  has   "수동 복구 명령을 준다"                "$err" "pmset -a disablesleep 0"
  err2="$("$AWAKE" force-off 2>&1 >/dev/null || true)"
  has   "force-off 도 같은 탈출구를 준다"      "$err2" "pmset -a disablesleep 0"
  chmod 700 "$AWAKE_STATE_DIR"
teardown

t "J1b BLOCKING — run 은 «명령을 실행하지 않았음»을 알린다 (raw mkdir 오류로 죽지 않는다)"
# CI/Makefile 에 awake run 을 감싼 사람은 raw 오류를 「내 빌드가 실패했다」로 읽는다.
setup
  mkdir -p "$AWAKE_STATE_DIR"; chmod 500 "$AWAKE_STATE_DIR"
  out="$("$AWAKE" run /bin/echo HELLO 2>&1 || true)"
  has   "awake 이름으로 말한다"                "$out" "awake:"
  has   "명령을 실행하지 않았음을 밝힌다"       "$out" "실행하지 않"
  lacks "사용자 명령이 실행되지 않았다"         "$out" "HELLO"
  chmod 700 "$AWAKE_STATE_DIR"
teardown

t "J1c BLOCKING — 락이 «진짜로» 막혔을 때도 막다른 길이 아니다"
# 쓰기는 되는데 락만 걸린 경우(잔재 파일·진짜 경합). 예전에는 「다른 awake
# 프로세스가 락을 붙잡고 있습니다」로 끝나 사용자가 할 수 있는 게 없었다.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  rm -rf "$AWAKE_STATE_DIR/.lock"
  : >"$AWAKE_STATE_DIR/.lock"          # 디렉토리 자리에 «파일» → mkdir 이 영원히 실패
  err="$("$AWAKE" off 2>&1 >/dev/null || true)"
  has "락 잔재를 치우는 법을 알려준다" "$err" "rm -rf"
  has "최후 수단도 함께 준다"          "$err" "pmset -a disablesleep 0"
  rm -f "$AWAKE_STATE_DIR/.lock"
teardown

t "J1 대조군 — 정상 상태에서는 off 가 그대로 동작한다"
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  "$AWAKE" off >/dev/null 2>&1
  eq "정상 해제" "0" "$(flag)"
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "J2 MAJOR — 배터리 임계값 «아래»에서 지킬 수 없는 약속을 하지 않는다"
# 여정: 배터리 5%, 어댑터 없음. on 2h → "2시간 뒤 자동 해제" 를 보고 뚜껑을 닫는다.
#       배터리 가드는 «워치독에만» 있어 60초 안에 취소한다. 알림은 뜨지만 뚜껑이
#       닫혀 있어 못 본다. 사용자는 2시간을 약속받고 1분을 받는다.
setup
  export FAKE_PMSET_SOURCE="Battery Power" FAKE_PMSET_BATT=5
  err="$("$AWAKE" on 2h 2>&1 >/dev/null || true)"
  has "획득 «전»에 배터리를 경고한다" "$err" "배터리"
  err2="$("$AWAKE" run /bin/true 2>&1 >/dev/null || true)"
  has "run 도 같은 경고를 한다"       "$err2" "배터리"
  out="$("$AWAKE" status 2>&1 || true)"
  has "status 도 곧 해제됨을 알린다"  "$out" "곧 해제"
teardown
t "J2 대조군 — 임계값 위나 AC 전원에서는 «경고하지 않는다» (경고 폭탄 금지)"
setup
  export FAKE_PMSET_SOURCE="AC Power" FAKE_PMSET_BATT=5
  err="$("$AWAKE" on 2h 2>&1 >/dev/null || true)"
  lacks "AC 전원이면 배터리 경고 없음" "$err" "배터리"
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "J3 MAJOR — 가드가 리스를 «버렸다»는 사실이 status 에 남는다"
# 여정: run 으로 밤샘 작업. 새벽에 배터리 가드 발화. 아침에 status 는 「꺼짐 —
#       정상 수면 / 활성 리스 0개」로 «완벽하게 깨끗»하다. 사용자는 "아무것도
#       안 돌고 있네" 라고 읽고 뚜껑을 닫는다. 작업은 아직 살아 있고 보호는 없다.
#       가드가 리스를 «지우기» 때문에 기존 ⚠모순(flag=0 && live>0)은 발화 불가다.
setup
  "$AWAKE" on 4h >/dev/null 2>&1
  export FAKE_PMSET_SOURCE="Battery Power" FAKE_PMSET_BATT=5
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "사전조건: 가드가 실제로 해제했다" "0" "$(flag)"
  out="$("$AWAKE" status 2>&1 || true)"
  has "강제 해제가 있었음을 표면화한다" "$out" "배터리 가드"
teardown
t "J3 대조군 — 아무 일도 없었으면 그 줄이 «없다»"
setup
  "$AWAKE" on 4h >/dev/null 2>&1
  "$AWAKE" _watchdog >/dev/null 2>&1
  out="$("$AWAKE" status 2>&1 || true)"
  lacks "평상시엔 강제 해제 줄이 없다" "$out" "배터리 가드"
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "J4 MAJOR — ★권장 경로인 run 도 워치독 미등록을 경고한다"
# on 은 경고하는데 run 은 안 한다. 하필 워치독이 «유일한» 복구 수단인 경로가 run 이다
# (run 리스는 pid 결속이라, SIGKILL 되면 워치독 말고는 아무도 플래그를 못 내린다).
setup
  export FAKE_LAUNCHCTL_REGISTERED=0
  err_on="$("$AWAKE" on 1h 2>&1 >/dev/null || true)"
  has "대조: on 은 경고한다" "$err_on" "워치독"
  "$AWAKE" off >/dev/null 2>&1
  err_run="$("$AWAKE" run /bin/true 2>&1 >/dev/null || true)"
  has "run 도 경고한다"      "$err_run" "워치독"
teardown

t "J5 MAJOR — 「리스는 없는데 켜져 있다」는 고아 상태에 status 가 ⚠ 를 붙인다"
# 비정상 종료 후의 모습이다. 지금은 정상일 때와 «똑같이» 보여서 신호가 안 된다.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  rm -f "$AWAKE_STATE_DIR"/leases/*
  out="$("$AWAKE" status 2>&1 || true)"
  has "고아 상태를 경고한다"        "$out" "⚠"
  has "무엇을 하라고 알려준다"      "$out" "awake off"
teardown
t "J5 대조군 — 리스가 살아있는 정상 상태에는 ⚠ 가 없다"
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  out="$("$AWAKE" status 2>&1 || true)"
  lacks "정상 상태엔 경고 없음" "$out" "⚠"
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "J6 MAJOR — 주입점이 «조용히» 무시되지 않는다"
# 문서는 AWAKE_PMSET 을 "테스트에서 가짜 pmset 주입용" 이라고 무조건 광고한다.
# 실제로는 AWAKE_SUDO 를 함께 오버라이드해야만 반영되고, 아니면 말없이
# /usr/bin/pmset 으로 굳는다 — 문서를 따라 한 사람이 «실제» 전원 설정을 바꾼다.
# 이 저장소는 「문서가 시킨 명령이 독자의 실제 시스템을 건드린」 사고가 두 건 있다.
setup
  # ⚠ status 를 쓰면 AWAKE_SUDO 를 뺀 상태라 «진짜» /usr/bin/pmset 과 sudo -n -l 을
  #   부른다(읽기 전용이지만 원칙 위반이고, 6R 게이트가 지적했다). 경고는 시작
  #   시점에 나오므로 아무 시스템 명령도 안 부르는 -v 로 잰다.
  err="$(env -u AWAKE_SUDO AWAKE_PMSET="$ROOT/tests/fake-pmset" \
          AWAKE_STATE_DIR="$AWAKE_STATE_DIR" HOME="$HOME" \
          "$AWAKE" -v 2>&1 >/dev/null || true)"
  has "무시했음을 stderr 로 알린다" "$err" "무시"
teardown
t "J6 대조군 — 정상적으로 주입될 때는 «경고하지 않는다»"
setup
  err="$("$AWAKE" -v 2>&1 >/dev/null || true)"
  lacks "주입이 먹을 때는 조용하다" "$err" "무시"
teardown

printf '\n────────────────────────────\n'
printf '6R 여정 오라클 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
