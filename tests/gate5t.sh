#!/bin/bash
# 5차 적대 리뷰(테스트 완전성) 발견의 오라클 — «알림이 사용자에게 닿는가».
#
# ⚠ 수리 «전»에 썼다. 리뷰어가 뮤테이션으로 보인 재현을 그대로 옮겼다.
#
# 무엇을 재는가 — 자기 흔적이 아니라 «외부에서 관측 가능한 효과»
# ---------------------------------------------------------------
# 이 저장소는 같은 병을 두 번 앓았다:
#   · 2026-09-02: run_timeout 이 사라지면서 notify 가 `command not found` 를
#     `|| true` 로 삼켰다. «모든 알림이 무음 실패»했는데, 테스트는 awake 자신이
#     남긴 로그 문자열만 세고 있어 전부 초록이었다.
#   · 5R: notify 호출 5곳 중 4곳에 외부 오라클이 없었다. 리뷰어가 그 넷을 통째로
#     무음화한 뮤턴트를 심었더니 9개 스위트가 «전부 초록»이었다(실측).
# 그래서 여기서는 로그가 아니라 «가짜 osascript 가 실제로 불렸는가»를 단언한다.
#
# 그리고 그중 하나는 아예 «도달 불가능한 죽은 코드»였다 — 두 리뷰어가 독립적으로
# 같은 자리를 지목했다:
#     before="$(lease_count count)"   # 살아있는 리스만 센다 → 만료분은 애초에 0
#     release_locked                  # 죽은 리스만 prune
#     after="$(lease_count count)"    # 여전히 0
#     if [ "$before" != "$after" ] ...   ← 구조적으로 항상 거짓
# 2R 이 「grep -c 탓에 before≠after 가 항상 참」을 고치면서 «항상 거짓»으로
# 과잉교정했다. 사용자는 자동 해제 알림을 영원히 못 받는다.
#
# 실행: tests/gate5t.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AWAKE_ORIG_PATH="$PATH"
AWAKE="${AWAKE_BIN:-$ROOT/bin/awake}"

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"
       printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq() { [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }
has(){ case "$2" in *"$3"*) ok "$1" ;; *) no "$1" "$3 포함" "[$2]" ;; esac; }
t()  { printf '\n\033[1m%s\033[0m\n' "$1"; }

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
  : >"$TMP/osa.log"
}
teardown() { rm -rf "$TMP"; PATH="$AWAKE_ORIG_PATH"; }
flag() { tr -d '[:space:]' <"$FAKE_PMSET_STATE"; }
osa()  { cat "$TMP/osa.log" 2>/dev/null || printf ''; }
fired(){ [ -s "$TMP/osa.log" ]; }
expire_all() {
  local f
  for f in "$AWAKE_STATE_DIR"/leases/*; do
    [ -f "$f" ] || continue
    sed -i '' "s/^expires=.*/expires=$(( $(date +%s) - 10 ))/" "$f"
  done
}

# ═══════════════════════════════════════════════════════════════════════════
t "N1 «자동 해제» — 워치독이 만료 리스를 회수하면 사용자에게 알린다"
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  expire_all
  : >"$TMP/osa.log"
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "사전조건: 워치독이 실제로 해제했다" "0" "$(flag)"
  fired && ok "osascript 가 실제로 호출된다" \
        || no "osascript 가 실제로 호출된다" "호출됨" "호출 안 됨 (무음 실패)"
  has "알림이 «자동 해제» 를 알린다" "$(osa)" "자동 해제"
teardown

t "N1 대조군 — 아무 일도 없으면 «알리지 않는다» (매 60초 알림 폭탄 금지)"
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  : >"$TMP/osa.log"
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "사전조건: 플래그는 켜진 채" "1" "$(flag)"
  fired && no "조용히 지나간다" "알림 없음" "[$(osa)]" || ok "조용히 지나간다"
teardown

t "N2 «보호 해제됨» — 작업 중인데 외부가 껐으면 알린다 (최후 안전망)"
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  printf '0\n' >"$FAKE_PMSET_STATE"          # 외부 주체가 껐다
  : >"$TMP/osa.log"
  "$AWAKE" _watchdog >/dev/null 2>&1
  fired && ok "osascript 가 실제로 호출된다" \
        || no "osascript 가 실제로 호출된다" "호출됨" "호출 안 됨 (무음 실패)"
  has "알림이 «보호 해제됨» 을 알린다" "$(osa)" "보호 해제됨"
teardown

t "N3 «배터리 경고» — 남의 플래그는 못 끄지만 경고는 한다"
setup
  printf '1\n' >"$FAKE_PMSET_STATE"          # 외부 소유 (소유권 마커 없음)
  export FAKE_PMSET_SOURCE="Battery Power" FAKE_PMSET_BATT=5
  : >"$TMP/osa.log"
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "대조군: 남의 플래그는 끄지 않는다" "1" "$(flag)"
  has "알림이 «배터리 경고» 다" "$(osa)" "배터리 경고"
teardown

t "N4 «배터리 경고» — 저전력에서 해제에 «실패»해도 알린다"
setup
  "$AWAKE" on forever >/dev/null 2>&1
  export FAKE_PMSET_SOURCE="Battery Power" FAKE_PMSET_BATT=5 FAKE_PMSET_FAIL_ON=0
  : >"$TMP/osa.log"
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "사전조건: 해제가 실제로 실패했다" "1" "$(flag)"
  has "해제 실패도 «배터리 경고» 로 알린다" "$(osa)" "배터리 경고"
teardown

t "N5 «편승» — 남이 켜둔 플래그에 편승 중임을 stderr 로 알린다"
# 이 경고가 없으면 사용자는 awake off 로 꺼질 거라 믿는다(실제로는 안 꺼진다).
setup
  printf '1\n' >"$FAKE_PMSET_STATE"
  err="$("$AWAKE" on 1h 2>&1 >/dev/null || true)"
  has "편승 사실을 알린다" "$err" "편승"
teardown

printf '\n────────────────────────────\n'
printf '5R 알림 오라클 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
