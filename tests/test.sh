#!/bin/bash
# awake 테스트 — 가짜 pmset을 주입해 실제 시스템 상태를 전혀 건드리지 않는다.
# 실행: tests/test.sh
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
  export AWAKE_SUDO=""                 # 빈 값 → sudo 없이 직접 실행
  export AWAKE_STATE_DIR="$TMP/state"
  export AWAKE_DEFAULT_DURATION="4h"
  export AWAKE_MIN_BATTERY=15
  printf '0\n' >"$FAKE_PMSET_STATE"
}
teardown() { rm -rf "$TMP"; }

flag() { tr -d '[:space:]' <"$FAKE_PMSET_STATE"; }
owned() { [ -e "$AWAKE_STATE_DIR/owned-by-awake" ]; }
leases() { ls "$AWAKE_STATE_DIR/leases" 2>/dev/null | wc -l | tr -d ' '; }

ok()   { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no()   { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"; printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq()   { [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }

t() { printf '\n\033[1m%s\033[0m\n' "$1"; }

# ─────────────────────────────────────────────────────────────────────────────
t "1. 기본 켜기/끄기"
setup
  "$AWAKE" on 1h -r "테스트" >/dev/null
  eq "on 하면 플래그가 1이 된다"           "1" "$(flag)"
  eq "on 하면 리스가 1개 생긴다"            "1" "$(leases)"
  owned && ok "on 하면 소유권 마커가 생긴다" || no "on 하면 소유권 마커가 생긴다" "존재" "없음"
  "$AWAKE" off >/dev/null
  eq "off 하면 플래그가 0이 된다"           "0" "$(flag)"
  eq "off 하면 리스가 0개가 된다"           "0" "$(leases)"
  owned && no "off 하면 소유권 마커가 사라진다" "없음" "존재" || ok "off 하면 소유권 마커가 사라진다"
teardown

# ─────────────────────────────────────────────────────────────────────────────
t "2. 남의 설정 보호 — 2026-08-28 사고의 회귀 테스트"
# 사건: 사용자가 sudo pmset -a disablesleep 1 로 직접 켜둔 것을,
#       조사 스크립트가 무조건 0으로 되돌려 덮어썼다.
setup
  printf '1\n' >"$FAKE_PMSET_STATE"        # 외부 주체가 이미 켜둔 상태
  "$AWAKE" on 1h >/dev/null 2>&1
  owned && no "외부가 켠 플래그에는 소유권을 주장하지 않는다" "마커 없음" "마커 생성됨" \
         || ok "외부가 켠 플래그에는 소유권을 주장하지 않는다"
  "$AWAKE" off >/dev/null
  eq "off 해도 외부가 켠 플래그는 끄지 않는다"   "1" "$(flag)"

  "$AWAKE" force-off >/dev/null
  eq "force-off 는 외부 플래그도 강제로 끈다"    "0" "$(flag)"
teardown

# ─────────────────────────────────────────────────────────────────────────────
t "3. run — 명령 수명에 묶인 자동 해제"
setup
  "$AWAKE" run bash -c 'exit 0' >/dev/null
  eq "run 이 끝나면 플래그가 0으로 돌아온다"     "0" "$(flag)"
  eq "run 이 끝나면 리스가 남지 않는다"          "0" "$(leases)"

  "$AWAKE" run bash -c 'exit 42' >/dev/null; rc=$?
  eq "run 은 명령의 종료코드를 보존한다"         "42" "$rc"
  eq "명령이 실패해도 플래그는 해제된다"         "0" "$(flag)"

  "$AWAKE" run bash -c "[ \"\$(cat '$FAKE_PMSET_STATE' | tr -d '[:space:]')\" = 1 ]" >/dev/null
  eq "run 이 도는 동안에는 플래그가 1이다"       "0" "$?"
teardown

# ─────────────────────────────────────────────────────────────────────────────
t "4. run 중 강제 종료(SIGTERM) — 해제 확인 (TERM trap 자체는 regressions.sh R5 가 검증)"
setup
  "$AWAKE" run sleep 30 >/dev/null 2>&1 &
  runner=$!
  sleep 1
  eq "run 중에는 플래그가 1이다"                 "1" "$(flag)"
  kill -TERM $runner 2>/dev/null
  wait $runner 2>/dev/null
  sleep 0.5
  eq "SIGTERM 을 받아도 플래그가 해제된다"       "0" "$(flag)"
teardown

# ─────────────────────────────────────────────────────────────────────────────
t "5. 워치독 — 만료·죽은 프로세스 회수"
setup
  "$AWAKE" on 1h >/dev/null
  # 리스를 과거 시각으로 만료시킨다
  for f in "$AWAKE_STATE_DIR"/leases/*; do
    sed -i '' "s/^expires=.*/expires=$(( $(date +%s) - 10 ))/" "$f"
  done
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "워치독이 만료 리스를 회수하고 플래그를 내린다" "0" "$(flag)"

  # 죽은 pid 에 묶인 리스
  "$AWAKE" on 1h >/dev/null
  sleep 30 & dead=$!; kill $dead 2>/dev/null; wait $dead 2>/dev/null
  for f in "$AWAKE_STATE_DIR"/leases/*; do
    sed -i '' "s/^pid=.*/pid=$dead/" "$f"
  done
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "워치독이 죽은 프로세스의 리스를 회수한다"      "0" "$(flag)"
teardown

# ─────────────────────────────────────────────────────────────────────────────
t "6. 배터리 가드 — 이동 중 방전 보호"
setup
  "$AWAKE" on forever >/dev/null 2>&1
  export FAKE_PMSET_SOURCE="Battery Power"
  export FAKE_PMSET_BATT=10
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "배터리 10% + 방전 중이면 강제 해제한다"        "0" "$(flag)"

  # AC 전원이면 낮은 배터리라도 유지
  teardown; setup    # teardown 없이 setup 을 다시 부르면 TMP 디렉토리가 샌다
  "$AWAKE" on forever >/dev/null 2>&1
  export FAKE_PMSET_SOURCE="AC Power"
  export FAKE_PMSET_BATT=5
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "충전 중이면 배터리가 낮아도 유지한다"          "1" "$(flag)"
teardown

# ─────────────────────────────────────────────────────────────────────────────
t "7. 여러 리스 공존 — 하나가 빠져도 유지"
setup
  "$AWAKE" on 1h -r "수동" >/dev/null
  "$AWAKE" run bash -c "
    export AWAKE_PMSET='$FAKE' AWAKE_SUDO='' AWAKE_STATE_DIR='$AWAKE_STATE_DIR' FAKE_PMSET_STATE='$FAKE_PMSET_STATE'
    '$AWAKE' off >/dev/null
    [ \"\$(cat '$FAKE_PMSET_STATE' | tr -d '[:space:]')\" = 1 ]
  " >/dev/null
  eq "run 리스가 살아있으면 off 해도 안 꺼진다"      "0" "$?"
  eq "run 이 끝나면 비로소 꺼진다"                   "0" "$(flag)"
teardown

# ─────────────────────────────────────────────────────────────────────────────
t "8. 시간 파싱"
setup
  "$AWAKE" on 90s >/dev/null
  left=$(( $(awk -F= '/^expires=/{print $2}' "$AWAKE_STATE_DIR"/leases/*) - $(date +%s) ))
  [ "$left" -ge 85 ] && [ "$left" -le 90 ] && ok "90s → 90초" || no "90s → 90초" "85~90" "$left"
  "$AWAKE" force-off >/dev/null

  "$AWAKE" on 2h >/dev/null
  left=$(( $(awk -F= '/^expires=/{print $2}' "$AWAKE_STATE_DIR"/leases/*) - $(date +%s) ))
  [ "$left" -ge 7195 ] && [ "$left" -le 7200 ] && ok "2h → 7200초" || no "2h → 7200초" "7195~7200" "$left"
  "$AWAKE" force-off >/dev/null

  "$AWAKE" on forever >/dev/null 2>&1
  eq "forever → expires=0"  "0" "$(awk -F= '/^expires=/{print $2}' "$AWAKE_STATE_DIR"/leases/*)"
  "$AWAKE" force-off >/dev/null

  "$AWAKE" on 15 >/dev/null
  left=$(( $(awk -F= '/^expires=/{print $2}' "$AWAKE_STATE_DIR"/leases/*) - $(date +%s) ))
  [ "$left" -ge 895 ] && [ "$left" -le 900 ] && ok "단위 없는 15 → 15분" || no "단위 없는 15 → 15분" "895~900" "$left"
  "$AWAKE" force-off >/dev/null

  "$AWAKE" on bogus >/dev/null 2>&1 && no "잘못된 형식은 거부한다" "실패" "성공" || ok "잘못된 형식은 거부한다"
teardown

# ─────────────────────────────────────────────────────────────────────────────
t "9. status 출력"
setup
  out="$("$AWAKE" status)"
  case "$out" in *"꺼짐"*) ok "초기 상태는 꺼짐으로 표시된다" ;; *) no "초기 상태는 꺼짐으로 표시된다" "꺼짐" "$out" ;; esac
  "$AWAKE" on 1h -r "AI 학습" >/dev/null
  out="$("$AWAKE" status)"
  case "$out" in *"AI 학습"*) ok "사유가 status 에 표시된다" ;; *) no "사유가 status 에 표시된다" "AI 학습" "$out" ;; esac
  case "$out" in *"소유권                  : awake"*) ok "소유권이 awake 로 표시된다" ;; *) no "소유권이 awake 로 표시된다" "awake" "$out" ;; esac

  printf '1\n' >"$FAKE_PMSET_STATE"; rm -f "$AWAKE_STATE_DIR/owned-by-awake"
  out="$("$AWAKE" status)"
  case "$out" in *"awake 아님"*) ok "외부 소유는 경고로 표시된다" ;; *) no "외부 소유는 경고로 표시된다" "awake 아님" "$out" ;; esac
teardown

# ─────────────────────────────────────────────────────────────────────────────
printf '\n────────────────────────────\n'
printf '통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
