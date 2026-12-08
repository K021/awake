#!/bin/bash
# 7차 리뷰(크래시·동시성 일관성) 발견의 오라클.
#
# ⚠ 수리 «전»에 썼다. 리뷰어가 낸 재현을 내가 직접 접지한 뒤 옮겼다.
#
# 주입 방법에 대하여 — 「권한 비트는 멀쩡한데 생성만 실패」(ENOSPC)
# ----------------------------------------------------------------
# 6R 에서 넣은 state_writable 은 «권한»을 본다([ -w ]). 디스크가 가득 차면
# 권한 비트는 멀쩡하므로 그 검사를 통과하고, 그 뒤 mkdir "$LOCK_DIR" 이 조용히
# 실패해 「다른 awake 프로세스가 락을 붙잡고 있습니다」로 오진된다.
#   · chmod 600 은 등가가 아니다 — [ -w ] 를 «거짓»으로 만들어 앞 검사에서 잡힌다(실측).
#   · chflags nodump 도 아니다 — mkdir 을 막지 못한다(독립 확인).
#   → 2MB 디스크 이미지를 만들어 채운다. 사용자 권한으로 되고 약 1초다.
#     hdiutil 이 없으면 «측정 실패»로 보고한다 — 조용히 건너뛰지 않는다.
#
# 실행: tests/gate7.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AWAKE_ORIG_PATH="$PATH"
AWAKE="${AWAKE_BIN:-$ROOT/bin/awake}"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no()  { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"
        printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq()  { [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }
has() { case "$2" in *"$3"*) ok "$1" ;; *) no "$1" "«$3» 포함" "[$(printf '%s' "$2" | tr '\n' '|' | cut -c1-200)]" ;; esac; }
lacks(){ case "$2" in *"$3"*) no "$1" "«$3» 없음" "[$(printf '%s' "$2" | tr '\n' '|' | cut -c1-200)]" ;; *) ok "$1" ;; esac; }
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
  unset FAKE_PMSET_SOURCE FAKE_PMSET_BATT FAKE_PMSET_FAIL_ON AWAKE_RUN_MAX_SECS 2>/dev/null || true
}
teardown() { chmod -R u+rwx "$TMP" 2>/dev/null || true; rm -rf "$TMP"; PATH="$AWAKE_ORIG_PATH"; }
flag()  { tr -d '[:space:]' <"$FAKE_PMSET_STATE"; }
trace() { [ -f "$AWAKE_STATE_DIR/last-forced-release" ] && printf '있음' || printf '없음'; }

# ═══════════════════════════════════════════════════════════════════════════
t "L1 MAJOR — 디스크가 가득 차도 «틀린 원인» 을 말하지 않는다 (ENOSPC)"
if ! command -v hdiutil >/dev/null 2>&1; then
  printf '⛔ 측정 실패 — hdiutil 이 없어 ENOSPC 를 만들 수 없다. 통과로 세지 않는다.\n' >&2
  exit 2
fi
setup
  DMG="$TMP/i.dmg"; MNT="$TMP/mnt"
  if ! hdiutil create -size 2m -fs HFS+ -volname awk7 -quiet "$DMG" 2>/dev/null \
     || ! hdiutil attach -nobrowse -quiet -mountpoint "$MNT" "$DMG" 2>/dev/null; then
    printf '⛔ 측정 실패 — 디스크 이미지를 만들지 못했다.\n' >&2; teardown; exit 2
  fi
  export AWAKE_STATE_DIR="$MNT/state"
  "$AWAKE" on 4h >/dev/null 2>&1
  eq "사전조건: 플래그가 켜졌다" "1" "$(flag)"
  dd if=/dev/zero of="$MNT/filler" bs=1024 count=10000 2>/dev/null || true; sync
  [ -w "$AWAKE_STATE_DIR" ] && ok "사전조건: 권한 비트는 멀쩡하다 (ENOSPC 다움)" \
                            || no "사전조건: 권한 비트는 멀쩡하다" "쓰기가능" "권한 문제"
  err="$("$AWAKE" off 2>&1 >/dev/null || true)"
  lacks "락 경합이라고 «단정»하지 않는다" "$err" "다른 awake 프로세스가 락을"
  has   "최후 수단을 준다"                "$err" "pmset -a disablesleep 0"
  err2="$("$AWAKE" force-off 2>&1 >/dev/null || true)"
  has   "force-off 도 최후 수단을 준다"   "$err2" "pmset -a disablesleep 0"
  # ⚠ 존재하지 않는 .lock 을 지우라고 안내하면 사용자는 따라 해도 아무 일이 없다.
  case "$err" in
    *"rm -rf"*) [ -e "$AWAKE_STATE_DIR/.lock" ] \
                  && ok "rm -rf 를 안내하면 그 대상이 실제로 있다" \
                  || no "rm -rf 를 안내하면 그 대상이 실제로 있다" "존재" "없는 경로를 안내" ;;
    *) ok "rm -rf 를 안내하면 그 대상이 실제로 있다 (안내 안 함)" ;;
  esac
  hdiutil detach -quiet -force "$MNT" >/dev/null 2>&1 || true
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "L2 MAJOR — «만료» 로 버려진 리스도 흔적을 남긴다 (배터리 가드와 대칭)"
# note_forced_release 의 주석은 「가드·만료가 리스를 버렸다는 사실을 남긴다」인데
# 호출자가 배터리 가드 한 곳뿐이었다. 만료 회수·force-off 는 작업이 «살아 있는데도»
# 아무 흔적 없이 리스를 지운다 → 사후 status 가 「아무 일도 없었음」과 구별 불가.
setup
  export AWAKE_RUN_MAX_SECS=2
  "$AWAKE" run /bin/sleep 30 >/dev/null 2>&1 & r=$!
  sleep 1
  eq "사전조건: 실행 중 플래그가 켜졌다" "1" "$(flag)"
  sleep 2.5
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "사전조건: 워치독이 리스를 회수했다" "0" "$(flag)"
  kill -0 $r 2>/dev/null && ok "사전조건: 작업이 아직 살아 있다" \
                         || no "사전조건: 작업이 아직 살아 있다" "생존" "이미 종료(측정 실패)"
  eq "만료 회수도 흔적을 남긴다" "있음" "$(trace)"
  out="$("$AWAKE" status 2>&1 || true)"
  has "status 가 그것을 표면화한다" "$out" "강제 해제"
  kill -9 $r 2>/dev/null; wait $r 2>/dev/null
teardown
setup
  "$AWAKE" run /bin/sleep 30 >/dev/null 2>&1 & r=$!
  sleep 1
  "$AWAKE" force-off >/dev/null 2>&1
  eq "사전조건: force-off 가 해제했다" "0" "$(flag)"
  eq "force-off 도 흔적을 남긴다" "있음" "$(trace)"
  kill -9 $r 2>/dev/null; wait $r 2>/dev/null
teardown
t "L2 대조군 — 사용자가 «스스로» 끈 경우엔 흔적을 남기지 않는다"
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  "$AWAKE" off >/dev/null 2>&1
  eq "정상 해제" "0" "$(flag)"
  eq "흔적 없음" "없음" "$(trace)"
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "L3 MAJOR — 시계가 뒤로 가도 «영구 봉쇄» 되지 않는다"
# ⚠ 이 셀은 한 번 «결함을 명세로 고정»했다. 처음엔 「시계가 뒤로 가도 force-off 가
#   (살아있는 pid 가 쥔) 락을 뚫고 해제한다」로 적었는데, 그건 상호배제를 깨라는
#   요구였다 — 그 수정이 실제로 BLOCKING 회귀를 만들었고(같은 시드 120회에서
#   영구고착 14건), 올바른 수정을 넣으면 이 셀이 우는 상태가 됐다(7R 재실행).
#   요구를 둘로 나눈다: 「살아있는 락을 뺏지 않는다」는 tests/gate7b.sh N1 이,
#   여기서는 「그렇다고 영영 막히지도 않는다」만 잰다.
#   봉쇄를 푸는 것은 «탈취» 가 아니라 «mtime 교정» 이다 — 못 잰 나이를 만나면
#   mtime 을 지금으로 되돌려, 다음 판정부터 상한이 정상 계측된다.
setup
  export AWAKE_LOCK_STALE=1
  mkdir -p "$TMP/back"
  printf '#!/bin/bash\nexec /bin/date -v-27H "$@"\n' >"$TMP/back/date"; chmod +x "$TMP/back/date"
  "$AWAKE" on 1h >/dev/null 2>&1
  eq "사전조건: 플래그가 켜졌다" "1" "$(flag)"
  /bin/sleep 300 & SQUAT=$!
  rm -rf "$AWAKE_STATE_DIR/.lock"; mkdir -p "$AWAKE_STATE_DIR/.lock"
  printf '%s' "$SQUAT" >"$AWAKE_STATE_DIR/.lock/pid"; printf 'x' >"$AWAKE_STATE_DIR/.lock/token"
  touch -t "$(/bin/date -v+2H +%Y%m%d%H%M)" "$AWAKE_STATE_DIR/.lock"   # mtime 이 «미래»
  PATH="$TMP/back:$PATH" "$AWAKE" force-off >/dev/null 2>&1 || true
  m="$(stat -f %m "$AWAKE_STATE_DIR/.lock" 2>/dev/null || printf 0)"
  now_s="$(/bin/date +%s)"
  [ "$m" -le "$now_s" ] && ok "시도가 미래 mtime 을 교정한다 (영구 봉쇄 방지)" \
                        || no "시도가 미래 mtime 을 교정한다 (영구 봉쇄 방지)" "mtime ≤ 현재" "mtime=$m now=$now_s"
  kill -9 $SQUAT 2>/dev/null; wait $SQUAT 2>/dev/null
teardown
t "L3 대조군 — 정상 시계에서 상한 초과 락은 «회수한다»"
setup
  export AWAKE_LOCK_STALE=1
  "$AWAKE" on 1h >/dev/null 2>&1
  /bin/sleep 300 & SQUAT=$!
  rm -rf "$AWAKE_STATE_DIR/.lock"; mkdir -p "$AWAKE_STATE_DIR/.lock"
  printf '%s' "$SQUAT" >"$AWAKE_STATE_DIR/.lock/pid"; printf 'x' >"$AWAKE_STATE_DIR/.lock/token"
  touch -t "$(/bin/date -v-5M +%Y%m%d%H%M)" "$AWAKE_STATE_DIR/.lock"
  "$AWAKE" force-off >/dev/null 2>&1 || true
  eq "정상 시계에서는 상한이 락을 회수한다" "0" "$(flag)"
  kill -9 $SQUAT 2>/dev/null; wait $SQUAT 2>/dev/null
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "L4 MAJOR — 플래그를 못 켜면 run 은 «명령을 실행하지 않았음» 을 알린다"
# 6R J1b 가 상태 디렉토리 경로에만 이 계약을 걸었다. 훨씬 흔한 「sudoers 규칙
# 없음/pmset 실패」 경로에는 없어서, CI 는 rc=1 + 출력 없음을 「내 빌드 실패」로 읽는다.
setup
  export FAKE_PMSET_FAIL_ON=1
  out="$("$AWAKE" run /bin/echo HELLO 2>&1 || true)"
  lacks "사용자 명령이 실행되지 않았다"      "$out" "HELLO"
  has   "명령을 실행하지 않았음을 밝힌다"     "$out" "실행하지 않"
  eq    "상태는 깨끗하게 롤백된다"           "0" "$(flag)"
teardown
t "L4 대조군 — 정상일 때는 명령이 실행되고 그 문구가 없다"
setup
  out="$("$AWAKE" run /bin/echo HELLO 2>&1 || true)"
  has   "명령이 실행된다"        "$out" "HELLO"
  lacks "불필요한 경고가 없다"    "$out" "실행하지 않"
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "L5 MINOR — «expires 앞에서 잘린» 리스는 불사가 되지 않는다 (fail-closed)"
# fail-closed 가 「pid 와 expires 가 둘 다 비었을 때」만이라, pid= 만 쓰이고 잘린
# 리스는 만료도 pid 사망도 없는 «불사 리스»가 되어 워치독이 영영 회수하지 못한다.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  rm -f "$AWAKE_STATE_DIR"/leases/*
  printf 'pid=0\n' >"$AWAKE_STATE_DIR/leases/truncated-1"
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "잘린 리스는 죽은 것으로 본다" "0" "$(flag)"
teardown
t "L5 대조군 — 멀쩡한 «미만료» 리스는 회수하지 않는다"
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "정상 리스는 유지된다" "1" "$(flag)"
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "L6 MINOR — 손상된 흔적 타임스탬프가 raw 셸 에러를 뱉지 않는다"
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  printf '17569 00000\t배터리 가드\n' >"$AWAKE_STATE_DIR/last-forced-release"
  err="$("$AWAKE" status 2>&1 >/dev/null || true)"
  lacks "산술 에러를 뱉지 않는다" "$err" "syntax error"
  out="$("$AWAKE" status 2>&1 || true)"
  has "그래도 그 줄은 보여준다" "$out" "강제 해제"
teardown

t "M1 MAJOR — 검증 층이 «거짓 초록» 을 내지 않는다 (.counts 손상)"
# 7R 검증체계 리뷰어가 쫓던 지점. 실측으로 확인한 것:
#   · 두 세션이 run-all.sh 를 동시에 돌리면 .counts 에 append 가 뒤섞인다.
#   · 키가 하나만 빠져도 docs.sh 는 «rc=0 으로 통과» 한다 — 총계를 계산조차 못 한
#     채 「문서 정합성 통과」를 보고한다. 검증 층 자신이 거짓 초록을 낸다.
#   · .counts 를 source 하므로 손상된 내용이 «셸 명령으로 실행»된다(실측:
#     touch /tmp/... 가 실제로 실행됐다). 데이터 파일을 실행하면 안 된다.
setup
  C="$TMP/counts"
  printf 'core=31\nregressions=99\n' >"$C"          # 나머지 키가 없다 = 중간에 죽은 런
  AWAKE_COUNTS="$C" bash "$ROOT/tests/docs.sh" >/dev/null 2>&1; rc=$?
  eq "키가 빠지면 «측정 실패»(2) 로 끝낸다" "2" "$rc"
teardown
setup
  C="$TMP/counts"; MARK="$TMP/pwned"
  printf 'core=31\ntouch %s\n' "$MARK" >"$C"
  AWAKE_COUNTS="$C" bash "$ROOT/tests/docs.sh" >/dev/null 2>&1 || true
  [ -e "$MARK" ] && no ".counts 의 내용을 «실행»하지 않는다" "미실행" "셸 명령으로 실행됨" \
                 || ok ".counts 의 내용을 «실행»하지 않는다"
teardown
setup
  C="$TMP/counts"
  # 동시 append 의 흔적 — 같은 키가 두 번. 값이 같아도 «두 런이 겹쳤다»는 신호다.
  { grep -h . "$ROOT/tests/.counts"; grep -h . "$ROOT/tests/.counts"; } >"$C" 2>/dev/null || true
  AWAKE_COUNTS="$C" bash "$ROOT/tests/docs.sh" >/dev/null 2>&1; rc=$?
  eq "중복 키(동시 실행 흔적) 도 «측정 실패» 로 본다" "2" "$rc"
teardown
setup
  C="$TMP/counts"
  printf 'core=31\nregressions=9x9\n' >"$C"          # 숫자가 아닌 값
  AWAKE_COUNTS="$C" bash "$ROOT/tests/docs.sh" >/dev/null 2>&1; rc=$?
  eq "값이 숫자가 아니면 «측정 실패» 로 본다" "2" "$rc"
teardown
t "M1 대조군 — 멀쩡한 .counts 는 그대로 통과한다"
setup
  # ⚠ 살아있는 tests/.counts 를 «복사»하면 안 된다 — 전체 실행 중에는 그 파일이
  #   아직 이번 런의 값을 안 담고 있어(마지막에 한 번 쓴다) 대조군이 외부 상태에
  #   의존하게 된다. 실측: 단독으로는 통과하는데 run-all 안에서만 실패했다.
  #   대신 «지금 도는 스위트 목록»에서 유효한 파일을 스스로 만든다.
  C="$TMP/counts"; : >"$C"
  for k in $(awk '/^run_suite /{print $2}' "$ROOT/tests/run-all.sh"); do
    printf '%s=1\n' "$k" >>"$C"
  done
  AWAKE_COUNTS="$C" bash "$ROOT/tests/docs.sh" >/dev/null 2>&1; rc=$?
  # 숫자 검증은 통과하고 «README 수치 대조»에서만 갈리므로 rc 는 0(일치) 또는 1(불일치).
  # 여기서 재는 것은 「손상으로 오판하지 않는다」이므로 2 가 아니면 된다.
  [ "$rc" != "2" ] && ok "멀쩡한 .counts 를 손상으로 오판하지 않는다 (rc=$rc)" \
                   || no "멀쩡한 .counts 를 손상으로 오판하지 않는다" "2 아님" "$rc"
teardown

printf '\n────────────────────────────\n'
printf '7R 오라클 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
