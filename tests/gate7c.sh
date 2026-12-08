#!/bin/bash
# 7차 «검증 체계» 리뷰 발견의 오라클.
#
# ⚠ 수리 «전»에 썼다. 리뷰어의 재현을 직접 돌려 접지한 뒤 옮겼다.
#
# 이 라운드가 겨눈 것 — 「이 스위트가 초록이라는 것이 무엇을 보증하는가」
# ----------------------------------------------------------------------
# 검증 층 자신이 거짓 초록을 내고 있었다:
#   · docs.sh 의 «알 수 없는 줄» 가드가 한 번도 발화한 적이 없다. NEEDED 끝의
#     공백이 정규식에 «빈 대안» 을 만들어 BSD grep 이 rc=2 로 거부하는데,
#     2>/dev/null 과 ${extra:-0} 이 그걸 0 으로 뭉갠다 — 이 파일이 스스로 금지한
#     「측정 실패를 통과로 뭉개기」를 내가 그대로 저질렀다(7R 실측).
#   · docs.sh 는 «검증 도구 자신의 수치» 를 구조적으로 못 본다. run_suite 밖이라
#     D3 가 안 보고, 그래서 README 가 「뮤턴트 20종」이라 적은 채 실제 32종이
#     되도록 계속 초록이었다(오차 12).
#
# 실행: tests/gate7c.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AWAKE_ORIG_PATH="$PATH"
AWAKE="${AWAKE_BIN:-$ROOT/bin/awake}"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no()  { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"
        printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq()  { [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }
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
  unset FAKE_PMSET_SOURCE FAKE_PMSET_BATT FAKE_PMSET_FAIL_ON AWAKE_RUN_MAX_SECS 2>/dev/null || true
}
teardown() { rm -rf "$TMP"; PATH="$AWAKE_ORIG_PATH"; }
# 지금 도는 스위트 목록으로 «유효한» .counts 를 만든다
mkcounts() { : >"$1"; for k in $(awk '/^run_suite /{print $2}' "$ROOT/tests/run-all.sh"); do
               printf '%s=1\n' "$k" >>"$1"; done; }

# ═══════════════════════════════════════════════════════════════════════════
t "O1 MAJOR — .counts 의 «알 수 없는 줄» 을 실제로 잡는다 (fail-open 금지)"
setup
  C="$TMP/counts"; mkcounts "$C"; printf 'GARBAGE\n' >>"$C"
  AWAKE_COUNTS="$C" bash "$ROOT/tests/docs.sh" >/dev/null 2>&1; rc=$?
  eq "쓰레기 줄이 있으면 «측정 실패»(2)" "2" "$rc"
teardown
setup
  C="$TMP/counts"; mkcounts "$C"; printf 'core999=5\n' >>"$C"
  AWAKE_COUNTS="$C" bash "$ROOT/tests/docs.sh" >/dev/null 2>&1; rc=$?
  eq "모르는 키가 있으면 «측정 실패»(2)" "2" "$rc"
teardown
t "O1 대조군 — 멀쩡한 .counts 는 손상으로 오판하지 않는다"
setup
  C="$TMP/counts"; mkcounts "$C"
  AWAKE_COUNTS="$C" bash "$ROOT/tests/docs.sh" >/dev/null 2>&1; rc=$?
  [ "$rc" != "2" ] && ok "정상 파일을 손상으로 보지 않는다 (rc=$rc)" \
                   || no "정상 파일을 손상으로 보지 않는다" "2 아님" "$rc"
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "O2 MAJOR — 문서가 주장하는 «뮤턴트 종수» 가 명세와 일치한다"
# run_suite 밖이라 D3 가 구조적으로 못 본다 → 뮤턴트를 조용히 지워도 초록이었다.
# 수렴 주장의 «토대» 자체가 감시되지 않던 셈이다.
n="$(grep -c '"suite":' "$ROOT/tests/mutants.json")"
for doc in README.md README.ko.md; do
  got="$(grep -oE '(re-plants|되돌린 보호|매 실행마다) [0-9]+' "$ROOT/$doc" \
         | grep -oE '[0-9]+' | head -1)"
  eq "${doc} 의 뮤턴트 종수" "$n" "${got:-없음}"
done

# ═══════════════════════════════════════════════════════════════════════════
t "O3 명세구멍 — 소유권 주장은 «0→1 전이» 에만 묶인다"
# elif [ "$before" != "1" ] 를 지우면 두 번째 on 도 「소유권 획득」을 기록한다.
# 그러면 raised=1 이 서서, 두 번째 획득의 리스 생성이 실패할 때 «살아있는 첫
# 리스가 있는데도» 플래그를 0 으로 롤백한다.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  "$AWAKE" on 1h >/dev/null 2>&1
  n="$(grep -c '소유권 획득' "$AWAKE_STATE_DIR/awake.log" 2>/dev/null)"; n="${n:-0}"
  eq "두 번 켜도 소유권 획득은 «한 번»" "1" "$n"
teardown

t "O4 명세구멍 — 리스에 프로세스 지문(pstart)이 «실제로 기록» 된다"
# lease_alive 는 [ -n "$pstart" ] 조건이라, 쓰기 쪽이 비면 PID 재사용 방어가
# 모든 실제 리스에서 «조용히» 꺼진다. 오라클은 「일치하면 산다」 방향만 재고
# 「기록 자체가 있는가」를 안 쟀다.
setup
  "$AWAKE" run /bin/sleep 5 >/dev/null 2>&1 & r=$!
  sleep 1
  ps0=""
  for f in "$AWAKE_STATE_DIR"/leases/*; do
    [ -f "$f" ] || continue
    ps0="$(sed -n 's/^pstart=//p' "$f" | head -1)"
  done
  # ⚠ pstart 는 «숫자가 아니라» ps -o lstart= 의 날짜 문자열이다(실측:
  #   "Fri Sep 4 01:10:50 2026"). 처음에 숫자로 단언했다가 제품이 아니라 내
  #   오라클이 틀린 것을 확인했다 — 재는 것은 「비어 있지 않다」이다.
  [ -n "$ps0" ] && ok "run 리스에 pstart 가 기록된다" \
                || no "run 리스에 pstart 가 기록된다" "비어있지 않음" "[비어있음]"
  kill -9 $r 2>/dev/null; wait $r 2>/dev/null
teardown
t "O4 대조군 — 지문이 «어긋나면» 죽은 것으로 본다"
setup
  /bin/sleep 30 & SQ=$!
  printf 'pid=%s\npstart=1\nexpires=%s\ncreated=1\nreason=x\n' "$SQ" "$(( $(date +%s) + 3600 ))" \
    >"$AWAKE_STATE_DIR/leases/mismatch" 2>/dev/null || \
    { mkdir -p "$AWAKE_STATE_DIR/leases"
      printf 'pid=%s\npstart=1\nexpires=%s\ncreated=1\nreason=x\n' "$SQ" "$(( $(date +%s) + 3600 ))" \
        >"$AWAKE_STATE_DIR/leases/mismatch"; }
  printf '1\n' >"$FAKE_PMSET_STATE"; : >"$AWAKE_STATE_DIR/owned-by-awake"
  "$AWAKE" _watchdog >/dev/null 2>&1 || true
  eq "지문 불일치 리스는 회수된다" "0" "$(tr -d '[:space:]' <"$FAKE_PMSET_STATE")"
  kill -9 $SQ 2>/dev/null; wait $SQ 2>/dev/null
teardown

printf '\n────────────────────────────\n'
printf '7R 검증체계 오라클 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
