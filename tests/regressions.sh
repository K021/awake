#!/bin/bash
# awake 회귀 테스트 — 2026-08-28 적대적 리뷰가 찾아낸 결함 각각에 대한 재발 방지.
#
# 기존 tests/test.sh 31케이스는 아래 결함을 «하나도» 잡지 못했다.
# 그래서 이 파일이 따로 있다. 각 테스트는 리뷰 발견 ID로 이름 붙였다.
#
# 실행: tests/regressions.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AWAKE_ORIG_PATH="$PATH"   # setup 이 매번 prepend 해도 PATH 가 자라지 않도록 원본을 1회 캡처
AWAKE="${AWAKE_BIN:-$ROOT/bin/awake}"
FAKE="$ROOT/tests/fake-pmset"

PASS=0; FAIL=0

setup() {
  TMP="$(mktemp -d)"
  # ⚠ HOME 격리 — 이 스위트는 «임의의 바이너리»를 겨눌 수 있다(AWAKE_BIN).
  #   구버전 awake 는 AWAKE_AGENT_PLIST 주입을 무시하고 $HOME 을 하드코딩해서,
  #   격리가 없으면 README 가 시키는 대조 명령이 «독자의 실제 ~/Library/LaunchAgents»
  #   에 LaunchAgent 를 만든다(실측: /tmp/old-awake 를 가리키는 plist 가 남아 있었다).
  export HOME="$TMP/home"; mkdir -p "$HOME"
  # ⚠ sudo 차단 — 안전을 «주입점»에 맡기면 안 된다. 주입점은 대상 바이너리가
  #   «협조할 때만» 작동한다. 구버전(371398d)은 uninstall 에서 $SUDO 가 아니라
  #   리터럴 `sudo` 로 `rm -f /etc/sudoers.d/awake` 를 실행한다 — AWAKE_SUDO="" 로
  #   껐다고 믿은 것이 안 꺼진다. 회귀 스위트는 uninstall 을 네 곳에서 부르므로,
  #   README 가 시키는 구버전 대조는 «사용자의 진짜 sudoers 규칙 삭제»를 네 번
  #   시도한다(살아남은 이유는 sudo 가 비밀번호를 요구했기 때문이지 하네스가
  #   막아서가 아니다). 그래서 환경 자체로 막는다.
  #   ⚠ 한계: /usr/bin/sudo 를 «절대경로»로 부르는 바이너리는 이걸로 못 막는다.
  mkdir -p "$TMP/shadow"
  printf '#!/bin/bash\nprintf "awake tests: sudo 는 하네스가 차단합니다\\n" >&2\nexit 1\n' >"$TMP/shadow/sudo"
  chmod +x "$TMP/shadow/sudo"
  PATH="$TMP/shadow:$AWAKE_ORIG_PATH"; export PATH
  # ⚠ 알림도 «주입»해야 한다 — BIN_OSASCRIPT 는 절대경로 기본값이라 PATH
  #   그림자로 못 막는다. 안 하면 스위트가 사용자 화면에 진짜 배너를 띄운다.
  export AWAKE_OSASCRIPT="$ROOT/tests/fake-osascript" FAKE_OSA_LOG="$TMP/osa.log"
  export FAKE_PMSET_STATE="$TMP/flag"
  export FAKE_PMSET_BATT=100
  export FAKE_PMSET_SOURCE="AC Power"
  export AWAKE_PMSET="$FAKE"
  export AWAKE_SUDO=""
  export AWAKE_STATE_DIR="$TMP/state"
  export AWAKE_DEFAULT_DURATION="4h"
  export AWAKE_MIN_BATTERY=15
  export AWAKE_SUDOERS_DIR="$TMP"
  export AWAKE_SUDOERS_PATH="$TMP/sudoers-awake"
  export AWAKE_AGENT_LABEL="com.test.awake.nonexistent"
  export AWAKE_AGENT_PLIST="$TMP/agent.plist"
  # ⚠ 테스트마다 «모든» 오버라이드를 초기화한다. 하나라도 새면 앞 테스트의
  #   설정이 뒤 테스트를 조용히 오염시킨다(실측: AWAKE_RUN_MAX_SECS=48h 누수로
  #   무관한 테스트 2건이 깨졌다).
  unset FAKE_PMSET_FAIL_ON FAKE_PMSET_DELAY FAKE_PMSET_NO_BATTERY \
        FAKE_PMSET_PAD FAKE_PMSET_G_FILE FAKE_PMSET_BATT_FILE \
        AWAKE_RUN_MAX_SECS AWAKE_LOCK_TIMEOUT AWAKE_LOCK_STALE \
        AWAKE_AMPH_TIMEOUT AWAKE_AMPH_TTL 2>/dev/null || true
  printf '0\n' >"$FAKE_PMSET_STATE"
}
teardown() { rm -rf "$TMP"; }

flag()   { tr -d '[:space:]' <"$FAKE_PMSET_STATE"; }
owned()  { [ -e "$AWAKE_STATE_DIR/owned-by-awake" ]; }
leases() { ls "$AWAKE_STATE_DIR/leases" 2>/dev/null | grep -cv '^\.tmp\.' | tr -d ' '; }

ok() { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"; printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq() { [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }
has(){ case "$2" in *"$3"*) ok "$1" ;; *) no "$1" "$3 포함" "$2" ;; esac; }
t()  { printf '\n\033[1m%s\033[0m\n' "$1"; }

# ═════════════════════════════════════════════════════════════════════════════
t "R1 [BLOCKING] uninstall 이 플래그를 실제로 내린다 (거짓 보고 금지)"
# 원인: `"$PMSET" >/dev/null 2>&1 && sudo "$PMSET" ...` 에서 인자 없는 pmset 이
#       rc=1 이라 && 가 단락 → 리셋이 한 번도 실행되지 않는데 "해제했습니다" 출력.
# 영향: 도구를 지우는 순간 맥이 영구히 안 잠드는 상태로 고정 + 회수 수단 전멸.
setup
  "$AWAKE" on 2h >/dev/null 2>&1
  eq "사전조건: on 으로 플래그가 켜진다"        "1" "$(flag)"
  out="$("$AWAKE" uninstall 2>&1)"
  eq "uninstall 후 플래그가 실제로 0이다"       "0" "$(flag)"
  owned && no "uninstall 후 소유권 마커가 없다" "없음" "존재" || ok "uninstall 후 소유권 마커가 없다"
  case "$out" in *"해제했습니다"*) ok "성공 시에만 해제 메시지를 낸다" ;;
                 *) no "성공 시에만 해제 메시지를 낸다" "해제했습니다" "$out" ;; esac
teardown

t "R1b [BLOCKING] 해제에 실패하면 거짓말하지 않고 경고한다"
setup
  "$AWAKE" on 2h >/dev/null 2>&1
  export FAKE_PMSET_FAIL_ON=0          # disablesleep 0 만 실패
  out="$("$AWAKE" uninstall 2>&1)"
  eq "실패 시 플래그는 1로 남는다"              "1" "$(flag)"
  case "$out" in *"실패"*) ok "실패를 사용자에게 알린다" ;;
                 *) no "실패를 사용자에게 알린다" "실패 문구" "$out" ;; esac
  case "$out" in *"sudo pmset -a disablesleep 0"*) ok "수동 복구 방법을 안내한다" ;;
                 *) no "수동 복구 방법을 안내한다" "수동 명령 안내" "$out" ;; esac
  owned && ok "실패 시 소유권 마커를 «남긴다» (다음에 끌 수 있도록)" \
         || no "실패 시 소유권 마커를 «남긴다»" "존재" "없음"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R2 [BLOCKING] 손상된 리스는 fail-closed (빈 파일이 불멸 리스가 되면 안 됨)"
# 원인: pid/expires 가 모두 비면 두 검사를 건너뛰고 return 0 (살아있음).
# 영향: lease_new 중 크래시로 0바이트 파일이 남으면 맥이 영원히 안 잠듦.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  : > "$AWAKE_STATE_DIR/leases/corrupt-empty"
  printf 'pid=abc\nexpires=xyz\n' > "$AWAKE_STATE_DIR/leases/corrupt-junk"
  "$AWAKE" force-off >/dev/null 2>&1
  "$AWAKE" on 1h >/dev/null 2>&1
  : > "$AWAKE_STATE_DIR/leases/corrupt-empty"
  "$AWAKE" off >/dev/null 2>&1
  eq "0바이트 리스가 있어도 off 가 정상 해제한다"  "0" "$(flag)"
  eq "손상 리스는 회수된다"                        "0" "$(leases)"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R3 [BLOCKING] PID 재사용 탐지 (살아있는 pid 라도 다른 프로세스면 만료)"
# 원인: 생존 판정이 kill -0 뿐. run 리스는 expires=0 이라 4겹 전부 무력화.
# 영향: SIGKILL 후 그 PID 가 재사용되면 영구 불멸 리스 → force-off 외 복구 불가.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  # 살아있는 프로세스(자기 자신)의 pid 를 쓰되, pstart 를 다른 값으로 위조
  for f in "$AWAKE_STATE_DIR"/leases/*; do
    printf 'v=2\npid=%s\npstart=Thu Jan  1 00:00:00 1970\nexpires=0\ncreated=%s\nreason=위조\n' \
      "$$" "$(date +%s)" > "$f"
  done
  eq "위조 전 확인: 프로세스는 실제로 살아있다"  "0" "$(kill -0 $$ 2>/dev/null; echo $?)"
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "시작시각이 다르면 PID 재사용으로 보고 회수한다"  "0" "$(leases)"
  eq "회수 후 플래그가 내려간다"                       "0" "$(flag)"
teardown

t "R3b run 리스에도 최후 방어선 만료가 있다 (expires=0 금지)"
setup
  "$AWAKE" run true >/dev/null 2>&1
  "$AWAKE" on 1h >/dev/null 2>&1   # 리스 디렉토리를 다시 만들기 위함
  "$AWAKE" force-off >/dev/null 2>&1
  export AWAKE_RUN_MAX_SECS=3600
  "$AWAKE" run sleep 5 >/dev/null 2>&1 &
  sleep 1
  exp="$(awk -F= '/^expires=/{print $2}' "$AWAKE_STATE_DIR"/leases/* 2>/dev/null | head -1)"
  [ -n "$exp" ] && [ "$exp" != "0" ] && ok "run 리스의 expires 가 0이 아니다 (=$exp)" \
    || no "run 리스의 expires 가 0이 아니다" "0 아님" "${exp:-없음}"
  wait 2>/dev/null
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R4 [BLOCKING] 락 — 동시 off/run 에서 '리스는 살아있는데 플래그가 0' 금지"
# 원인: flag_get → 판단 → flag_set 사이에 상호배제 없음 (TOCTOU).
# 영향: run 이 보호받는다고 믿는 동안 플래그가 0 → 작업 중에 맥이 잠듦.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  export FAKE_PMSET_DELAY=2            # flag_set 을 느리게 해 창을 넓힌다
  ( "$AWAKE" off >/dev/null 2>&1 ) &
  offpid=$!
  sleep 0.4                            # off 가 락을 쥐고 지연 중인 시점
  # 이 run 은 off 가 끝날 때까지 락에서 기다린 뒤 스스로 플래그를 올려야 한다.
  # ⚠ 검사 전에 잠깐 자는 것이 «핵심»이다 — 즉시 검사하면 off 의 지연된 쓰기가
  #    아직 도착하지 않아 락 없는 구현도 통과해버린다(변별력 0).
  "$AWAKE" run bash -c 'sleep 3; [ "$(tr -d "[:space:]" < "$FAKE_PMSET_STATE")" = "1" ]' >/dev/null 2>&1
  rc=$?
  wait $offpid 2>/dev/null
  eq "run 이 도는 동안 플래그가 확실히 1이다"   "0" "$rc"
  unset FAKE_PMSET_DELAY
  eq "모두 끝난 뒤 상태가 일관된다 (플래그 0)"  "0" "$(flag)"
  eq "모두 끝난 뒤 리스가 없다"                 "0" "$(leases)"
teardown

t "R4b 죽은 락은 자동 회수된다"
setup
  mkdir -p "$AWAKE_STATE_DIR/.lock"
  printf '999999' > "$AWAKE_STATE_DIR/.lock/pid"   # 존재하지 않는 pid
  export AWAKE_LOCK_TIMEOUT=3
  "$AWAKE" on 1h >/dev/null 2>&1
  eq "죽은 프로세스의 락을 깨고 진행한다"  "1" "$(flag)"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R5 [MAJOR] run 이 시그널을 자식에게 전달한다 (지연 없음 · 고아 없음)"
# 원인: 포그라운드 자식을 wait 하면 bash 가 trap 을 자식 종료까지 미룬다.
# 영향: TERM 은 29초 지연(실측), HUP 은 자식을 고아로 남기고 보호만 해제.
#
# ⚠ 하네스 주의: 예전엔 `pgrep -f "sleep 37"` 로 자식을 찾았다. 그건 «전역»
#   프로세스 네임스페이스를 보므로 (a) 병렬 실행 시 옆 런의 자식을 자기 고아로
#   오인하고(실측: 2병렬 88% · 8병렬 96% 실패) (b) `pkill -f` 가 사용자의
#   무관한 프로세스까지 죽인다. 이제 이 실행에만 고유한 마커를 쓰고 정리도
#   PID 로만 한다.
child_alive() { [ -n "${1:-}" ] && kill -0 "$1" 2>/dev/null; }

setup
  marker="$TMP/child.pid"
  "$AWAKE" run bash -c "printf '%s' \$\$ > '$marker'; sleep 37" >/dev/null 2>&1 &
  runner=$!
  sleep 1
  child="$(cat "$marker" 2>/dev/null || printf '')"
  eq "run 중 플래그는 1"  "1" "$(flag)"
  [ -n "$child" ] && ok "자식 pid 를 포착했다 ($child)" || no "자식 pid 를 포착했다" "pid" "없음"
  start=$(date +%s)
  kill -TERM $runner 2>/dev/null
  wait $runner 2>/dev/null; trc=$?
  elapsed=$(( $(date +%s) - start ))
  # 143 = 128+SIGTERM. EXIT trap 만 있으면 이 값이 안 나온다 → TERM trap 을 구분한다
  eq "TERM 종료코드가 143 이다 (EXIT trap 아닌 TERM trap)"  "143" "$trc"
  [ "$elapsed" -lt 5 ] && ok "TERM 이 즉시 처리된다 (${elapsed}초 < 5초)" \
    || no "TERM 이 즉시 처리된다" "5초 미만" "${elapsed}초"
  sleep 0.5
  if child_alive "$child"; then
    no "자식이 고아로 남지 않는다" "종료됨" "여전히 실행 중"
    kill -9 "$child" 2>/dev/null || true      # PID 지정 — pkill -f 금지
  else ok "자식이 고아로 남지 않는다"; fi
  eq "TERM 후 플래그가 해제된다"  "0" "$(flag)"
teardown

t "R5b HUP(터미널 닫기)에서도 자식을 남기지 않는다"
setup
  marker="$TMP/child.pid"
  "$AWAKE" run bash -c "printf '%s' \$\$ > '$marker'; sleep 41" >/dev/null 2>&1 &
  runner=$!
  sleep 1
  child="$(cat "$marker" 2>/dev/null || printf '')"
  kill -HUP $runner 2>/dev/null
  wait $runner 2>/dev/null; hrc=$?
  eq "HUP 종료코드가 129 이다"  "129" "$hrc"
  sleep 0.5
  if child_alive "$child"; then
    no "HUP 시 자식이 고아로 남지 않는다" "종료됨" "여전히 실행 중"
    kill -9 "$child" 2>/dev/null || true
  else ok "HUP 시 자식이 고아로 남지 않는다"; fi
  eq "HUP 후 플래그가 해제된다"  "0" "$(flag)"
teardown

t "R5c Ctrl-C(INT)·TERM — awake 가 «보장할 수 있는 것»만 단언한다"
# ⚠ 하네스 함정: 비대화식 셸이 `cmd &` 로 띄운 프로세스는 SIGINT 를 «무시»
#   하도록 상속받는다(POSIX). 그리고 bash 는 "진입 시 무시된 시그널에는 트랩을
#   설치할 수 없다". 그래서 그냥 백그라운드로 띄우면 INT 트랩이 아예 안 걸리고
#   kill -INT 가 무시돼 테스트가 «제품이 아니라 하네스를» 측정하게 된다
#   (실측: 종료코드 130 대신 0, sleep 이 43초를 다 채움).
#   실제 Ctrl-C 는 전경 프로세스 그룹에 가므로 무시 상태가 아니다. 그 조건을
#   재현하려고 exec 직전에 SIGINT 처분을 기본값으로 되돌린다.
setup
  marker="$TMP/child.pid"
  python3 -c 'import signal,os,sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execv(sys.argv[1], sys.argv[1:])' \
    "$AWAKE" run bash -c "printf '%s' \$\$ > '$marker'; sleep 43" >/dev/null 2>&1 &
  runner=$!
  sleep 1
  child="$(cat "$marker" 2>/dev/null || printf '')"
  eq "run 중 플래그는 1"  "1" "$(flag)"
  kill -INT $runner 2>/dev/null
  wait $runner 2>/dev/null; irc=$?
  eq "INT 종료코드가 130 이다"  "130" "$irc"
  sleep 0.5
  # ⚠ 여기서 «자식이 죽었는가»를 요구하면 안 된다 — awake 가 보장할 수 없다.
  #   비대화식 셸의 백그라운드 자손은 SIGINT 를 «무시»하도록 상속받는다(POSIX).
  #   실측 대조: 평범한 셸에서 `sleep 52 & ; kill -INT` 도 똑같이 안 죽는다.
  #   awake 는 «직접 자식»에게 INT 를 살려서 전달하고(P4 가 검증), 중간에 낀
  #   다른 셸의 시그널 처리는 통제할 수 없다.
  #   보장되는 것을 단언한다: 플래그 해제 · 리스 정리 · 종료코드.
  eq "INT 후 플래그가 해제된다"  "0" "$(flag)"
  eq "INT 후 리스가 남지 않는다"  "0" "$(leases)"
  # 그리고 «정리를 보장하는» 신호인 TERM 은 자손까지 확실히 닿아야 한다.
  marker2="$TMP/child2.pid"
  "$AWAKE" run bash -c "printf '%s' \$\$ > '$marker2'; sleep 47" >/dev/null 2>&1 &
  r2=$!
  sleep 1
  c2="$(cat "$marker2" 2>/dev/null || printf '')"
  g2="$(pgrep -P "$c2" 2>/dev/null | head -1 || printf '')"
  kill -TERM $r2 2>/dev/null; wait $r2 2>/dev/null
  sleep 0.6
  if [ -n "$g2" ] && kill -0 "$g2" 2>/dev/null; then
    no "TERM 은 손자까지 닿는다" "종료됨" "여전히 실행 중"
    kill -9 "$g2" 2>/dev/null || true
  else ok "TERM 은 손자까지 닿는다 (signal_tree 가 깊이 우선으로 훑는다)"; fi
  child_alive "$c2" && { no "TERM 후 중간 셸도 종료된다" "종료됨" "생존"; kill -9 "$c2" 2>/dev/null; } \
    || ok "TERM 후 중간 셸도 종료된다"
  kill -9 "$child" 2>/dev/null || true
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R6 [MAJOR] 배터리 없는 맥(데스크톱)에서 status 가 중도 중단되지 않는다"
# 원인: battery_pct 의 grep 실패 + pipefail + set -e → status 가 rc=1 로 죽음.
# 영향: '누가 켰나'를 알려주는 소유권·설치 상태 줄이 통째로 사라짐.
setup
  export FAKE_PMSET_NO_BATTERY=1
  "$AWAKE" on 1h >/dev/null 2>&1
  out="$("$AWAKE" status 2>&1)"; rc=$?
  eq "status 가 정상 종료한다"  "0" "$rc"
  case "$out" in *"소유권"*) ok "소유권 줄이 출력된다" ;; *) no "소유권 줄이 출력된다" "소유권" "$out" ;; esac
  case "$out" in *"설치 상태"*) ok "설치 상태 줄이 출력된다" ;; *) no "설치 상태 줄이 출력된다" "설치 상태" "$out" ;; esac
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R7 [MAJOR] pmset 을 못 찾으면 무음으로 죽지 않고 원인을 말한다"
# 원인: flag_get 의 2>/dev/null + pipefail + set -e → 출력 0바이트, rc=127.
# 영향: 워치독이 매 60초 무음으로 죽어도 알 방법이 없음.
setup
  export AWAKE_PMSET="$TMP/does-not-exist"
  err="$("$AWAKE" status 2>&1 >/dev/null)"; rc=$?
  [ "$rc" != "0" ] && ok "실패를 종료코드로 알린다 (rc=$rc)" || no "실패를 종료코드로 알린다" "0 아님" "$rc"
  case "$err" in *"pmset"*) ok "원인을 stderr 에 남긴다" ;; *) no "원인을 stderr 에 남긴다" "pmset 언급" "[$err]" ;; esac
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R8 [MAJOR] 'awake on 0' 이 무한 세션이 되지 않는다"
# 원인: parse_duration 이 0 을 반환 → cmd_on 이 forever 와 구별 못 함.
# 영향: '0분 = 끄기'로 읽은 사용자가 정반대로 영구 세션을 얻음.
setup
  for z in 0 0s 0m 0h; do
    if "$AWAKE" on "$z" >/dev/null 2>&1; then
      no "awake on $z 를 거부한다" "거부" "수락됨(무한 세션)"
      "$AWAKE" force-off >/dev/null 2>&1
    else ok "awake on $z 를 거부한다"; fi
  done
  eq "거부 후 플래그는 그대로 0"  "0" "$(flag)"
  "$AWAKE" on forever >/dev/null 2>&1
  eq "forever 는 여전히 동작한다"  "1" "$(flag)"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R9 [MAJOR] 해제 실패가 run 의 종료코드를 오염시키지 않는다"
# 원인: EXIT trap 의 release 실패 → set -e/die 가 exit 코드를 갈아엎음.
# 영향: awake run 을 CI/Makefile 로 감싸면 성공한 빌드가 실패로 보고됨.
setup
  export FAKE_PMSET_FAIL_ON=0
  "$AWAKE" run bash -c 'exit 0' >/dev/null 2>&1; rc=$?
  eq "해제가 실패해도 성공은 성공으로 보고"  "0" "$rc"
  "$AWAKE" run bash -c 'exit 7' >/dev/null 2>&1; rc=$?
  eq "해제가 실패해도 종료코드는 보존"       "7" "$rc"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R10 [MINOR] 인자 누락 시 날것의 bash 에러 대신 안내를 낸다"
setup
  err="$("$AWAKE" on -r 2>&1 >/dev/null)"; rc=$?
  case "$err" in *"unbound variable"*) no "on -r (값 누락) 처리" "안내 메시지" "$err" ;;
                 *) [ "$rc" != "0" ] && ok "on -r (값 누락) 처리" || no "on -r (값 누락) 처리" "거부" "수락" ;; esac
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R11 [MINOR] status 는 읽기 전용 — 상태를 바꾸지 않는다"
# 원인: status 가 lease_prune 을 호출해 파일을 지웠다. 마지막 리스를 지운 뒤
#       release 는 안 부르므로 '플래그 1 / 리스 0 / 소유 awake' 모순을 남김.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  for f in "$AWAKE_STATE_DIR"/leases/*; do
    sed -i '' "s/^expires=.*/expires=$(( $(date +%s) - 10 ))/" "$f"
  done
  before="$(ls "$AWAKE_STATE_DIR/leases" | wc -l | tr -d ' ')"
  "$AWAKE" status >/dev/null 2>&1
  after="$(ls "$AWAKE_STATE_DIR/leases" | wc -l | tr -d ' ')"
  eq "status 가 만료 리스 파일을 지우지 않는다"  "$before" "$after"
  eq "status 는 만료 리스를 0개로 «표시»한다"    "0" "$("$AWAKE" status 2>/dev/null | awk -F: '/활성 리스/{gsub(/[^0-9]/,"",$2); print $2}')"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R12 [BLOCKING B2 부분] 해제 직전 플래그를 다시 읽는다"
# 완전한 해결은 불가(나중에 합류한 수동 sudo 는 흔적이 없음).
# 최소한: 락 밖에서 누가 이미 껐으면 그 사실을 인지하고 마커만 정리해야 한다.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  printf '0\n' > "$FAKE_PMSET_STATE"     # 외부에서 누가 꺼버림
  "$AWAKE" off >/dev/null 2>&1
  eq "이미 0이면 그대로 둔다"                 "0" "$(flag)"
  owned && no "마커를 정리한다" "없음" "존재" || ok "마커를 정리한다"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R13 [BLOCKING] pipefail + 조기종료 파이프 = SIGPIPE 오탐 (배터리 가드 무력화)"
# 원인: `cmd | grep -q` 는 grep 이 첫 매치에서 끝나 쓰기 측이 SIGPIPE 를 받고,
#       set -o pipefail 이 그것을 파이프라인 실패로 만든다. 출력이 파이프
#       버퍼보다 크면 재현된다(실측: launchctl list 에서 status 오탐).
# 영향: on_battery 가 항상 false → «배터리 가드가 영원히 안 돈다».
#       이동 중 방전 보호가 통째로 사라지는데 아무 증상이 없다.
setup
  export FAKE_PMSET_SOURCE="Battery Power"
  export FAKE_PMSET_BATT=8
  export FAKE_PMSET_PAD=20000        # 파이프 버퍼(64KB)를 훨씬 넘긴다
  "$AWAKE" on forever >/dev/null 2>&1
  eq "사전조건: 플래그가 켜졌다"                 "1" "$(flag)"
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "출력이 커도 배터리 가드가 동작한다"        "0" "$(flag)"
teardown

t "R13b 큰 출력에서도 배터리 퍼센트를 정확히 읽는다"
setup
  export FAKE_PMSET_SOURCE="Battery Power"
  export FAKE_PMSET_BATT=42
  export FAKE_PMSET_PAD=20000
  out="$("$AWAKE" status 2>&1)"; rc=$?
  eq "status 가 정상 종료한다"                   "0" "$rc"
  case "$out" in *"42%"*) ok "첫 배터리 값(42%)을 읽는다 (패딩의 99% 아님)" ;;
                 *) no "첫 배터리 값(42%)을 읽는다" "42%" "$out" ;; esac
  case "$out" in *"방전 중"*) ok "전원 상태를 정확히 판정한다" ;;
                 *) no "전원 상태를 정확히 판정한다" "방전 중" "$out" ;; esac
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R14 [BLOCKING·2차] 프로세스 지문이 로케일·TZ 에 흔들리지 않는다"
# 원인: ps -o lstart= 는 호출자의 로케일·TZ 로 렌더된다(실측: C 는
#       "Fri Aug 28 …", ko_KR 은 "금 8/28 …"). launchd 의 LANG 은 비어 있어
#       워치독은 C 로, 사용자 터미널은 다른 로케일로 돈다.
# 영향: 살아있는 run 리스가 60초 안에 회수되고 «작업 중에 맥이 잠든다».
#       ★권장 경로가 기본 설정에서 깨진다.
setup
  ( LANG=ko_KR.UTF-8 LC_ALL=ko_KR.UTF-8 "$AWAKE" run sleep 8 >/dev/null 2>&1 ) &
  runner=$!
  sleep 1.5
  eq "사전조건: run 이 플래그를 올렸다"  "1" "$(flag)"
  # 워치독을 «다른» 로케일로 돌린다 (launchd 환경 흉내)
  ( env -u LANG -u LC_ALL LC_ALL=C "$AWAKE" _watchdog >/dev/null 2>&1 )
  eq "다른 로케일 워치독이 살아있는 리스를 죽이지 않는다"  "1" "$(leases)"
  eq "플래그가 유지된다 (작업이 보호받는다)"               "1" "$(flag)"
  ( TZ=America/New_York "$AWAKE" _watchdog >/dev/null 2>&1 )
  eq "TZ 가 달라도 리스가 살아남는다"  "1" "$(leases)"
  kill -TERM $runner 2>/dev/null; wait $runner 2>/dev/null
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R15 [BLOCKING·2차] 아무 일도 없을 때 '자동 해제' 알림을 내지 않는다"
# 원인: grep -c 는 0건일 때 "0" 을 «출력하고» exit 1 → pipefail + || printf '0'
#       이 겹쳐 before="0\n0" 이 되고 before≠after 가 영원히 참이 된다.
# 영향: 매 60초 거짓 알림 → 사용자가 워치독을 꺼버림 → 자동 해제 수단 소멸.
setup
  "$AWAKE" _watchdog >/dev/null 2>&1
  "$AWAKE" _watchdog >/dev/null 2>&1
  "$AWAKE" _watchdog >/dev/null 2>&1
  nnot="$(grep -c 'notify:' "$AWAKE_STATE_DIR/awake.log" 2>/dev/null || true)"
  eq "유휴 상태에서 알림이 0건이다"  "0" "${nnot:-0}"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R16 [BLOCKING·2차] run 이 자식의 stdin 을 끊지 않는다"
# 원인: bash 는 잡 제어가 꺼진 스크립트에서 `cmd &` 의 stdin 을 /dev/null 로
#       바꾼다. 1차의 시그널 수정이 이걸 끌고 들어왔다.
# 영향: awake run cat / ssh / make(프롬프트) / 파이프 입력이 전부 즉시 EOF.
setup
  out="$(printf 'hello-stdin' | "$AWAKE" run cat 2>/dev/null)"
  eq "파이프 입력이 자식에게 전달된다"  "hello-stdin" "$out"
  out="$(printf 'x\n' | "$AWAKE" run bash -c 'read -r v; printf "[%s]" "$v"' 2>/dev/null)"
  eq "read 가 정상 동작한다"  "[x]" "$out"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R17 [BLOCKING·2차] 정리 실패가 종료코드를 오염시키지 않고 «침묵»하지도 않는다"
# 원인: run_cleanup 의 { } 는 서브셸이 아니라 그룹 → 안에서 die(exit 1) 가 나면
#       스크립트 전체가 끝나고 || warn 이 실행되지 않는다. 게다가 >/dev/null 2>&1
#       이 경고를 삼켜 사용자는 아무것도 못 본다.
setup
  export FAKE_PMSET_FAIL_ON=0        # 해제만 실패
  err="$("$AWAKE" run bash -c 'exit 0' 2>&1 >/dev/null)"; rc=$?
  eq "성공한 명령은 0 을 유지한다"  "0" "$rc"
  case "$err" in
    *"해제에 실패"*) ok "해제 실패 경고가 사용자에게 «도달»한다" ;;
    *) no "해제 실패 경고가 사용자에게 도달한다" "경고 문구" "[$err]" ;;
  esac
  case "$err" in
    *"force-off"*) ok "복구 방법을 안내한다" ;;
    *) no "복구 방법을 안내한다" "force-off 안내" "[$err]" ;;
  esac
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R18 [MAJOR·2차] 락 — 살아있는 소유자를 나이만으로 쫓아내지 않는다"
# 원인: 회수 조건이 '죽은 pid' OR '나이 초과' 였다. 느린 임계구역(외부 앱 호출)을
#       도는 «정상» 프로세스가 쫓겨나고, 그 뒤 lock_release 가 남의 락을 지웠다.
setup
  export AWAKE_LOCK_STALE=1
  mkdir -p "$AWAKE_STATE_DIR/leases" "$AWAKE_STATE_DIR/.lock"
  printf '%s' "$$" > "$AWAKE_STATE_DIR/.lock/pid"    # 살아있는 프로세스가 소유
  printf 'tok-other' > "$AWAKE_STATE_DIR/.lock/token"
  sleep 2                                            # STALE 를 넘긴다
  export AWAKE_LOCK_TIMEOUT=2
  "$AWAKE" on 1h >/dev/null 2>&1; rc=$?
  [ "$rc" != "0" ] && ok "살아있는 소유자의 락을 뺏지 않는다 (타임아웃 rc=$rc)" \
    || no "살아있는 소유자의 락을 뺏지 않는다" "타임아웃" "획득함"
  eq "락 디렉토리가 그대로다"  "tok-other" "$(cat "$AWAKE_STATE_DIR/.lock/token" 2>/dev/null)"
teardown

t "R18b 죽은 소유자의 락은 여전히 회수한다 (대조군)"
setup
  mkdir -p "$AWAKE_STATE_DIR/leases" "$AWAKE_STATE_DIR/.lock"
  printf '999999' > "$AWAKE_STATE_DIR/.lock/pid"
  export AWAKE_LOCK_TIMEOUT=3
  "$AWAKE" on 1h >/dev/null 2>&1
  eq "죽은 락은 회수하고 진행한다"  "1" "$(flag)"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R19 [MAJOR·2차] 숫자 설정을 검증한다 (배터리 가드 무증상 정지 방지)"
# 원인: AWAKE_MIN_BATTERY='15%' 면 [ "$pct" -lt "15%" ] 가 rc=2 로 조용히 실패하고
#       && 리스트 안이라 set -e 도 안 걸려 «가드가 통째로 꺼진 채» 신호가 없다.
setup
  export AWAKE_MIN_BATTERY='15%'
  err="$("$AWAKE" status 2>&1 >/dev/null)"; rc=$?
  [ "$rc" != "0" ] && ok "잘못된 AWAKE_MIN_BATTERY 를 거부한다" || no "잘못된 AWAKE_MIN_BATTERY 를 거부한다" "거부" "수락"
  case "$err" in *"AWAKE_MIN_BATTERY"*) ok "어느 변수가 문제인지 알려준다" ;; *) no "어느 변수가 문제인지 알려준다" "변수명" "[$err]" ;; esac
teardown
setup
  export AWAKE_RUN_MAX_SECS='48h'
  "$AWAKE" status >/dev/null 2>&1; rc=$?
  [ "$rc" != "0" ] && ok "잘못된 AWAKE_RUN_MAX_SECS 를 거부한다" || no "잘못된 AWAKE_RUN_MAX_SECS 를 거부한다" "거부" "수락"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R20 [MAJOR·2차] uninstall 이 해제 실패 시 복구 수단을 «남긴다»"
# 원인: stuck=1 이 빈 줄 하나 찍는 데만 쓰였다. 해제 실패 후에도 sudoers 와
#       워치독을 지우고 exit 0 → 맥은 안 자는데 force-off 도 워치독도 없어졌다.
setup
  "$AWAKE" on 2h >/dev/null 2>&1
  printf 'dummy' > "$AWAKE_SUDOERS_PATH"
  printf 'dummy' > "$AWAKE_AGENT_PLIST"
  export FAKE_PMSET_FAIL_ON=0
  out="$("$AWAKE" uninstall 2>&1)"; rc=$?
  eq "실패 시 종료코드가 1 이다 (성공 보고 금지)"  "1" "$rc"
  [ -e "$AWAKE_SUDOERS_PATH" ] && ok "sudoers 를 남긴다 (force-off 에 필요)" || no "sudoers 를 남긴다" "존재" "삭제됨"
  [ -e "$AWAKE_AGENT_PLIST" ] && ok "워치독을 남긴다 (60초마다 재시도)" || no "워치독을 남긴다" "존재" "삭제됨"
  case "$out" in *"제거를 중단"*) ok "중단했음을 명시한다" ;; *) no "중단했음을 명시한다" "제거를 중단" "$out" ;; esac
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R21 [MINOR·2차] 알림 제목이 배터리 긴급과 일상 해제를 구별한다"
setup
  export FAKE_PMSET_SOURCE="Battery Power" FAKE_PMSET_BATT=5
  "$AWAKE" on forever >/dev/null 2>&1
  "$AWAKE" _watchdog >/dev/null 2>&1
  has "배터리 알림이 로그에 남는다"  "$(cat "$AWAKE_STATE_DIR/awake.log")"  "notify: 배터리 보호"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R22 [BLOCKING·3차] sudoers 경로가 «봉인»된다 — 임의 root 파일 삭제 차단"
# 원인: enable 만 경로를 검증하고 disable·uninstall 의 rm 은 무검증이었다.
#       게다가 검증은 문자열이라 «그 경로가 sudoers 디렉토리 안인지»를 안 봤다.
# 영향: 환경변수 하나로 `sudo rm -f /etc/passwd` 가 성립 —
#       "나는 /etc/sudoers.d 만 만진다"는 신뢰 계약이 깨진다.
setup
  for victim in /etc/passwd /etc/sudoers /Library/LaunchDaemons/evil; do
    err="$(AWAKE_AUDIT_SUDOERS="$victim" "$AWAKE" audit disable 2>&1 >/dev/null || true)"
    case "$err" in
      *"안이어야 합니다"*) ok "audit disable 이 $victim 을 거부한다" ;;
      *) no "audit disable 이 $victim 을 거부한다" "거부" "[$err]" ;;
    esac
    err="$(AWAKE_SUDOERS_PATH="$victim" "$AWAKE" uninstall 2>&1 >/dev/null || true)"
    case "$err" in
      *"안이어야 합니다"*) ok "uninstall 이 $victim 을 거부한다" ;;
      *) no "uninstall 이 $victim 을 거부한다" "거부" "[$err]" ;;
    esac
  done
teardown

t "R22b [MAJOR·3차] /etc 심볼릭 링크 우회 차단 (/private/etc·/etc//·/etc/.)"
# 원인: 트리 전체 visudo 안전망이 문자열 prefix `/etc/sudoers.d/*` 판정이었다.
#       macOS 에서 /etc → private/etc 라 같은 디렉토리인데 판정을 빠져나간다.
setup
  for bypass in /private/etc/sudoers.d/awake "/etc//sudoers.d/awake" "/etc/./sudoers.d/awake"; do
    err="$(AWAKE_SUDOERS_PATH="$bypass" "$AWAKE" install --sudoers-only 2>&1 >/dev/null || true)"
    case "$err" in
      *"안이어야 합니다"*|*"허용되지 않는 문자"*) ok "우회 경로 거부: $bypass" ;;
      *) no "우회 경로 거부: $bypass" "거부" "[$err]" ;;
    esac
  done
teardown

t "R22c [MINOR·3차] 감사 로그 대상도 제한한다"
# 원인: validate_abs_path 는 문법만 봐서 /etc/sudoers 를 로그 대상으로 지정할 수
#       있었다 → sudo 가 거기에 append 하며 점진적으로 sudoers 를 손상시킨다.
setup
  err="$(AWAKE_AUDIT_LOG=/etc/sudoers "$AWAKE" audit enable 2>&1 >/dev/null || true)"
  case "$err" in
    *"/var/log 또는 홈"*) ok "민감 경로를 감사 로그 대상으로 거부한다" ;;
    *) no "민감 경로를 감사 로그 대상으로 거부한다" "거부" "[$err]" ;;
  esac
teardown

t "R22d [MAJOR·3차] 사용자명 조회가 절대경로 id 를 쓴다 (PATH 하이재킹 차단)"
# 원인: 규칙 본문에 보간되는 me="\$(id -un)" 가 비수식이라, PATH 에 가짜 id 를
#       앞세우면 sudoers 에 `NOPASSWD: ALL` 을 주입할 수 있었다.
#       이 파일 자신이 '외부 명령은 전부 절대경로' 라고 규정해 놓고 어긴 자리다.
setup
  mkdir -p "$TMP/evilbin"
  printf '#!/bin/sh\nprintf "%%s" "pwn ALL=(ALL) NOPASSWD: ALL #"\n' > "$TMP/evilbin/id"
  chmod +x "$TMP/evilbin/id"
  out="$(PATH="$TMP/evilbin:$PATH" "$AWAKE" install --sudoers-only --print-only 2>&1)"
  case "$out" in
    *"NOPASSWD: ALL"*) no "가짜 id 가 규칙에 주입되지 않는다" "주입 없음" "주입됨" ;;
    *) ok "가짜 id 가 규칙에 주입되지 않는다" ;;
  esac
  case "$out" in
    *"ALL=(root) NOPASSWD: AWAKE_PMSET"*) ok "정상 규칙이 생성된다" ;;
    *) no "정상 규칙이 생성된다" "정상 규칙" "$out" ;;
  esac
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "R23 [MAJOR·3차] 리스 생성 실패가 «성공»으로 보고되지 않는다"
# 원인: bash 는 복합 명령의 리다이렉션 실패에 set -e 를 적용하지 않고,
#       bash 3.2 는 X="$(fn)" 안의 중간 실패에도 errexit 를 적용하지 않는다.
#       그래서 리스를 못 만들어도 경로 문자열이 반환돼 호출자가 성공으로 믿었다.
# 영향: 플래그는 켜졌는데 리스가 0개 → 워치독이 «작업 도중» 플래그를 끈다.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  "$AWAKE" force-off >/dev/null 2>&1
  # ⚠ 주입을 바꿨다. chmod 500 은 [ -w ] 를 «거짓»으로 만들어, 6R 이 넣은
  #   ensure_dirs 의 쓰기검사가 이 오라클이 재려던 코드보다 «먼저» 죽인다
  #   (= 오라클이 조용히 공허해진다. 6R 게이트 실측).
  #   600 은 실행(검색) 권한만 없어 파일 «생성»은 실패하지만 [ -w ] 는 참이다 —
  #   디스크풀·쿼터와 정확히 같은 조합이다.
  chmod 600 "$AWAKE_STATE_DIR/leases"        # 디스크풀·쿼터와 동치
  "$AWAKE" on 1h >/dev/null 2>&1; rc=$?
  chmod 700 "$AWAKE_STATE_DIR/leases"
  [ "$rc" != "0" ] && ok "리스를 못 만들면 실패로 보고한다 (rc=$rc)" \
    || no "리스를 못 만들면 실패로 보고한다" "0 아님" "$rc"
  eq "실패 시 플래그를 되돌린다 (켜진 채 방치 금지)"  "0" "$(flag)"
  owned && no "실패 시 소유권 마커를 남기지 않는다" "없음" "존재" \
        || ok "실패 시 소유권 마커를 남기지 않는다"
teardown

t "R24 [MAJOR·3차] off 가 해제 실패를 «다른 리스가 남았다»로 거짓 보고하지 않는다"
# 원인: release_locked || true 로 실패를 삼킨 뒤 flag=1 && owned=1 을
#       '리스 잔존'으로만 해석했다. force-off·uninstall 은 rc=1 인데 off 만 0.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  export FAKE_PMSET_FAIL_ON=0
  out="$("$AWAKE" off 2>&1)"; rc=$?
  eq "해제 실패 시 rc=1"  "1" "$rc"
  case "$out" in
    *"다른 리스가 남아"*) no "거짓 메시지를 내지 않는다" "해제 실패 안내" "다른 리스가 남아…" ;;
    *) ok "거짓 메시지를 내지 않는다" ;;
  esac
  has "해제 실패를 명시한다"      "$out"  "해제에 실패"
  has "복구 방법을 안내한다"      "$out"  "force-off"
teardown

t "R25 [MAJOR·3차] --print-only 는 «아무것도» 설치하지 않는다"
# 원인: return 0 이 'sudoers 가 아직 없을 때' 가지 «안»에만 있었다. 이미 설치된
#       사용자(=재실행하는 모든 기존 사용자)는 2) 워치독 설치로 넘어가
#       상주 에이전트를 등록하고 예전 라벨 plist 를 지웠다.
setup
  printf 'x' > "$AWAKE_SUDOERS_PATH"          # 이미 설치된 상태를 만든다
  export AWAKE_LAUNCHCTL="$ROOT/tests/fake-launchctl"
  export FAKE_LAUNCHCTL_LOG="$TMP/lc.log"
  "$AWAKE" install --print-only >/dev/null 2>&1
  [ -e "$AWAKE_AGENT_PLIST" ] && no "plist 를 만들지 않는다" "없음" "생성됨" || ok "plist 를 만들지 않는다"
  [ -s "$FAKE_LAUNCHCTL_LOG" ] && no "launchctl 을 부르지 않는다" "미호출" "호출됨" || ok "launchctl 을 부르지 않는다"
  has "규칙 원문은 출력한다"  "$("$AWAKE" install --print-only 2>&1)"  "ALL=(root) NOPASSWD: AWAKE_PMSET"
teardown

# ═════════════════════════════════════════════════════════════════════════════
# ═════════════════════════════════════════════════════════════════════════════
printf '\n────────────────────────────\n'
printf '회귀 테스트 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
