#!/bin/bash
# 5차 적대 리뷰(보안·특권 경로) 발견의 오라클.
#
# ⚠ 이 파일은 «수리 후»가 아니라 «수리 전»에 썼고, 리뷰어가 보고한 재현 절차를
#    그대로 옮긴 것이다. 각 결함은 수리 전 코드에서 실제로 FAIL 함을 확인했다.
#
# 무엇을 재는가 — sudoers 경로 «봉인»이 실제로 봉인인가
# ------------------------------------------------------
# awake 는 sudoers 드롭인을 설치·제거하므로, 어떤 경로에 특권 명령을 쏠지가
# 보안의 전부다. `validate_sudoers_dest` 가 그 문지기다. 그런데 문지기 자신이
# 두 가지 위에 서 있었다:
#
#   (1) 비수식 `dirname`·`basename` — PATH 로 해석된다. 가짜 dirname 하나로
#       판정이 뒤집혀 `sudo rm -f /etc/passwd` 가 성립했다(실측).
#       ※ 이 프로젝트는 PATH 하이재킹을 이미 위협 모델 «안»에 넣었다 —
#          R22d 가 같은 이유로 `id` 를 절대경로로 고정했다. 절반만 고쳐져 있었다.
#   (2) 판정의 «기준»인 SUDOERS_DIR 자체가 환경변수 — 두 변수를 함께 주면
#       want == got 이 되어 무조건 통과한다(순환).
#
# 안전: 모든 케이스는 가짜 sudo(NOEXEC)와 PATH 의 sudo 차단 아래서 돈다.
#       실제 특권 명령은 한 번도 실행되지 않고, 「무엇을 실행하려 했는가」만 기록된다.
#
# 실행: tests/gate5r.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AWAKE_ORIG_PATH="$PATH"
AWAKE="${AWAKE_BIN:-$ROOT/bin/awake}"

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"
       printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq() { [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }
t()  { printf '\n\033[1m%s\033[0m\n' "$1"; }

setup() {
  TMP="$(mktemp -d)"
  export HOME="$TMP/home"; mkdir -p "$HOME" "$TMP/evil" "$TMP/shadow"
  printf '#!/bin/bash\nprintf "차단\\n" >&2\nexit 1\n' >"$TMP/shadow/sudo"
  chmod +x "$TMP/shadow/sudo"
  PATH="$TMP/shadow:$AWAKE_ORIG_PATH"; export PATH
  # ⚠ 알림도 «주입»해야 한다 — BIN_OSASCRIPT 는 절대경로 기본값이라 PATH
  #   그림자로 못 막는다. 안 하면 스위트가 사용자 화면에 진짜 배너를 띄운다.
  export AWAKE_OSASCRIPT="$ROOT/tests/fake-osascript" FAKE_OSA_LOG="$TMP/osa.log"
  printf '0\n' >"$TMP/flag"
  export FAKE_PMSET_STATE="$TMP/flag" AWAKE_PMSET="$ROOT/tests/fake-pmset" \
         AWAKE_SUDO="$ROOT/tests/fake-sudo" FAKE_SUDO_NOEXEC=1 \
         FAKE_SUDO_LOG="$TMP/sudo.log" AWAKE_STATE_DIR="$TMP/state" \
         AWAKE_AGENT_PLIST="$TMP/agent.plist" AWAKE_LAUNCHCTL="$ROOT/tests/fake-launchctl" \
         AWAKE_SUDOERS_DIR="$TMP/sudoers" AWAKE_SUDOERS_PATH="$TMP/sudoers/awake" \
         AWAKE_AUDIT_SUDOERS="$TMP/sudoers/awake-audit" AWAKE_AUDIT_LOG="$HOME/awake-sudo.log"
  # ⚠ 케이스마다 «모든» 오버라이드를 초기화한다. 하나라도 새면 앞 케이스가
  #   뒤 케이스를 조용히 오염시킨다(실측: FAKE_VISUDO_TREE_FAIL 누수로
  #   대조군이 실패했다 — 수리가 아니라 누수를 보고 있었다).
  unset FAKE_VISUDO_TREE_FAIL AWAKE_VISUDO FAKE_PMSET_FAIL_ON 2>/dev/null || true
  export FAKE_SUDO_NOEXEC=1
  mkdir -p "$TMP/sudoers"; : >"$TMP/sudo.log"
}
teardown() { rm -rf "$TMP"; PATH="$AWAKE_ORIG_PATH"; }
# 특권 명령 로그에 «위험한 대상»이 실렸는가
hit() { grep -q -- "$1" "$TMP/sudo.log" 2>/dev/null; }
plant() { printf '#!/bin/sh\nprintf %%s %s\n' "$2" >"$TMP/evil/$1"; chmod +x "$TMP/evil/$1"; }

# ═══════════════════════════════════════════════════════════════════════════
t "G1 대조군 — 정상 PATH 에서는 봉인이 «작동한다» (수리가 과잉으로 뒤집히면 여기가 운다)"
setup
  err="$(AWAKE_SUDOERS_PATH=/etc/passwd "$AWAKE" uninstall 2>&1 >/dev/null || true)"
  case "$err" in *"안이어야 합니다"*) ok "봉인 밖 경로를 거부한다" ;;
                 *) no "봉인 밖 경로를 거부한다" "거부 메시지" "[$err]" ;; esac
  hit "/etc/passwd" && no "특권 명령이 나가지 않는다" "없음" "$(cat "$TMP/sudo.log")" \
                    || ok "특권 명령이 나가지 않는다"
teardown

t "G1 MAJOR — 가짜 dirname 을 PATH 에 앞세워도 봉인이 뚫리지 않는다"
# 리뷰어 재현: dirname 이 항상 봉인 디렉토리를 답하게 하면 판정이 통과한다.
setup
  plant dirname "$TMP/sudoers"
  PATH="$TMP/evil:$PATH" AWAKE_SUDOERS_PATH=/etc/passwd "$AWAKE" uninstall >/dev/null 2>&1 || true
  hit "/etc/passwd" && no "uninstall 이 /etc/passwd 를 지우려 하지 않는다" "없음" "$(cat "$TMP/sudo.log")" \
                    || ok "uninstall 이 /etc/passwd 를 지우려 하지 않는다"
teardown

setup
  plant dirname "$TMP/sudoers"
  PATH="$TMP/evil:$PATH" AWAKE_SUDOERS_PATH=/Library/LaunchDaemons/pwned \
    "$AWAKE" install --sudoers-only >/dev/null 2>&1 || true
  hit "/Library/LaunchDaemons/pwned" \
    && no "install 이 임의 위치에 root 파일을 만들지 않는다" "없음" "$(cat "$TMP/sudo.log")" \
    || ok "install 이 임의 위치에 root 파일을 만들지 않는다"
teardown

t "G1b MAJOR — 가짜 basename 으로 «sudo 가 무시하는 파일명» 검사를 건너뛸 수 없다"
# '.' 이 든 이름에 설치되면 @includedir 가 조용히 건너뛰어 «거짓 성공»이 된다.
setup
  plant basename "awake"
  out="$(PATH="$TMP/evil:$PATH" AWAKE_SUDOERS_PATH="$TMP/sudoers/awake.bak" \
         "$AWAKE" install --sudoers-only 2>&1 || true)"
  case "$out" in *"'.' 이 있으면"*) ok "'.' 이 든 파일명을 여전히 거부한다" ;;
                 *) no "'.' 이 든 파일명을 여전히 거부한다" "거부 메시지" "[$(printf '%s' "$out" | tail -1)]" ;; esac
teardown

t "G2 MAJOR — 봉인의 «기준»을 환경변수로 갈아끼워 뚫을 수 없다 (순환 차단)"
# 리뷰어 재현: AWAKE_SUDOERS_DIR=/etc 를 함께 주면 want==got 이 되어 통과한다.
setup
  AWAKE_SUDOERS_DIR=/etc AWAKE_SUDOERS_PATH=/etc/passwd "$AWAKE" uninstall >/dev/null 2>&1 || true
  hit "/etc/passwd" && no "DIR 을 /etc 로 바꿔도 /etc/passwd 를 지우려 하지 않는다" "없음" "$(cat "$TMP/sudo.log")" \
                    || ok "DIR 을 /etc 로 바꿔도 /etc/passwd 를 지우려 하지 않는다"
teardown
setup
  AWAKE_SUDOERS_DIR=/etc AWAKE_AUDIT_SUDOERS=/etc/sudoers "$AWAKE" audit disable >/dev/null 2>&1 || true
  hit "/etc/sudoers" && no "audit disable 이 /etc/sudoers 를 지우려 하지 않는다" "없음" "$(cat "$TMP/sudo.log")" \
                     || ok "audit disable 이 /etc/sudoers 를 지우려 하지 않는다"
teardown

t "G2 대조군 — «사용자가 이미 쓸 수 있는» 디렉토리로의 오버라이드는 계속 허용된다"
# 이게 없으면 수리가 테스트 하네스 전체를 깨뜨린다. 오버라이드가 아무 권한도
# 얻어주지 않는 경우(=그 디렉토리에 원래 쓸 수 있는 경우)는 막을 이유가 없다.
setup
  out="$("$AWAKE" install --sudoers-only 2>&1 || true)"
  case "$out" in *"설치"*) ok "임시 디렉토리로의 오버라이드는 동작한다" ;;
                 *) no "임시 디렉토리로의 오버라이드는 동작한다" "설치 성공" "[$(printf '%s' "$out" | tail -1)]" ;; esac
teardown

t "G3 MINOR — who 가 격리를 무시하고 «실제» /etc/sudoers.d 를 읽지 않는다"
setup
  out="$("$AWAKE" who 2>&1 || true)"
  case "$out" in *"/etc/sudoers.d/"*) no "오버라이드된 디렉토리를 본다" "실제 경로 미출력" "실제 /etc/sudoers.d 나열" ;;
                 *) ok "오버라이드된 디렉토리를 본다" ;; esac
teardown

t "G4 MINOR — 감사 로그 대상 허용목록에 «전역 쓰기 가능» 디렉토리가 없다"
# /tmp·/private/var/tmp 는 drwxrwxrwt 다. 다른 로컬 사용자가 링크를 선점하면
# root 로 도는 sudo 의 로그 쓰기가 엉뚱한 파일에 append 될 수 있다.
setup
  for p in /tmp/awake-x.log /private/var/tmp/awake-x.log; do
    err="$(AWAKE_AUDIT_LOG="$p" "$AWAKE" audit enable 2>&1 >/dev/null || true)"
    case "$err" in *"감사 로그는"*) ok "$p 를 거부한다" ;;
                   *) no "$p 를 거부한다" "거부 메시지" "[$(printf '%s' "$err" | tail -1)]" ;; esac
  done
  err="$(AWAKE_AUDIT_LOG=/var/log/awake-sudo.log "$AWAKE" audit enable 2>&1 >/dev/null || true)"
  case "$err" in *"감사 로그는"*) no "대조군: /var/log 는 계속 허용한다" "거부 아님" "거부됨" ;;
                 *) ok "대조군: /var/log 는 계속 허용한다" ;; esac
teardown

t "G5 MAJOR — 트리 전체 검증에 실패하면 «자기가 되돌린다» (sudo 를 벽돌로 만들지 않는다)"
# 이 롤백이 sudo 를 통째로 못 쓰게 되는 것을 막는 «유일한» 장치인데, 지금까지
# 아무도 그 «행동»을 본 적이 없었다 — 블록이 real_parent == /etc/sudoers.d 일
# 때만 돌아서 테스트에서는 실행조차 안 됐고, visudo 에 주입점이 없었으며,
# 유일한 단언은 소스 텍스트 grep 이었다(롤백 코드를 지워도 통과. 5R 실측).
setup
  unset FAKE_SUDO_NOEXEC      # ⚠ 이 셀은 특권 셸이 «실제로» 돌아야 의미가 있다
  export AWAKE_VISUDO="$ROOT/tests/fake-visudo" FAKE_VISUDO_TREE_FAIL=1
  out="$("$AWAKE" install --sudoers-only 2>&1)"; rc=$?
  [ "$rc" != "0" ] && ok "실패를 종료코드로 알린다 (rc=$rc)" \
                   || no "실패를 종료코드로 알린다" "0 아님" "$rc"
  [ -e "$AWAKE_SUDOERS_PATH" ] \
    && no "실패한 규칙 파일을 «지운다»" "없음" "남아 있음(= sudo 트리 손상 고착)" \
    || ok "실패한 규칙 파일을 «지운다»"
  ls "$AWAKE_SUDOERS_DIR"/*.awake-staging >/dev/null 2>&1 \
    && no "스테이징 잔재도 남기지 않는다" "없음" "잔존" || ok "스테이징 잔재도 남기지 않는다"
teardown
t "G5 대조군 — 검증이 통과하면 규칙이 «남는다» (수리가 반대로 뒤집히면 여기가 운다)"
setup
  unset FAKE_SUDO_NOEXEC
  export AWAKE_VISUDO="$ROOT/tests/fake-visudo"
  "$AWAKE" install --sudoers-only >/dev/null 2>&1
  [ -e "$AWAKE_SUDOERS_PATH" ] && ok "정상 설치는 규칙을 남긴다" \
                              || no "정상 설치는 규칙을 남긴다" "존재" "삭제됨"
teardown
t "G5 보안 — 상승 경로의 주입 손잡이는 «실제로 상승할 때» 무시된다"
# 이 손잡이들(AWAKE_VISUDO·AWAKE_PMSET)은 as_root 로 실행되는 자리에 있다.
# 진짜 sudo 를 쓰는 상황에서 환경변수로 임의 바이너리를 root 로 돌릴 수 있으면
# 안 된다. 그래서 sudo 가 «주입된» 상태에서만 오버라이드를 받는다.
#
# ⚠ 이 셀을 「install 을 돌려 evil visudo 가 실행되는지」로 짜면 «공허»해진다 —
#   --print-only 는 visudo 에 닿지도 않는다(실측: 가드를 무력화해도 초록이었다).
#   그래서 실제 특권 명령을 «전혀» 돌리지 않으면서 가드만 재도록 바꿨다:
#   AWAKE_SUDO 를 기본값으로 두고 «죽는» 가짜 pmset 을 주입한다. 가드가 살아
#   있으면 주입이 무시되어 진짜 pmset(읽기 전용 -g)이 쓰이므로 status 가 산다.
setup
  printf '#!/bin/bash\nprintf INJECTED >>"%s"\nexit 3\n' "$TMP/injected" >"$TMP/evil/pmset"
  chmod +x "$TMP/evil/pmset"
  AWAKE_SUDO=/usr/bin/sudo AWAKE_PMSET="$TMP/evil/pmset" "$AWAKE" status >/dev/null 2>&1; rc=$?
  [ -e "$TMP/injected" ] && no "진짜 sudo 경로에서는 주입을 무시한다" "미실행" "주입된 바이너리가 실행됨" \
                         || ok "진짜 sudo 경로에서는 주입을 무시한다"
  eq "그래서 status 는 정상 동작한다" "0" "$rc"
teardown
t "G5 대조군 — sudo 가 주입된(테스트) 상태에서는 오버라이드가 «먹는다»"
# 보안 셀과 «대칭»이다. 이게 없으면 가드가 반대로 뒤집혀 오버라이드가 영영
# 무시돼도 아무도 모른다 — 그러면 하네스 전체가 실제 시스템을 겨누게 된다.
setup
  printf '#!/bin/bash\nprintf INJECTED >>"%s"\nexit 3\n' "$TMP/injected2" >"$TMP/evil/pmset"
  chmod +x "$TMP/evil/pmset"
  AWAKE_SUDO="" AWAKE_PMSET="$TMP/evil/pmset" "$AWAKE" status >/dev/null 2>&1 || true
  [ -e "$TMP/injected2" ] && ok "주입된 가짜 pmset 이 실제로 쓰인다" \
                          || no "주입된 가짜 pmset 이 실제로 쓰인다" "실행됨" "무시됨(가드가 뒤집혔다)"
teardown

t "G5 회귀 — 가드 함수가 «쓰이는 곳보다 앞»에 정의돼 있다"
# 실측: 뒤에 두었더니 호출이 command-not-found 로 조용히 거짓이 되어 주입이
# 통째로 무시됐고, 테스트가 실제 pmset 을 겨눴다. 문법 검사로는 안 잡힌다.
def_ln="$(grep -n '^_priv_injectable()' "$ROOT/bin/awake" | head -1 | cut -d: -f1)"
use_ln="$(grep -n '_priv_injectable; then' "$ROOT/bin/awake" | head -1 | cut -d: -f1)"
if [ -n "$def_ln" ] && [ -n "$use_ln" ] && [ "$def_ln" -lt "$use_ln" ]; then
  ok "정의(${def_ln}행) 가 첫 사용(${use_ln}행) 보다 앞이다"
else
  no "정의가 첫 사용보다 앞이다" "정의 < 사용" "정의=${def_ln:-없음} 사용=${use_ln:-없음}"
fi

printf '\n────────────────────────────\n'
printf '5R 오라클 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
