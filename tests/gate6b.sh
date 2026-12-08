#!/bin/bash
# 6차 «열린 심층 게이트» 발견의 오라클.
#
# ⚠ 수리 «전»에 썼다. 게이트가 낸 재현을 내가 직접 돌려 접지한 뒤 옮겼다.
#
# 주입 방법에 대하여 — 「-w 는 참인데 파일 생성만 실패」
# ------------------------------------------------------
# 이 라운드의 결함 여럿이 「상태 디렉토리는 쓸 수 있는데 리스 파일 생성만 실패」
# (디스크풀·쿼터 등가)에서만 드러난다. 예전 오라클들은 상태 디렉토리를 chmod 555
# 로 막아 주입했는데, 6R 에서 ensure_dirs 가 그걸 «먼저» 잡게 되면서 측정하려던
# 코드에 도달조차 못 하게 됐다(= 오라클이 조용히 공허해졌다).
#   → leases 디렉토리를 chmod 600 으로 둔다: 실행(검색) 권한이 없어 파일 생성은
#     실패하지만 [ -w ] 는 참이라 ensure_dirs 를 통과한다(실측으로 확인한 조합).
#
# 실행: tests/gate6b.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AWAKE_ORIG_PATH="$PATH"
AWAKE="${AWAKE_BIN:-$ROOT/bin/awake}"

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"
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
         AWAKE_LAUNCHCTL="$ROOT/tests/fake-launchctl"
  unset FAKE_PMSET_SOURCE FAKE_PMSET_BATT FAKE_PMSET_FAIL_ON 2>/dev/null || true
}
teardown() { chmod -R u+rwx "$TMP" 2>/dev/null || true; rm -rf "$TMP"; PATH="$AWAKE_ORIG_PATH"; }
flag()   { tr -d '[:space:]' <"$FAKE_PMSET_STATE"; }
marker() { [ -e "$AWAKE_STATE_DIR/owned-by-awake" ] && printf '있음' || printf '없음'; }
# 「-w 는 참인데 파일 생성만 실패」 — 위 머리말 참조
break_leases()  { mkdir -p "$AWAKE_STATE_DIR/leases"; chmod 600 "$AWAKE_STATE_DIR/leases"; }
unbreak_leases(){ chmod 700 "$AWAKE_STATE_DIR/leases" 2>/dev/null || true; }

# ═══════════════════════════════════════════════════════════════════════════
t "K1 MAJOR — 롤백이 «실패»하면 소유권 마커를 남긴다 (영구 고착 금지)"
# 이 프로젝트가 «예외 없음»으로 못박은 규칙: 플래그를 내리지 못했으면 마커를 남긴다.
# 남기지 않으면 awake 는 자기가 켠 플래그를 두 번 다시 못 내리고, status 는
# 그것을 「외부 설정」이라고 사용자에게 뒤집어씌운다 — 이 도구가 존재하는 이유의 정반대.
# 형제 호출부(release_locked·force-off·배터리 가드·uninstall)는 전부 가드돼 있고
# 여기만 빠져 있었다(3R 도입 후 세 라운드를 통과).
setup
  break_leases
  export FAKE_PMSET_FAIL_ON=0          # 롤백(pmset 0)도 실패한다
  "$AWAKE" on 1h >/dev/null 2>&1
  eq "플래그가 켜진 채 남았다 (전제)" "1" "$(flag)"
  eq "소유권 마커를 «남긴다»"        "있음" "$(marker)"
  out="$("$AWAKE" status 2>&1 || true)"
  lacks "status 가 «외부 설정» 이라 하지 않는다" "$out" "awake 아님"
  unset FAKE_PMSET_FAIL_ON
  "$AWAKE" off >/dev/null 2>&1
  eq "장애 해소 후 off 로 복구된다" "0" "$(flag)"
  unbreak_leases
teardown
t "K1 대조군 — 롤백이 «성공»하면 마커를 지운다 (원상복구)"
setup
  break_leases
  "$AWAKE" on 1h >/dev/null 2>&1
  eq "플래그가 되돌려졌다"     "0" "$(flag)"
  eq "마커도 지워졌다"        "없음" "$(marker)"
  unbreak_leases
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "K2 MAJOR — awake 자신의 해제를 «외부(미상)» 으로 기록하지 않는다"
# who 의 주체 추적은 이 제품이 내세우는 차별점이다. 그런데 가장 흔한 전이인
# release_locked 의 1→0 에 ACTOR_HINT 가 없어, `awake off` 한 번마다
# 「외부의 미상 주체가 전원 설정을 만졌다」는 줄이 쌓였다.
setup
  "$AWAKE" on 1h -r "야간 빌드" >/dev/null 2>&1
  "$AWAKE" off >/dev/null 2>&1
  out="$("$AWAKE" who 2>&1 || true)"
  lacks "off 가 «외부(미상)» 로 남지 않는다" "$out" "외부(미상)"
  has   "awake 가 한 일로 기록된다"          "$out" "awake"
teardown
setup
  "$AWAKE" on 1s -r "짧은 작업" >/dev/null 2>&1
  sleep 1.5
  "$AWAKE" _watchdog >/dev/null 2>&1
  out="$("$AWAKE" who 2>&1 || true)"
  lacks "워치독 자동 회수도 «외부(미상)» 이 아니다" "$out" "외부(미상)"
teardown
t "K2 대조군 — «진짜» 외부 변경은 여전히 외부로 기록된다"
setup
  # ⚠ 전이를 «관측»하는 것은 워치독이다(status 는 읽기만 한다). 처음에 이걸
  #   status 로 짰다가 대조군이 헛돌았다 — 대조군도 접지가 필요하다.
  "$AWAKE" _watchdog >/dev/null 2>&1     # 관측 기준점
  printf '1\n' >"$FAKE_PMSET_STATE"      # awake 리스 없이 «외부» 주체가 켰다
  "$AWAKE" _watchdog >/dev/null 2>&1
  out="$("$AWAKE" who 2>&1 || true)"
  has "외부 변경은 외부로 남는다" "$out" "외부(미상)"
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "K3 MINOR — 강제 해제 경고가 «해소되면 사라진다» (상시 경보 금지)"
# 6R 에서 내가 넣은 흔적 파일에 지우는 코드가 없었다. 충전에 복귀해 다시 켜도
# 「⚠ 강제 해제 있었음」이 영원히 남아, 옆의 진짜 경고까지 무뎌진다.
setup
  "$AWAKE" on 4h >/dev/null 2>&1
  export FAKE_PMSET_SOURCE="Battery Power" FAKE_PMSET_BATT=5
  "$AWAKE" _watchdog >/dev/null 2>&1
  out="$("$AWAKE" status 2>&1 || true)"
  has "가드 직후에는 경고가 뜬다" "$out" "강제 해제"
  unset FAKE_PMSET_SOURCE FAKE_PMSET_BATT
  "$AWAKE" on 1h >/dev/null 2>&1          # 사용자가 상황을 해소하고 다시 켰다
  out2="$("$AWAKE" status 2>&1 || true)"
  lacks "다시 켜면 경고가 사라진다" "$out2" "강제 해제"
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "K4 MINOR — 「보호 해제됨」 알림이 매 틱 반복되지 않는다 (알림 폭탄 금지)"
# 1R 이 겪은 「60초마다 알림」의 재발형이다. awake on 4h 중이면 240개 배너가 된다.
setup
  "$AWAKE" on 4h >/dev/null 2>&1
  printf '0\n' >"$FAKE_PMSET_STATE"      # 외부가 껐다 — 리스는 살아 있다
  : >"$FAKE_OSA_LOG"
  for _ in 1 2 3 4 5 6; do "$AWAKE" _watchdog >/dev/null 2>&1; done
  n="$(grep -c "보호 해제됨" "$FAKE_OSA_LOG" 2>/dev/null || printf 0)"
  [ "$n" -le 2 ] && ok "6틱에 알림 ${n}건 (반복 억제됨)" \
                 || no "6틱에도 알림이 2건 이하" "2건 이하" "${n}건"
teardown

t "K5 MINOR — 워치독의 해제 «실패» 도 사용자에게 닿는다 (배터리 가드와 대칭)"
# 같은 워치독의 배터리 가드 경로는 실패 시 알린다. 만료 회수 경로만 무음이었다 —
# warn 은 launchd 의 로그 파일로만 가서 아무도 안 본다.
setup
  "$AWAKE" on 1s >/dev/null 2>&1
  sleep 1.5
  export FAKE_PMSET_FAIL_ON=0
  : >"$FAKE_OSA_LOG"
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "사전조건: 해제가 실제로 실패했다" "1" "$(flag)"
  [ -s "$FAKE_OSA_LOG" ] && ok "실패를 알림으로 알린다" \
                         || no "실패를 알림으로 알린다" "알림 있음" "무음"
teardown

printf '\n────────────────────────────\n'
printf '6R 게이트 오라클 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
