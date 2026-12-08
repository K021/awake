#!/bin/bash
# 7차 재실행(열린 심층 게이트) 발견의 오라클.
#
# ⚠ 수리 «전»에 썼다. 게이트의 재현을 내가 직접 돌려 접지한 뒤 옮겼다.
#
# 이 라운드가 드러낸 가장 아픈 것
# --------------------------------
# 내가 7R 에서 넣은 age_of() 가 «음수 나이 = 한도 초과» 로 돌려주는데, 그 판정이
# 쓰이는 분기는 `kill -0` 이 성공한 «살아있는 정상 소유자» 다. 그래서 시계가
# 2분만 뒤로 가도 건강한 락을 즉시 뺏는다 → 상호배제가 무너지고, 겹친 두
# 임계구역이 「flag=1 인데 소유권 마커 없음」을 만들어 «영구 고착» 이 된다.
#   실측(같은 시드 120회): HEAD 14건 위반 vs 직전 커밋 0건.
#
# 그리고 더 나쁜 것 — 내가 함께 넣은 오라클(gate7 L3)이 «그 결함을 명세로 고정»
# 하고 있었다. 올바른 수정을 넣으면 L3 가 운다. 「직전 수정이 다음 결함을 만든다」가
# 이번엔 오라클 층에서 일어났다.
#
# 그래서 이 오라클은 «두 요구를 동시에» 못박는다:
#   (a) 살아있는 건강한 락을 시계 역행만으로 뺏지 않는다  ← 상호배제
#   (b) 그렇다고 영구 봉쇄되지도 않는다                    ← 원래 L3 의 취지
# 하나만 걸면 반대 방향으로 뒤집힌다. 실제로 그렇게 뒤집혔다.
#
# 실행: tests/gate7b.sh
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
  export HOME="$TMP/home"; mkdir -p "$HOME" "$TMP/shadow" "$TMP/back"
  printf '#!/bin/bash\nexit 1\n' >"$TMP/shadow/sudo"; chmod +x "$TMP/shadow/sudo"
  PATH="$TMP/shadow:$AWAKE_ORIG_PATH"; export PATH
  printf '0\n' >"$TMP/flag"
  export FAKE_PMSET_STATE="$TMP/flag" AWAKE_PMSET="$ROOT/tests/fake-pmset" AWAKE_SUDO="" \
         AWAKE_STATE_DIR="$TMP/state" AWAKE_OSASCRIPT="$ROOT/tests/fake-osascript" \
         FAKE_OSA_LOG="$TMP/osa.log" AWAKE_AGENT_PLIST="$TMP/agent.plist" \
         AWAKE_LAUNCHCTL="$ROOT/tests/fake-launchctl" AWAKE_LOCK_TIMEOUT=3
  unset FAKE_PMSET_SOURCE FAKE_PMSET_BATT FAKE_PMSET_FAIL_ON AWAKE_RUN_MAX_SECS \
        AWAKE_LOCK_STALE 2>/dev/null || true
  mkdir -p "$AWAKE_STATE_DIR/leases"
  # 시계를 2분 뒤로 돌리는 PATH 그림자 (awake 의 now() 는 비수식 date 를 쓴다)
  printf '#!/bin/bash\nexec /bin/date -v-2M "$@"\n' >"$TMP/back/date"; chmod +x "$TMP/back/date"
}
teardown() { [ -n "${SQ:-}" ] && kill -9 "$SQ" 2>/dev/null; SQ=""
             chmod -R u+rwx "$TMP" 2>/dev/null || true; rm -rf "$TMP"; PATH="$AWAKE_ORIG_PATH"; }
flag()  { tr -d '[:space:]' <"$FAKE_PMSET_STATE"; }
token() { cat "$AWAKE_STATE_DIR/.lock/token" 2>/dev/null || printf '없음'; }
# 「살아있는 정상 소유자가 쥔 락」을 만든다
plant_live_lock() {
  /bin/sleep 30 & SQ=$!
  rm -rf "$AWAKE_STATE_DIR/.lock"; mkdir -p "$AWAKE_STATE_DIR/.lock"
  printf '%s' "$SQ" >"$AWAKE_STATE_DIR/.lock/pid"
  printf 'tokA'     >"$AWAKE_STATE_DIR/.lock/token"
}

# ═══════════════════════════════════════════════════════════════════════════
t "N1 BLOCKING — 시계가 뒤로 가도 «살아있는 건강한 락» 을 뺏지 않는다"
setup
  plant_live_lock
  PATH="$TMP/back:$PATH" "$AWAKE" on 1h >/dev/null 2>&1; rc=$?
  eq "락을 못 잡고 정직하게 실패한다" "1" "$rc"
  eq "남의 락 토큰이 온전하다"        "tokA" "$(token)"
  eq "플래그를 건드리지 않았다"        "0" "$(flag)"
teardown
setup
  plant_live_lock
  PATH="$TMP/back:$PATH" "$AWAKE" force-off >/dev/null 2>&1 || true
  eq "force-off 도 남의 락을 뺏지 않는다" "tokA" "$(token)"
teardown

t "N2 BLOCKING — 그렇다고 «영구 봉쇄» 되지도 않는다 (원래 L3 의 취지)"
# 못 잰 나이를 그냥 0 으로 두면 상한이 영영 안 걸린다. 시도가 mtime 을 «지금»으로
# 되돌려, 다음 판정부터는 정상 계측되고 상한이 제때 발동해야 한다.
setup
  plant_live_lock
  touch -t "$(/bin/date -v+1H +%Y%m%d%H%M)" "$AWAKE_STATE_DIR/.lock"   # mtime 이 미래
  PATH="$TMP/back:$PATH" "$AWAKE" on 1h >/dev/null 2>&1 || true
  now_s="$(/bin/date +%s)"; m="$(stat -f %m "$AWAKE_STATE_DIR/.lock" 2>/dev/null || printf 0)"
  [ "$m" -le "$now_s" ] && ok "시도가 미래 mtime 을 교정한다 (영구 봉쇄 방지)" \
                        || no "시도가 미래 mtime 을 교정한다 (영구 봉쇄 방지)" "mtime ≤ 현재" "mtime=$m now=$now_s"
teardown
t "N1·N2 대조군 — 정상 시계에서 «오래된» 락은 상한으로 회수한다"
setup
  export AWAKE_LOCK_STALE=1                 # 절대 상한 30초
  plant_live_lock
  touch -t "$(/bin/date -v-5M +%Y%m%d%H%M)" "$AWAKE_STATE_DIR/.lock"
  "$AWAKE" on 1h >/dev/null 2>&1; rc=$?
  eq "상한 초과 락은 회수하고 성공한다" "0" "$rc"
  eq "플래그가 켜졌다"                  "1" "$(flag)"
teardown
t "N1·N2 대조군 — 정상 시계에서 «갓 잡은» 락은 그대로 존중한다"
setup
  export AWAKE_LOCK_STALE=1
  plant_live_lock
  "$AWAKE" on 1h >/dev/null 2>&1; rc=$?
  eq "갓 잡은 남의 락은 뺏지 않는다" "1" "$rc"
  eq "토큰 온전"                     "tokA" "$(token)"
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "N3 MAJOR — pmset -g 가 «한 번» 실패해도 소유권을 버리지 않는다"
# flag_get 은 항상 $( ) 안에서 불려 die 가 서브셸만 죽인다 → cur="" 가 되고,
# release_locked 이 그것을 「이미 0」으로 읽어 마커를 지운다. 플래그는 1 인 채로.
# 그러면 awake 는 자기가 켠 플래그를 두 번 다시 못 내리고 status 는 그걸
# 「외부 설정」이라 한다 — 이 저장소가 무예외로 못박은 규칙의 정반대다.
setup
  cat >"$TMP/pm" <<'P'
#!/bin/bash
if [ "${1:-}" = "-g" ] && [ "${2:-}" != "batt" ] && [ -e "$FAIL_MARK" ]; then exit 1; fi
exec "$REAL_FAKE_PMSET" "$@"
P
  chmod +x "$TMP/pm"
  export REAL_FAKE_PMSET="$ROOT/tests/fake-pmset" FAIL_MARK="$TMP/failnow" AWAKE_PMSET="$TMP/pm"
  "$AWAKE" on 1h >/dev/null 2>&1
  eq "사전조건: 켜졌다" "1" "$(flag)"
  : >"$TMP/failnow"                       # 이제부터 pmset -g 가 실패한다
  "$AWAKE" off >/dev/null 2>&1 || true
  rm -f "$TMP/failnow"
  [ -e "$AWAKE_STATE_DIR/owned-by-awake" ] && ok "소유권 마커를 «남긴다»" \
    || no "소유권 마커를 «남긴다»" "존재" "삭제됨 (영구고착)"
  "$AWAKE" off >/dev/null 2>&1 || true
  eq "장애가 지나가면 off 로 복구된다" "0" "$(flag)"
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "N4 MINOR — run 은 «락» 을 못 잡았을 때도 미실행을 알린다"
# ACQUIRE_FOR_RUN 이 lock() «뒤»에 세워져 있어 락 실패 경로에 문구가 안 붙었다.
setup
  plant_live_lock
  out="$("$AWAKE" run /bin/echo HELLO 2>&1 || true)"
  lacks "사용자 명령이 실행되지 않았다" "$out" "HELLO"
  has   "미실행을 밝힌다"               "$out" "실행하지 않"
teardown

t "N5 MINOR — PID 재사용 리스로 «작업이 아직 실행 중» 거짓 경보를 내지 않는다"
# 흔적 판정이 kill -0 만 봐서, 만료된 리스의 pid 가 «무관한 살아있는 프로세스»면
# 「그때 돌던 작업이 아직 살아 있다」는 경고가 뜬다. lease_alive 는 pstart 로
# 이미 걸러내는데 흔적 판정만 그 기준을 안 쓴다 — 절반만 고친 전형.
setup
  /bin/sleep 30 & SQ=$!
  printf 'pid=%s\npstart=1\nexpires=%s\ncreated=1\nreason=x\n' "$SQ" "$(( $(/bin/date +%s) - 10 ))" \
    >"$AWAKE_STATE_DIR/leases/reused"
  printf '1\n' >"$FAKE_PMSET_STATE"; : >"$AWAKE_STATE_DIR/owned-by-awake"
  "$AWAKE" _watchdog >/dev/null 2>&1 || true
  [ -f "$AWAKE_STATE_DIR/last-forced-release" ] \
    && no "거짓 경보를 남기지 않는다" "흔적 없음" "«작업 실행 중» 흔적 생성" \
    || ok "거짓 경보를 남기지 않는다"
teardown
t "N5 대조군 — «진짜» 살아있는 작업이면 흔적을 남긴다"
setup
  export AWAKE_RUN_MAX_SECS=2
  "$AWAKE" run /bin/sleep 30 >/dev/null 2>&1 & r=$!
  sleep 1; sleep 2.5
  "$AWAKE" _watchdog >/dev/null 2>&1 || true
  [ -f "$AWAKE_STATE_DIR/last-forced-release" ] && ok "진짜 실행 중이면 흔적을 남긴다" \
    || no "진짜 실행 중이면 흔적을 남긴다" "흔적 있음" "없음"
  kill -9 $r 2>/dev/null; wait $r 2>/dev/null
teardown

t "N6 MINOR — 손상된 expires 가 날 셸 에러를 뱉지 않는다"
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  for f in "$AWAKE_STATE_DIR"/leases/*; do
    [ -f "$f" ] || continue
    sed -i '' 's/^expires=.*/expires=99999999999999999999/' "$f"
  done
  err="$("$AWAKE" status 2>&1 >/dev/null || true)"
  lacks "integer expression 에러가 없다" "$err" "integer expression"
  err2="$("$AWAKE" _watchdog 2>&1 >/dev/null || true)"
  lacks "워치독에서도 없다"              "$err2" "integer expression"
teardown

printf '\n────────────────────────────\n'
printf '7R 게이트 오라클 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
