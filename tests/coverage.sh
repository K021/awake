#!/bin/bash
# awake 커버리지 테스트 — 뮤테이션 감사에서 «살아남은» 고의 결함을 겨냥한다.
#
# 2026-08-28 테스트 완전성 리뷰: 고의 결함 54개 중 29개(54%)가 기존 스위트를
# 통과했다. 이 파일은 그 생존자들을 죽이기 위한 것이다. 각 테스트에 뮤턴트 ID를
# 달아 두었다 — 그 결함을 심었을 때 «실패해야» 값어치가 있다.
#
# 실행: tests/coverage.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AWAKE_ORIG_PATH="$PATH"   # setup 이 매번 prepend 해도 PATH 가 자라지 않도록 원본을 1회 캡처
AWAKE="${AWAKE_BIN:-$ROOT/bin/awake}"
FAKE="$ROOT/tests/fake-pmset"
FAKE_LC="$ROOT/tests/fake-launchctl"
FIX="$ROOT/tests/fixtures"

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
  export FAKE_PMSET_STATE="$TMP/flag"
  export FAKE_PMSET_BATT=100
  export FAKE_PMSET_SOURCE="AC Power"
  export AWAKE_PMSET="$FAKE"
  export AWAKE_SUDO=""
  export AWAKE_LAUNCHCTL="$FAKE_LC"
  export AWAKE_OSASCRIPT="$ROOT/tests/fake-osascript"
  export FAKE_OSA_LOG="$TMP/osa.log"
  export FAKE_LAUNCHCTL_LOG="$TMP/launchctl.log"
  export FAKE_LAUNCHCTL_REGISTERED=0
  export AWAKE_STATE_DIR="$TMP/state"
  export AWAKE_SUDOERS_DIR="$TMP"          # 봉인 디렉토리 (프로덕션은 /etc/sudoers.d 고정)
  export AWAKE_SUDOERS_PATH="$TMP/sudoers-awake"
  export AWAKE_AGENT_LABEL="com.test.awake"
  export AWAKE_AGENT_PLIST="$TMP/agent.plist"
  export AWAKE_PM_PLIST="$FAKE_PMSET_STATE"      # mtime 을 결정적으로 관측하기 위해
  export AWAKE_AUDIT_SUDOERS="$TMP/sudoers-audit"
  export AWAKE_AUDIT_LOG="$HOME/awake-sudo.log"   # 허용목록이 /var/log·홈 아래로 좁혀졌다(5R)
  unset FAKE_PMSET_FAIL_ON FAKE_PMSET_DELAY FAKE_PMSET_NO_BATTERY \
        FAKE_PMSET_PAD FAKE_PMSET_G_FILE FAKE_PMSET_BATT_FILE \
        AWAKE_DEFAULT_DURATION AWAKE_MIN_BATTERY 2>/dev/null || true
  printf '0\n' >"$FAKE_PMSET_STATE"
}
teardown() { rm -rf "$TMP"; }

flag()   { tr -d '[:space:]' <"$FAKE_PMSET_STATE"; }
owned()  { [ -e "$AWAKE_STATE_DIR/owned-by-awake" ]; }
leases() { ls "$AWAKE_STATE_DIR/leases" 2>/dev/null | grep -cv '^\.tmp\.' | tr -d ' '; }
expires_of() { awk -F= '/^expires=/{print $2; exit}' "$AWAKE_STATE_DIR"/leases/* 2>/dev/null; }

ok() { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"; printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq() { [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }
has(){ case "$2" in *"$3"*) ok "$1" ;; *) no "$1" "$3 포함" "$2" ;; esac; }
t()  { printf '\n\033[1m%s\033[0m\n' "$1"; }

# ═════════════════════════════════════════════════════════════════════════════
t "C1 [M14] 배터리 가드도 소유권을 존중한다 (F6 회귀 — 워치독 경로)"
# 기존 회귀 테스트 2는 off 경로만 덮었다. 워치독의 배터리 가드에는 같은
# 회귀 테스트가 없어서 '소유권 검사 제거' 뮤턴트가 살아남았다.
setup
  printf '1\n' >"$FAKE_PMSET_STATE"        # 외부 주체가 켜둔 플래그
  export FAKE_PMSET_SOURCE="Battery Power"
  export FAKE_PMSET_BATT=5                 # 임계 미만
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "배터리가 바닥이어도 남의 플래그는 끄지 않는다"  "1" "$(flag)"
teardown

t "C1b 소유한 플래그는 배터리 가드가 끈다 (대조군)"
setup
  export FAKE_PMSET_SOURCE="Battery Power"
  export FAKE_PMSET_BATT=5
  "$AWAKE" on forever >/dev/null 2>&1
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "소유한 플래그는 해제된다"  "0" "$(flag)"
  eq "리스도 함께 정리된다"      "0" "$(leases)"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C2 [M42·M43·M51] on 의 기본값과 분 단위"
setup
  "$AWAKE" on >/dev/null 2>&1                    # 무인자 = 기본 4h
  left=$(( $(expires_of) - $(date +%s) ))
  [ "$left" -ge 14395 ] && [ "$left" -le 14400 ] \
    && ok "무인자 on 은 기본 4시간 (무한 아님)" || no "무인자 on 은 기본 4시간" "14395~14400" "$left"
  "$AWAKE" force-off >/dev/null 2>&1

  "$AWAKE" on 30m >/dev/null 2>&1                # 분 단위 — 한 번도 실행된 적 없던 분기
  left=$(( $(expires_of) - $(date +%s) ))
  [ "$left" -ge 1795 ] && [ "$left" -le 1800 ] \
    && ok "30m → 1800초" || no "30m → 1800초" "1795~1800" "$left"
  "$AWAKE" force-off >/dev/null 2>&1

  export AWAKE_DEFAULT_DURATION=2h
  "$AWAKE" on >/dev/null 2>&1
  left=$(( $(expires_of) - $(date +%s) ))
  [ "$left" -ge 7195 ] && [ "$left" -le 7200 ] \
    && ok "AWAKE_DEFAULT_DURATION 이 반영된다" || no "AWAKE_DEFAULT_DURATION 이 반영된다" "7195~7200" "$left"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C3 [M25·M26·M27] 서브커맨드 디스패치"
setup
  out="$("$AWAKE" 2>&1)"; rc=$?
  eq "무인자 실행은 성공한다"        "0" "$rc"
  has "무인자 실행은 status 로 간다" "$out" "수면 차단"
  eq "무인자 실행이 상태를 바꾸지 않는다"  "0" "$(flag)"

  "$AWAKE" bogus >/dev/null 2>&1; rc=$?
  eq "알 수 없는 서브커맨드는 exit 1"  "1" "$rc"

  has "-v 는 버전을 출력한다"  "$("$AWAKE" -v 2>&1)"  "awake 0."
  has "--help 는 사용법을 출력한다"  "$("$AWAKE" --help 2>&1)"  "사용법"
  has "st 는 status 별칭이다"  "$("$AWAKE" st 2>&1)"  "수면 차단"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C4 [M17·M53] 잘못된 입력은 «정중히» 거부한다 (크래시 아님)"
setup
  err="$("$AWAKE" on bogus 2>&1 >/dev/null)"
  case "$err" in
    *"unbound variable"*|*"syntax error"*) no "형식 오류가 크래시가 아니다" "안내 메시지" "$err" ;;
    *) has "형식 오류에 안내 메시지를 낸다" "$err" "시간 형식" ;;
  esac
  eq "거부 시 리스를 만들지 않는다"  "0" "$(leases)"
  eq "거부 시 플래그를 건드리지 않는다"  "0" "$(flag)"

  "$AWAKE" on --bogus >/dev/null 2>&1; rc=$?
  eq "알 수 없는 옵션은 조용히 무시하지 않고 거부한다"  "1" "$rc"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C5 [M20·M29·M56] 리스 정리가 «실제로» 파일을 지운다"
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  "$AWAKE" force-off >/dev/null 2>&1
  eq "force-off 가 리스 파일을 지운다"  "0" "$(ls "$AWAKE_STATE_DIR/leases" 2>/dev/null | wc -l | tr -d ' ')"

  "$AWAKE" on 1h >/dev/null 2>&1
  for f in "$AWAKE_STATE_DIR"/leases/*; do
    sed -i '' "s/^expires=.*/expires=$(( $(date +%s) - 10 ))/" "$f"
  done
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "워치독이 만료 리스 파일을 지운다"  "0" "$(ls "$AWAKE_STATE_DIR/leases" 2>/dev/null | wc -l | tr -d ' ')"

  "$AWAKE" on 1h >/dev/null 2>&1
  "$AWAKE" uninstall >/dev/null 2>&1
  eq "uninstall 이 리스 파일을 지운다"  "0" "$(ls "$AWAKE_STATE_DIR/leases" 2>/dev/null | wc -l | tr -d ' ')"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C6 [M28·M54] install 이 만드는 sudoers 내용을 단언한다"
# 뮤테이션 감사: 'pmset 전체를 NOPASSWD 로' 로 바꿔도 테스트가 초록이었다.
# sudo 를 부르는 도구에서 이건 보안 회귀다.
setup
  "$AWAKE" install --sudoers-only >/dev/null 2>&1
  content="$(cat "$AWAKE_SUDOERS_PATH" 2>/dev/null || echo '(파일 없음)')"
  has "disablesleep 1 만 허용한다"  "$content"  "/usr/bin/pmset -a disablesleep 1"
  has "disablesleep 0 만 허용한다"  "$content"  "/usr/bin/pmset -a disablesleep 0"
  has "runas 가 root 로 한정된다"   "$content"  "ALL=(root) NOPASSWD:"
  case "$content" in
    *"%admin"*) no "그룹 전체가 아니라 특정 사용자 대상이다" "사용자명" "%admin 발견" ;;
    *"$(id -un)"*) ok "그룹 전체가 아니라 특정 사용자 대상이다" ;;
    *) no "그룹 전체가 아니라 특정 사용자 대상이다" "$(id -un)" "$content" ;;
  esac
  case "$content" in
    *"NOPASSWD: ALL"*|*"pmset *"*) no "와일드카드로 권한이 새지 않는다" "제한된 명령" "$content" ;;
    *) ok "와일드카드로 권한이 새지 않는다" ;;
  esac
  # 실제 sudoers 문법으로도 유효해야 한다
  if /usr/sbin/visudo -c -f "$AWAKE_SUDOERS_PATH" >/dev/null 2>&1; then
    ok "생성된 규칙이 visudo 문법 검사를 통과한다"
  else no "생성된 규칙이 visudo 문법 검사를 통과한다" "parsed OK" "실패"; fi
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C7 [M36·M37·M55] install 이 만드는 LaunchAgent plist 를 단언한다"
setup
  "$AWAKE" install --watchdog-only >/dev/null 2>&1
  if /usr/bin/plutil -lint "$AWAKE_AGENT_PLIST" >/dev/null 2>&1; then
    ok "plist 가 올바른 형식이다"
  else no "plist 가 올바른 형식이다" "OK" "lint 실패"; fi

  args="$(/usr/bin/plutil -extract ProgramArguments json -o - "$AWAKE_AGENT_PLIST" 2>/dev/null || echo '')"
  has "ProgramArguments 가 _watchdog 을 부른다"  "$args"  "_watchdog"

  iv="$(/usr/bin/plutil -extract StartInterval raw -o - "$AWAKE_AGENT_PLIST" 2>/dev/null || echo '')"
  eq "StartInterval 이 60초다"  "60" "$iv"

  ral="$(/usr/bin/plutil -extract RunAtLoad raw -o - "$AWAKE_AGENT_PLIST" 2>/dev/null || echo '')"
  eq "RunAtLoad 가 켜져 있다 (부팅·로그인 정리 겹)"  "true" "$ral"

  sd="$(/usr/bin/plutil -extract EnvironmentVariables.AWAKE_STATE_DIR raw -o - "$AWAKE_AGENT_PLIST" 2>/dev/null || echo '')"
  eq "상태 디렉토리가 plist 에 구워진다"  "$AWAKE_STATE_DIR" "$sd"

  [ -d "$AWAKE_STATE_DIR" ] && ok "install 이 상태 디렉토리를 만든다 (StandardErrorPath 대상)" \
    || no "install 이 상태 디렉토리를 만든다" "존재" "없음"

  has "launchctl 에 bootstrap 을 호출한다"  "$(cat "$FAKE_LAUNCHCTL_LOG" 2>/dev/null)"  "bootstrap"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C8 실제 pmset 출력(골든 픽스처)으로 파서를 검증한다"
# 지금까지 파서는 자기가 만든 4줄짜리 가짜만 상대했다. 실제 출력에는
# id=6946915 처럼 7자리 숫자가 있어 퍼센트 파싱이 오작동할 수 있다.
setup
  export FAKE_PMSET_G_FILE="$FIX/pmset-g-disabled1.txt"
  export FAKE_PMSET_BATT_FILE="$FIX/pmset-g-batt-real.txt"
  out="$("$AWAKE" status 2>&1)"; rc=$?
  eq "실제 -g 출력에서 status 가 정상 종료"  "0" "$rc"
  has "SleepDisabled=1 을 '켜짐'으로 읽는다"  "$out"  "켜짐"
  has "실제 배터리 줄에서 98% 를 읽는다 (id=6946915 아님)"  "$out"  "98%"
  has "AC 전원을 충전 중으로 판정한다"  "$out"  "충전 중"

  export FAKE_PMSET_G_FILE="$FIX/pmset-g-disabled0.txt"
  has "SleepDisabled=0 을 '꺼짐'으로 읽는다"  "$("$AWAKE" status 2>&1)"  "꺼짐"

  export FAKE_PMSET_BATT_FILE="$FIX/pmset-g-batt-discharging.txt"
  has "방전 중을 정확히 판정한다"  "$("$AWAKE" status 2>&1)"  "방전 중"

  export FAKE_PMSET_BATT_FILE="$FIX/pmset-g-batt-desktop.txt"
  has "배터리 없는 맥을 처리한다"  "$("$AWAKE" status 2>&1)"  "데스크톱"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C9 외부가 플래그를 내렸을 때 모순을 «경고»한다"
# 자동해제 겹은 전부 '끄는' 방향만 덮는다. 켜진 상태를 지키는 겹이 없어
# 리스가 살아있는데 플래그가 0인 상태를 사용자가 모른 채 지나칠 수 있었다.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  printf '0\n' >"$FAKE_PMSET_STATE"       # 외부에서 누가 꺼버림
  out="$("$AWAKE" status 2>&1)"
  has "status 가 모순을 경고한다"  "$out"  "모순"
  has "보호받지 못한다고 알린다"   "$out"  "보호받지 못"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C10 [M24·M23] 남은 시간 표시와 로그 기록"
setup
  "$AWAKE" on 2h -r "학습" >/dev/null 2>&1
  # 남은 시간 단언은 «결정적»이어야 한다. now+7200 으로 두면 실행이 1초만
  # 밀려도 '2시간 0분' ↔ '1시간 59분' 으로 갈린다. 시·분 경계에서 떨어진
  # 5430초(=1h30m30s)로 고정하면 ±1초 오차가 표시를 바꾸지 못한다.
  for f in "$AWAKE_STATE_DIR"/leases/*; do
    sed -i '' "s/^expires=.*/expires=$(( $(date +%s) + 5430 ))/" "$f"
  done
  out="$("$AWAKE" status 2>&1)"
  has "사유가 표시된다"           "$out"  "학습"
  has "남은 시간이 계산된다"      "$out"  "1시간 30분 남음"
  [ -s "$AWAKE_STATE_DIR/awake.log" ] && ok "로그가 기록된다" \
    || no "로그가 기록된다" "비어있지 않음" "비어있음"
  has "플래그 전환이 로그에 남는다"  "$(cat "$AWAKE_STATE_DIR/awake.log")"  "flag_set 1"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C11 상태 파일 권한 (명령줄이 남으므로 소유자 전용)"
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  perm="$(stat -f '%Lp' "$AWAKE_STATE_DIR/awake.log" 2>/dev/null)"
  eq "로그가 0600 이다"  "600" "$perm"
  lf="$(ls "$AWAKE_STATE_DIR/leases" | head -1)"
  eq "리스가 0600 이다"  "600" "$(stat -f '%Lp' "$AWAKE_STATE_DIR/leases/$lf" 2>/dev/null)"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C12 전이 이력 — 누가 켰는지 관측해 기록한다"
setup
  hist="$AWAKE_STATE_DIR/history.log"
  "$AWAKE" on 1h -r "AI 학습" >/dev/null 2>&1
  has "awake 자신의 0→1 전이를 사유와 함께 기록한다"  "$(cat "$hist" 2>/dev/null)"  "0	1	awake — AI 학습"

  printf '0\n' >"$FAKE_PMSET_STATE"          # 외부에서 누가 꺼버림
  "$AWAKE" _watchdog >/dev/null 2>&1
  has "외부의 1→0 전이를 포착한다"  "$(cat "$hist" 2>/dev/null)"  "1	0	외부(미상)"

  printf '1\n' >"$FAKE_PMSET_STATE"          # 외부에서 누가 켬
  "$AWAKE" _watchdog >/dev/null 2>&1
  has "외부의 0→1 전이를 포착한다"  "$(cat "$hist" 2>/dev/null)"  "0	1	외부(미상)"

  eq "전이가 3건 기록됐다"  "3" "$(wc -l <"$hist" | tr -d ' ')"

  n_before="$(wc -l <"$hist" | tr -d ' ')"
  "$AWAKE" _watchdog >/dev/null 2>&1
  "$AWAKE" status >/dev/null 2>&1
  eq "변화가 없으면 중복 기록하지 않는다"  "$n_before" "$(wc -l <"$hist" | tr -d ' ')"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C13 who — 근거와 «한계»를 함께 보고한다"
setup
  "$AWAKE" on 2h -r "학습" >/dev/null 2>&1
  out="$("$AWAKE" who 2>&1)"; rc=$?
  eq "who 가 정상 종료한다"  "0" "$rc"
  has "현재 상태를 보고한다"        "$out"  "켜짐 (SleepDisabled=1)"
  has "켜진 시각을 «최소»로 보고한다"  "$out"  "켜진 시각(최소)"
  has "왜 «최소»인지 근거를 설명한다"  "$out"  "값이 실제로 바뀔 때만"
  has "awake 소유임을 판정한다"     "$out"  "판정                : awake"
  has "리스 사유를 보여준다"        "$out"  "학습"
  has "켤 수 있는 주체를 열거한다"  "$out"  "켤 수 있는 주체"
  has "과거 복원 불가라는 한계를 명시한다"  "$out"  "복원할 수 없습니다"
  has "앞으로 기록하는 방법을 안내한다"     "$out"  "awake audit enable"

  # 외부 소유일 때
  "$AWAKE" force-off >/dev/null 2>&1
  printf '1\n' >"$FAKE_PMSET_STATE"
  out="$("$AWAKE" who 2>&1)"
  has "외부 소유를 판정한다"  "$out"  "수동 sudo 또는 미탐지 주체"

  # 꺼져 있을 때
  printf '0\n' >"$FAKE_PMSET_STATE"
  has "꺼져 있으면 해당 없음"  "$("$AWAKE" who 2>&1)"  "해당 없음"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C14 audit — pmset 에 «한정된» sudo 감사 로그"
setup
  has "기본은 꺼짐이다"  "$("$AWAKE" audit status 2>&1)"  "꺼짐"

  "$AWAKE" audit enable >/dev/null 2>&1
  content="$(cat "$AWAKE_AUDIT_SUDOERS" 2>/dev/null || echo '(없음)')"
  has "pmset 으로 범위를 한정한다"  "$content"  "Cmnd_Alias AWAKE_AUDIT_PMSET = /usr/bin/pmset"
  has "명령 한정 Defaults 를 쓴다"  "$content"  "Defaults!AWAKE_AUDIT_PMSET logfile="
  case "$content" in
    *"Defaults logfile"*) no "모든 sudo 를 기록하지 않는다" "명령 한정" "전역 Defaults 발견" ;;
    *) ok "모든 sudo 를 기록하지 않는다 (pmset 만)" ;;
  esac
  if /usr/sbin/visudo -c -f "$AWAKE_AUDIT_SUDOERS" >/dev/null 2>&1; then
    ok "생성된 감사 규칙이 visudo 문법 검사를 통과한다"
  else no "생성된 감사 규칙이 visudo 문법 검사를 통과한다" "parsed OK" "실패"; fi

  # M4 회귀: logfile= 만으로는 «아무것도 기록되지 않는다». 기록 여부는
  # log_allowed 가 정하는데 이 맥의 전역 기본값은 !log_allowed 다(실측).
  has "log_allowed 를 함께 켠다 (안 그러면 한 줄도 안 남는다)"  "$content"  "log_allowed"

  st="$("$AWAKE" audit status 2>&1)"
  has "status 가 규칙 설치를 보고한다"  "$st"  "규칙 설치됨"
  has "status 가 전역 log_allowed 상태를 함께 보고한다"  "$st"  "전역 설정"
  case "$st" in
    *"켜짐"*) no "«켜짐» 이라고 단정하지 않는다 (파일 존재 ≠ 기록 동작)" "단정 안 함" "켜짐 단정" ;;
    *) ok "«켜짐» 이라고 단정하지 않는다 (파일 존재 ≠ 기록 동작)" ;;
  esac
  has "실제 확인 방법을 안내한다"  "$st"  "sudo cat"
  has "who 가 감사 로그 상태를 반영한다"   "$("$AWAKE" who 2>&1)"  "감사 로그가 «켜져» 있습니다"

  "$AWAKE" audit disable >/dev/null 2>&1
  [ -e "$AWAKE_AUDIT_SUDOERS" ] && no "disable 이 규칙을 제거한다" "없음" "존재" || ok "disable 이 규칙을 제거한다"

  "$AWAKE" audit bogus >/dev/null 2>&1; rc=$?
  eq "알 수 없는 하위 명령을 거부한다"  "1" "$rc"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C15 [BLOCKING·2차] sudoers 에 보간되는 값을 검증한다 (규칙 주입 차단)"
# 원인: AWAKE_AUDIT_LOG 가 검증 없이 sudoers 본문에 보간됐다. 개행 하나로
#       `alice ALL=(ALL) NOPASSWD: ALL` 을 주입할 수 있고, 주입된 규칙이
#       문법적으로 «유효»하면 visudo 검증을 통과해 영구히 남는다(실측).
# 영향: '감사 로그 켜기'라는 무해한 이유로 받은 비밀번호 1회가
#       영구·무비번·전체 root 로 승격된다.
setup
  export AWAKE_AUDIT_LOG="/var/log/x
$(id -un) ALL=(ALL) NOPASSWD: ALL"
  "$AWAKE" audit enable >/dev/null 2>&1; rc=$?
  [ "$rc" != "0" ] && ok "개행이 든 경로를 거부한다 (rc=$rc)" || no "개행이 든 경로를 거부한다" "거부" "수락"
  [ -e "$AWAKE_AUDIT_SUDOERS" ] && no "거부 시 파일을 만들지 않는다" "없음" "생성됨" || ok "거부 시 파일을 만들지 않는다"
teardown

setup
  export AWAKE_AUDIT_LOG="/var/log/awake\$(id).log"     # 명령치환 문자
  "$AWAKE" audit enable >/dev/null 2>&1; rc=$?
  [ "$rc" != "0" ] && ok "셸 메타문자가 든 경로를 거부한다" || no "셸 메타문자가 든 경로를 거부한다" "거부" "수락"
teardown

setup
  export AWAKE_AUDIT_LOG="relative/path.log"
  "$AWAKE" audit enable >/dev/null 2>&1; rc=$?
  [ "$rc" != "0" ] && ok "상대경로를 거부한다" || no "상대경로를 거부한다" "거부" "수락"
teardown

t "C15b sudoers 파일명 제약 — '.' 이 들어가면 sudo 가 조용히 무시한다"
# @includedir 는 '.' 이 포함되거나 '~' 로 끝나는 파일을 건너뛴다.
# 그런 이름에 설치하면 검증은 통과하는데 규칙은 적용되지 않는 '거짓 성공'.
setup
  export AWAKE_SUDOERS_PATH="$TMP/awake.conf"
  "$AWAKE" install --sudoers-only >/dev/null 2>&1; rc=$?
  [ "$rc" != "0" ] && ok "'.' 이 든 sudoers 파일명을 거부한다" || no "'.' 이 든 sudoers 파일명을 거부한다" "거부" "수락"
teardown
setup
  export AWAKE_SUDOERS_PATH="$TMP/awake~"
  "$AWAKE" install --sudoers-only >/dev/null 2>&1; rc=$?
  [ "$rc" != "0" ] && ok "'~' 로 끝나는 sudoers 파일명을 거부한다" || no "'~' 로 끝나는 sudoers 파일명을 거부한다" "거부" "수락"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C16 [MAJOR·2차] 이력 위조·터미널 이스케이프 차단"
# 원인: ACTOR_HINT 에 원시 reason 이 들어가고 탭 구분 이력에 그대로 쓰였다.
#       개행+탭으로 가짜 이력 «행» 을 만들 수 있고, ANSI 이스케이프는
#       printf '%s' 로 출력해도 터미널을 조작한다.
setup
  hist="$AWAKE_STATE_DIR/history.log"
  "$AWAKE" on 10m -r "$(printf 'BENIGN\n1770000000\t0\t1\t0\tawake \033[31mFORGED\033[0m')" >/dev/null 2>&1
  n="$(wc -l <"$hist" 2>/dev/null | tr -d ' ')"
  eq "주입 시도가 이력 행을 늘리지 못한다"  "1" "$n"
  case "$(cat "$hist")" in
    *$'\033'*) no "ANSI 이스케이프가 이력에 남지 않는다" "제거됨" "남아있음" ;;
    *) ok "ANSI 이스케이프가 이력에 남지 않는다" ;;
  esac
  # ⚠ 여기 있던 단언은 양쪽 분기가 모두 ok 라 «구조적으로 통과»만 했다.
  #   제어문자만 지우고 «문자는 남긴다»는 계약을 실제로 단언한다.
  case "$(cat "$hist")" in
    *"FORGED"*) ok "제어문자만 지우고 본문 글자는 보존한다" ;;
    *) no "제어문자만 지우고 본문 글자는 보존한다" "FORGED 보존" "$(cat "$hist")" ;;
  esac
  out="$("$AWAKE" who 2>&1)"
  case "$out" in
    *$'\033'*) no "who 출력에 ANSI 시퀀스가 새지 않는다" "제거됨" "남아있음" ;;
    *) ok "who 출력에 ANSI 시퀀스가 새지 않는다" ;;
  esac

  # 렌더 시점 살균만으로도 화면은 안전하지만, «쓰기 시점»에도 살균해야
  # 리스 파일 포맷 자체가 오염되지 않는다(방어 이중화 — 한 겹이 빠져도
  # 다른 겹이 가리지 않도록 파일을 직접 단언한다).
  lf="$(ls "$AWAKE_STATE_DIR/leases" | head -1)"
  raw="$(cat "$AWAKE_STATE_DIR/leases/$lf")"
  case "$raw" in
    *$'\033'*) no "리스 파일에 ANSI 이스케이프가 저장되지 않는다" "제거됨" "남아있음" ;;
    *) ok "리스 파일에 ANSI 이스케이프가 저장되지 않는다" ;;
  esac
  case "$raw" in
    *$'\t'*) no "리스 파일에 탭이 저장되지 않는다" "제거됨" "남아있음" ;;
    *) ok "리스 파일에 탭이 저장되지 않는다" ;;
  esac
  eq "리스 파일이 5줄 포맷을 유지한다 (pid/pstart/expires/created/reason)"  "5" "$(wc -l <"$AWAKE_STATE_DIR/leases/$lf" | tr -d ' ')"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C17 [2차감사 M94] 해제«실패» 시 소유권 마커를 지우지 않는다"
# 코드 주석이 명시한 시나리오: 마커를 지우면 다음번에 '남의 설정'으로 오인해
# «영원히 못 끄는 상태»가 된다. uninstall 경로(R1b)만 덮여 있었고
# release_locked 실패 분기는 어떤 테스트도 타지 않았다.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  export FAKE_PMSET_FAIL_ON=0
  "$AWAKE" off >/dev/null 2>&1 || true
  eq "해제 실패 시 플래그는 1로 남는다"  "1" "$(flag)"
  owned && ok "해제 실패 시 소유권 마커를 «남긴다»" || no "해제 실패 시 소유권 마커를 남긴다" "존재" "삭제됨"
  unset FAKE_PMSET_FAIL_ON
  "$AWAKE" off >/dev/null 2>&1
  eq "복구 후 정상 해제된다 (마커가 남아 있었으므로)"  "0" "$(flag)"
teardown

t "C19 [2차감사 M31] audit 무인자는 status 다 (상태를 읽으려다 설치하면 안 됨)"
setup
  out="$("$AWAKE" audit 2>&1)"; rc=$?
  eq "무인자 audit 이 성공한다"  "0" "$rc"
  has "무인자 audit 은 status 로 간다"  "$out"  "꺼짐"
  [ -e "$AWAKE_AUDIT_SUDOERS" ] && no "무인자 audit 이 파일을 만들지 않는다" "없음" "생성됨" \
    || ok "무인자 audit 이 파일을 만들지 않는다"
teardown

t "C20 [2차감사 M79·M80] 워치독 등록 조회가 «라벨을 지정»한다"
# 실제 `launchctl list`(무인자)는 rc=0 이라, 라벨 없이 조회하면 미등록인데도
# 항상 '등록됨'이 된다 — 자동 해제가 없는데 있다고 믿게 되는 거짓 안심.
setup
  export FAKE_LAUNCHCTL_REGISTERED=0
  printf 'x' > "$AWAKE_AGENT_PLIST"
  has "미등록이면 '미등록'으로 보고한다"  "$("$AWAKE" status 2>&1)"  "plist 는 있으나 미등록"
  has "조회 시 라벨을 넘긴다"  "$(cat "$FAKE_LAUNCHCTL_LOG" 2>/dev/null)"  "list $AWAKE_AGENT_LABEL"
  export FAKE_LAUNCHCTL_REGISTERED=1
  has "등록이면 '등록됨'으로 보고한다"  "$("$AWAKE" status 2>&1)"  "워치독 등록됨"
teardown

t "C21 [2차감사 M53·M108] 존재하지 않는 리스와 SleepDisabled 줄 부재"
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  rm -f "$AWAKE_STATE_DIR"/leases/*
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "리스가 사라지면 플래그를 내린다"  "0" "$(flag)"

  # SleepDisabled 줄이 아예 없는 pmset 출력 → '꺼짐'이 안전한 기본값
  printf 'System-wide power settings:\nCurrently in use:\n sleep\t\t1\n' > "$TMP/no-sd.txt"
  export FAKE_PMSET_G_FILE="$TMP/no-sd.txt"
  has "SleepDisabled 줄이 없으면 '꺼짐'으로 읽는다"  "$("$AWAKE" status 2>&1)"  "꺼짐"
teardown

t "C22 [2차감사] fmt_ago 의 «값»을 단언한다 (지금까지 라벨만 봤다)"
setup
  now=$(date +%s)
  for spec in "90:분 전" "5400:시간" "180000:일"; do
    secs="${spec%%:*}"; want="${spec##*:}"
    touch -t "$(date -r $((now - secs)) '+%Y%m%d%H%M.%S')" "$FAKE_PMSET_STATE"
    printf '1\n' > "$FAKE_PMSET_STATE"
    touch -t "$(date -r $((now - secs)) '+%Y%m%d%H%M.%S')" "$FAKE_PMSET_STATE"
    out="$("$AWAKE" status 2>&1)"
    case "$out" in *"$want"*) ok "${secs}초 전 → '$want' 표기" ;; *) no "${secs}초 전 → '$want' 표기" "$want" "$(printf '%s' "$out" | grep 켜진 || echo '(줄 없음)')" ;; esac
  done
teardown

t "C23 [2차감사] 문서가 '수정됨'이라 적은 MINOR 들의 실제 회귀"
setup
  # 기간 상한 (사양 MINOR '상한 1년')
  "$AWAKE" on 9999h >/dev/null 2>&1; rc=$?
  [ "$rc" != "0" ] && ok "1년을 넘는 기간을 거부한다" || { no "1년을 넘는 기간을 거부한다" "거부" "수락"; "$AWAKE" force-off >/dev/null 2>&1; }

  # 로그 로테이션 (사양 MINOR '2000줄')
  mkdir -p "$AWAKE_STATE_DIR"
  awk 'BEGIN{for(i=0;i<2500;i++) print "filler line"}' > "$AWAKE_STATE_DIR/awake.log"
  "$AWAKE" on 1h >/dev/null 2>&1
  n="$(wc -l <"$AWAKE_STATE_DIR/awake.log" | tr -d ' ')"
  [ "$n" -le 2000 ] && ok "로그가 2000줄 이하로 로테이션된다 (=$n)" || no "로그가 로테이션된다" "≤2000" "$n"

  # run 의 로그에 «인자»가 남지 않는다 (사양 MAJOR '프로그램명만')
  "$AWAKE" run /usr/bin/true --secret=SHOULD_NOT_APPEAR >/dev/null 2>&1
  case "$(cat "$AWAKE_STATE_DIR/awake.log")" in
    *SHOULD_NOT_APPEAR*) no "로그에 명령 인자가 남지 않는다" "인자 없음" "인자 발견" ;;
    *) ok "로그에 명령 인자가 남지 않는다 (프로그램명만)" ;;
  esac
teardown

t "C24 [2차감사 M82·M76·M84] install 산출물의 권한과 특수문자 처리"
setup
  "$AWAKE" install --sudoers-only >/dev/null 2>&1
  # 테스트는 root 가 아니므로 특권 셸이 chown/chmod 를 건너뛴다(umask 077 → 0600).
  # 어느 쪽이든 «그룹·타인은 못 읽는다»가 계약이다.
  perm="$(stat -f '%Lp' "$AWAKE_SUDOERS_PATH" 2>/dev/null)"
  case "$perm" in
    600|440) ok "sudoers 가 소유자/그룹 전용이다 ($perm)" ;;
    *) no "sudoers 가 소유자/그룹 전용이다" "600 또는 440" "$perm" ;;
  esac
  # root 경로의 계약은 실행할 수 없으므로 특권 스크립트가 실제로 그렇게
  # 하는지를 소스에서 단언한다(이 경로는 프로덕션에서만 돈다).
  priv="$(sed -n '/install_sudoers_rule()/,/^}/p' "$AWAKE" 2>/dev/null || sed -n '/install_sudoers_rule()/,/^}/p' "$ROOT/bin/awake")"
  case "$priv" in
    *"chown root:wheel"*) ok "특권 경로가 root:wheel 로 소유권을 바꾼다" ;;
    *) no "특권 경로가 root:wheel 로 소유권을 바꾼다" "chown root:wheel" "없음" ;;
  esac
  case "$priv" in
    *"chmod 0440"*) ok "특권 경로가 0440 으로 설정한다" ;;
    *) no "특권 경로가 0440 으로 설정한다" "chmod 0440" "없음" ;;
  esac
  # ⚠ 이건 «소스 텍스트» 단언이라 행동을 보증하지 못한다 — 5R 이 실측으로
  #   보였다: 롤백 코드를 지워도 이 단언은 통과했다. 행동 단언은 이제
  #   tests/gate5r.sh G5 가 «가짜 visudo 로 실제 롤백을 관측»해서 한다.
  #   여기서는 「검증 호출이 특권 셸 안에 남아 있는가」만 값싸게 지킨다.
  case "$priv" in
    *'"$vis" -c'*) ok "설치 «후» 트리 전체를 검증한다" ;;
    *) no "설치 후 트리 전체를 검증한다" '"$vis" -c' "없음" ;;
  esac

  # plist 에 XML 특수문자가 들어가도 깨지지 않는다 (이스케이프 + lint)
  export AWAKE_AGENT_LABEL='com.test.awake<&>"quote"'
  export AWAKE_AGENT_PLIST="$TMP/agent2.plist"
  "$AWAKE" install --watchdog-only >/dev/null 2>&1
  if /usr/bin/plutil -lint "$AWAKE_AGENT_PLIST" >/dev/null 2>&1; then
    ok "특수문자 라벨에도 plist 가 유효하다"
  else no "특수문자 라벨에도 plist 가 유효하다" "lint OK" "실패"; fi
  eq "라벨이 원문대로 복원된다"  'com.test.awake<&>"quote"' "$(/usr/bin/plutil -extract Label raw -o - "$AWAKE_AGENT_PLIST" 2>/dev/null)"
teardown

t "C25 [2차감사 M77·M78·M88] plist 에 굽히는 값 전부를 단언한다"
setup
  export AWAKE_MIN_BATTERY=25
  "$AWAKE" install --watchdog-only >/dev/null 2>&1
  eq "MIN_BATTERY 가 plist 에 반영된다"  "25" "$(/usr/bin/plutil -extract EnvironmentVariables.AWAKE_MIN_BATTERY raw -o - "$AWAKE_AGENT_PLIST" 2>/dev/null)"
  eq "PMSET 경로가 plist 에 반영된다"    "$AWAKE_PMSET" "$(/usr/bin/plutil -extract EnvironmentVariables.AWAKE_PMSET raw -o - "$AWAKE_AGENT_PLIST" 2>/dev/null)"
  prog="$(/usr/bin/plutil -extract ProgramArguments.0 raw -o - "$AWAKE_AGENT_PLIST" 2>/dev/null)"
  case "$prog" in
    /*) ok "ProgramArguments 가 절대경로다 ($prog)" ;;
    *)  no "ProgramArguments 가 절대경로다" "/로 시작" "$prog" ;;
  esac
  [ -e "$prog" ] && ok "그 경로가 실제로 존재한다" || no "그 경로가 실제로 존재한다" "존재" "없음"
teardown

t "C26 [2차감사] who 의 후보 열거가 «내용»을 낸다 (헤더만 보면 안 된다)"
setup
  export AWAKE_SUDO_LIST="    (root) NOPASSWD: /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0"
  out="$("$AWAKE" who 2>&1)"
  has "sudo 무비번 허용 목록을 «실제로» 출력한다"  "$out"  "NOPASSWD: /usr/bin/pmset -a disablesleep"
  has "수동 실행 가능성도 열거한다"  "$out"  "수동 실행"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C27 [방향리뷰] 락 소유권 토큰 — «남의 락»을 지우지 않는다"
# 방향 리뷰 실측: 이 방어를 통째로 제거해도 263케이스가 전부 통과했다.
# 시나리오: 내 락이 stale 판정으로 회수되고 다른 프로세스가 새로 잡았는데,
#           내가 lock_release 하면서 남의 락을 지우면 상호배제가 사라진다.
setup
  export AWAKE_LOCK_TIMEOUT=3
  "$AWAKE" on 1h >/dev/null 2>&1          # 락을 잡았다 놓는다
  # awake 가 락을 «쥐고 있는 동안» 토큰이 바뀌면 해제하지 않아야 한다.
  # 느린 pmset 으로 임계구역을 벌리고, 그 사이 토큰을 바꿔치기한다.
  export FAKE_PMSET_DELAY=2
  ( "$AWAKE" off >/dev/null 2>&1 ) &
  offpid=$!
  sleep 0.6
  if [ -d "$AWAKE_STATE_DIR/.lock" ]; then
    printf 'someone-else' > "$AWAKE_STATE_DIR/.lock/token"
    ok "락을 쥔 상태를 관측했다"
  else no "락을 쥔 상태를 관측했다" "락 존재" "없음"; fi
  wait $offpid 2>/dev/null
  unset FAKE_PMSET_DELAY
  [ -d "$AWAKE_STATE_DIR/.lock" ] && ok "토큰이 다르면 «남의 락»을 지우지 않는다" \
    || no "토큰이 다르면 남의 락을 지우지 않는다" "락 유지" "삭제됨"
  rm -rf "$AWAKE_STATE_DIR/.lock"
teardown

t "C28 [방향리뷰] 락 회수 — pid 파일이 없는 «버려진» 락도 나이로 회수한다"
# R4b 는 «죽은 pid» 회수만 덮는다. mkdir 직후 크래시하면 pid 파일이 없는
# 락이 남는데, 그 경로를 덮는 테스트가 없어 방어를 제거해도 통과했다.
setup
  export AWAKE_LOCK_STALE=1 AWAKE_LOCK_TIMEOUT=4
  mkdir -p "$AWAKE_STATE_DIR/leases" "$AWAKE_STATE_DIR/.lock"   # pid 파일 없음
  sleep 2                                                        # STALE 초과
  "$AWAKE" on 1h >/dev/null 2>&1
  eq "pid 없는 버려진 락을 회수하고 진행한다"  "1" "$(flag)"
teardown

t "C29 [방향리뷰] 락 절대상한 — 살아있는 pid 라도 너무 오래되면 회수한다"
# 살아있는 pid 면 나이 무관 안 뺏었는데, 그 pid 가 awake 라는 보장이 없다.
# pid 재사용이면 force-off 까지 «영구» 봉쇄됐다(3R MAJOR).
setup
  export AWAKE_LOCK_STALE=1 AWAKE_LOCK_TIMEOUT=4    # 절대상한 = 1*30 = 30초
  sleep 120 & victim=$!                              # awake 와 무관한 살아있는 프로세스
  mkdir -p "$AWAKE_STATE_DIR/leases" "$AWAKE_STATE_DIR/.lock"
  printf '%s' "$victim" > "$AWAKE_STATE_DIR/.lock/pid"
  printf 'stale-token' > "$AWAKE_STATE_DIR/.lock/token"
  touch -t 202001010000 "$AWAKE_STATE_DIR/.lock"     # 아주 오래된 락
  "$AWAKE" force-off >/dev/null 2>&1; rc=$?
  eq "오래된 락은 살아있는 pid 라도 회수한다 (force-off 가 살아있다)"  "0" "$rc"
  kill -9 $victim 2>/dev/null; wait $victim 2>/dev/null
teardown

t "C29b 대조군 — «방금» 잡은 락은 살아있는 소유자에게서 뺏지 않는다"
setup
  export AWAKE_LOCK_STALE=1 AWAKE_LOCK_TIMEOUT=2
  sleep 120 & victim=$!
  mkdir -p "$AWAKE_STATE_DIR/leases" "$AWAKE_STATE_DIR/.lock"
  printf '%s' "$victim" > "$AWAKE_STATE_DIR/.lock/pid"    # 지금 막 만든 락
  "$AWAKE" on 1h >/dev/null 2>&1; rc=$?
  [ "$rc" != "0" ] && ok "살아있는 소유자의 «새» 락은 뺏지 않는다 (rc=$rc)" \
    || no "살아있는 소유자의 새 락은 뺏지 않는다" "타임아웃" "획득함"
  kill -9 $victim 2>/dev/null; wait $victim 2>/dev/null
teardown

t "C30 [방향리뷰] 프로세스 지문 — 살아있는 pid 라도 다른 프로세스면 리스 만료"
# R3 가 덮는다고 봤으나 방향 리뷰는 «지문 제거 뮤턴트가 생존»했다고 보고했다.
# 지문 없이 pid 생존만 보는 구현과 구별되는지 여기서 다시 못박는다.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  sleep 120 & victim=$!            # 살아있지만 awake 와 무관한 프로세스
  for f in "$AWAKE_STATE_DIR"/leases/*; do
    printf 'pid=%s\npstart=Thu Jan  1 00:00:00 1970\nexpires=0\ncreated=%s\nreason=위조\n' \
      "$victim" "$(date +%s)" > "$f"
  done
  eq "사전조건: 그 pid 는 실제로 살아있다"  "0" "$(kill -0 $victim 2>/dev/null; echo $?)"
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "시작시각이 다르면 회수한다 (pid 생존만 보면 안 됨)"  "0" "$(leases)"
  eq "회수 후 플래그가 내려간다"  "0" "$(flag)"
  kill -9 $victim 2>/dev/null; wait $victim 2>/dev/null
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "C31 알림이 «실제로» 나간다 (로그 줄만 보면 안 된다)"
# 실측 결함: Amphetamine 제거 때 run_timeout 이 함께 지워졌는데 notify 의
# 호출만 남아 `|| true` 가 command not found 를 삼켰다. 배터리 보호를 포함한
# 모든 알림이 «무음으로» 실패했는데, 기존 테스트는 로그의 notify: 문자열만
# 세어서 통과했다 — osascript 더블이 없어 구조적으로 못 잡았다.
setup
  export FAKE_PMSET_SOURCE="Battery Power" FAKE_PMSET_BATT=5
  "$AWAKE" on forever >/dev/null 2>&1
  "$AWAKE" _watchdog >/dev/null 2>&1
  eq "배터리 가드가 동작한다"  "0" "$(flag)"
  [ -s "$FAKE_OSA_LOG" ] && ok "osascript 가 «실제로» 호출된다" \
    || no "osascript 가 실제로 호출된다" "호출 기록" "없음"
  has "알림 제목이 배터리 보호임을 밝힌다"  "$(cat "$FAKE_OSA_LOG" 2>/dev/null)"  "배터리 보호"
  has "인자를 argv 로 넘긴다 (문자열 보간 금지)"  "$(cat "$FAKE_OSA_LOG" 2>/dev/null)"  "on run argv"
teardown

t "C31b 응답 없는 osascript 가 명령을 붙잡지 않는다 (하드 타임아웃)"
# notify 는 배터리 가드에서 «락을 쥔 채» 불린다. 여기서 멈추면 모든 awake
# 명령이 락 타임아웃으로 죽는다 — 과거에 실제로 겪은 실패 모드다.
setup
  export FAKE_PMSET_SOURCE="Battery Power" FAKE_PMSET_BATT=5
  export FAKE_OSA_HANG=30 AWAKE_OSA_TIMEOUT=1
  "$AWAKE" on forever >/dev/null 2>&1
  start=$(date +%s)
  "$AWAKE" _watchdog >/dev/null 2>&1
  el=$(( $(date +%s) - start ))
  [ "$el" -lt 10 ] && ok "멈춘 osascript 를 잘라내고 진행한다 (${el}초)" \
    || no "멈춘 osascript 를 잘라낸다" "10초 미만" "${el}초"
  eq "배터리 가드는 그래도 해제한다"  "0" "$(flag)"
teardown

t "C32 시간 표시 순수함수 단위 테스트 (경계값 포함)"
# fmt_secs/fmt_ago 는 «값»이 단언된 적이 없어 뮤테이션 생존자였다.
# status 를 통한 간접 검사로는 음수 경로에 도달조차 못 한다(살아있는 리스만
# 표시하므로 항상 양수). 함수를 직접 뽑아 단위 테스트한다.
fnpick() { sed -n "/^$1() {/,/^}/p" "$AWAKE"; }
callfn() { bash -c "$(fnpick "$1"); $1 $2" 2>/dev/null; }

setup
  eq "fmt_secs 음수 → 만료됨 («무한»이면 정반대 의미)"  "만료됨"        "$(callfn fmt_secs -600)"
  eq "fmt_secs 0 → 무한"                                "무한"          "$(callfn fmt_secs 0)"
  eq "fmt_secs 5430 → 1시간 30분"                        "1시간 30분"    "$(callfn fmt_secs 5430)"
  eq "fmt_secs 비정수 → 알 수 없음"                      "알 수 없음"    "$(callfn fmt_secs abc)"

  eq "fmt_ago 59초 → 초 단위"                            "59초 전"       "$(callfn fmt_ago 59)"
  eq "fmt_ago 60초 → 분 경계"                            "1분 전"        "$(callfn fmt_ago 60)"
  eq "fmt_ago 3599초 → 아직 분"                          "59분 전"       "$(callfn fmt_ago 3599)"
  eq "fmt_ago 3600초 → 시간 경계"                        "1시간 0분 전"  "$(callfn fmt_ago 3600)"
  eq "fmt_ago 86399초 → 아직 시간"                       "23시간 59분 전" "$(callfn fmt_ago 86399)"
  eq "fmt_ago 86400초 → 일 경계"                         "1일 0시간 전"  "$(callfn fmt_ago 86400)"
teardown

# ═════════════════════════════════════════════════════════════════════════════
printf '\n────────────────────────────\n'
printf '커버리지 테스트 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
