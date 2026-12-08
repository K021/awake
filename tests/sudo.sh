#!/bin/bash
# awake sudo 테스트 — «특권 경로»를 실제 권한 없이 검증한다.
#
# 배경: 다른 스위트는 전부 AWAKE_SUDO="" 로 sudo 를 통째로 우회한다.
# 그래서 2·3차 적대 리뷰가 이 축을 «구조적 미검증»으로 지목했다 —
# NOPASSWD 규칙이 없을 때의 안내, 대화식 sudo 취소, 특권 명령 실패 시
# 롤백이 한 번도 실행된 적이 없었다. tests/fake-sudo 가 그 축을 연다.
#
# 실행: tests/sudo.sh
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AWAKE_ORIG_PATH="$PATH"   # setup 이 매번 prepend 해도 PATH 가 자라지 않도록 원본을 1회 캡처
AWAKE="${AWAKE_BIN:-$ROOT/bin/awake}"
FAKE="$ROOT/tests/fake-pmset"
FAKE_SUDO="$ROOT/tests/fake-sudo"

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"; printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq() { [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }
has(){ case "$2" in *"$3"*) ok "$1" ;; *) no "$1" "$3 포함" "$2" ;; esac; }
t()  { printf '\n\033[1m%s\033[0m\n' "$1"; }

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
  export AWAKE_SUDO="$FAKE_SUDO"          # ← 다른 스위트와 «다른» 점
  export FAKE_SUDO_LOG="$TMP/sudo.log"
  export AWAKE_STATE_DIR="$TMP/state"
  export AWAKE_SUDOERS_DIR="$TMP"
  export AWAKE_SUDOERS_PATH="$TMP/sudoers-awake"
  export AWAKE_AUDIT_SUDOERS="$TMP/sudoers-audit"
  export AWAKE_AUDIT_LOG="$HOME/awake-sudo.log"   # 허용목록이 /var/log·홈 아래로 좁혀졌다(5R)
  export AWAKE_AGENT_LABEL="com.test.awake.sudo"
  export AWAKE_AGENT_PLIST="$TMP/agent.plist"
  export AWAKE_LAUNCHCTL="$ROOT/tests/fake-launchctl"
  export FAKE_LAUNCHCTL_LOG="$TMP/launchctl.log"
  unset FAKE_SUDO_DENY_N FAKE_SUDO_CANCEL FAKE_SUDO_FAIL FAKE_SUDO_NOEXEC 2>/dev/null || true
  printf '0\n' >"$FAKE_PMSET_STATE"
}
teardown() { rm -rf "$TMP"; }
flag()  { tr -d '[:space:]' <"$FAKE_PMSET_STATE"; }
owned() { [ -e "$AWAKE_STATE_DIR/owned-by-awake" ]; }
locked(){ [ -d "$AWAKE_STATE_DIR/.lock" ]; }

# ═════════════════════════════════════════════════════════════════════════════
t "S1 NOPASSWD 규칙이 없을 때 — 원인과 «해결 방법»을 알려준다"
# 2차 리뷰 지적: sudo -n 실패 시 "수면 차단을 켜지 못했습니다"만 뜨고
# awake install 안내가 없었다. 사용자는 무엇을 해야 할지 모른다.
setup
  export FAKE_SUDO_DENY_N=1
  err="$("$AWAKE" on 1h 2>&1 >/dev/null)"; rc=$?
  [ "$rc" != "0" ] && ok "실패를 종료코드로 알린다 (rc=$rc)" || no "실패를 종료코드로 알린다" "0 아님" "$rc"
  has "sudo 권한 문제임을 밝힌다"   "$err"  "sudo 권한이 없습니다"
  has "해결 방법을 알려준다"        "$err"  "awake install --sudoers-only"
  eq  "플래그를 건드리지 않았다"     "0" "$(flag)"
  owned  && no "소유권 마커를 남기지 않는다" "없음" "존재" || ok "소유권 마커를 남기지 않는다"
  locked && no "락을 누수하지 않는다"        "없음" "잔존" || ok "락을 누수하지 않는다"
teardown

t "S2 권한을 «잃은» 상태에서 off — 거짓 보고 금지"
# 켤 때는 권한이 있었는데 그 사이 규칙이 사라진 상황(Amphetamine 삭제 등).
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  eq "사전조건: 켜졌다"  "1" "$(flag)"
  export FAKE_SUDO_DENY_N=1
  out="$("$AWAKE" off 2>&1)"; rc=$?
  eq "해제 실패 시 rc=1"  "1" "$rc"
  eq "플래그는 켜진 채로 남는다"  "1" "$(flag)"
  owned && ok "소유권 마커를 «남긴다» (권한 복구 후 끌 수 있도록)" \
        || no "소유권 마커를 남긴다" "존재" "삭제됨"
  case "$out" in
    *"다른 리스가 남아"*) no "거짓 메시지를 내지 않는다" "해제 실패 안내" "다른 리스가 남아…" ;;
    *) ok "거짓 메시지를 내지 않는다" ;;
  esac
  # 권한이 돌아오면 정상 해제되어야 한다
  unset FAKE_SUDO_DENY_N
  "$AWAKE" off >/dev/null 2>&1
  eq "권한 복구 후 정상 해제된다"  "0" "$(flag)"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "S3 대화식 sudo 를 «취소»했을 때 — 아무것도 남기지 않는다"
setup
  export FAKE_SUDO_CANCEL=1
  err="$("$AWAKE" install --sudoers-only 2>&1 >/dev/null)"; rc=$?
  [ "$rc" != "0" ] && ok "취소를 실패로 보고한다 (rc=$rc)" || no "취소를 실패로 보고한다" "0 아님" "$rc"
  [ -e "$AWAKE_SUDOERS_PATH" ] && no "sudoers 파일을 만들지 않는다" "없음" "생성됨" \
                               || ok "sudoers 파일을 만들지 않는다"
  ls "$AWAKE_SUDOERS_DIR"/*.awake-staging >/dev/null 2>&1 \
    && no "스테이징 잔재를 남기지 않는다" "없음" "잔존" || ok "스테이징 잔재를 남기지 않는다"
teardown

t "S4 uninstall 중 권한을 잃으면 — 복구 수단을 «남기고» 멈춘다"
# 3차 수정의 회귀 방지: 해제 실패 후에도 sudoers·워치독을 지우면 맥은 안 자는
# 상태로 고정되는데 force-off 도 워치독도 없어진다.
setup
  "$AWAKE" on 2h >/dev/null 2>&1
  printf 'dummy' > "$AWAKE_SUDOERS_PATH"
  printf 'dummy' > "$AWAKE_AGENT_PLIST"
  export FAKE_SUDO_DENY_N=1
  out="$("$AWAKE" uninstall 2>&1)"; rc=$?
  eq "실패 시 rc=1 (성공 보고 금지)"  "1" "$rc"
  eq "플래그는 켜진 채"                "1" "$(flag)"
  [ -e "$AWAKE_SUDOERS_PATH" ] && ok "sudoers 를 남긴다 (force-off 에 필요)" \
                               || no "sudoers 를 남긴다" "존재" "삭제됨"
  [ -e "$AWAKE_AGENT_PLIST" ]  && ok "워치독을 남긴다 (60초마다 재시도)" \
                               || no "워치독을 남긴다" "존재" "삭제됨"
  has "중단했음을 명시한다"  "$out"  "제거를 중단"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "S5 워치독이 권한 없이 돌 때 — 조용히 죽지 않고 락도 누수하지 않는다"
# 워치독은 60초마다 «무인»으로 돈다. 여기서 조용히 죽으면 자동 해제가
# 사라진 것을 아무도 모른다.
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  for f in "$AWAKE_STATE_DIR"/leases/*; do
    sed -i '' "s/^expires=.*/expires=$(( $(date +%s) - 10 ))/" "$f"
  done
  export FAKE_SUDO_DENY_N=1
  err="$("$AWAKE" _watchdog 2>&1 >/dev/null)"; rc=$?
  eq "플래그는 여전히 1 (해제 못 함)"  "1" "$(flag)"
  [ -n "$err" ] && ok "무음으로 죽지 않고 stderr 에 남긴다" \
                || no "무음으로 죽지 않는다" "메시지 있음" "출력 없음"
  locked && no "락을 누수하지 않는다" "없음" "잔존" || ok "락을 누수하지 않는다"
  owned  && ok "소유권 마커를 유지한다 (복구 후 끌 수 있도록)" \
         || no "소유권 마커를 유지한다" "존재" "삭제됨"
teardown

# ═════════════════════════════════════════════════════════════════════════════
t "S6 status 가 «권한 없음»을 정확히 보고한다"
setup
  export FAKE_SUDO_DENY_N=1
  out="$("$AWAKE" status 2>&1)"; rc=$?
  eq "status 는 권한이 없어도 정상 종료한다"  "0" "$rc"
  has "권한 없음을 알린다"  "$out"  "권한 없음"
  has "해결 방법을 알려준다"  "$out"  "install --sudoers-only"
teardown

t "S6b 자체 규칙 없이 «다른» 규칙에 편승 중일 때"
setup
  # sudoers 파일은 없지만 sudo -l 에는 pmset 이 있다 (= 남의 규칙에 편승)
  out="$("$AWAKE" status 2>&1)"
  has "편승 상태를 알린다"  "$out"  "편승"
teardown

# ═════════════════════════════════════════════════════════════════════════════
printf '\n────────────────────────────\n'
printf 'sudo 테스트 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
