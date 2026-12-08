#!/bin/bash
# 4R 적대 게이트가 «관찰한» 결함들의 오라클.
#
# ⚠ 이 파일은 «내 수리»가 아니라 «게이트 보고의 재현 절차»에서 뽑았다.
#    수리에서 뽑으면 수리의 착각을 그대로 물려받는다(gate-repair 원칙).
#    각 항목에 대조군(이미 옳게 도는 갈래·정상 입력)을 함께 넣어, 수리가
#    반대 방향으로 뒤집히거나 과잉 차단해도 잡히게 한다.
#
# 실행: tests/gate4r.sh      (AWAKE_BIN 으로 대상 지정 가능)
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
AWAKE_ORIG_PATH="$PATH"   # setup 이 매번 prepend 해도 PATH 가 자라지 않도록 원본을 1회 캡처
AWAKE="${AWAKE_BIN:-$ROOT/bin/awake}"
PASS=0; FAIL=0
ok(){ PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no(){ FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"
      printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq(){ [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }
t(){ printf '\n\033[1m%s\033[0m\n' "$1"; }
mk(){ TMP="$(mktemp -d)"; printf '0\n' > "$TMP/flag"
  export HOME="$TMP/home"; mkdir -p "$HOME"   # ⚠ HOME 격리 (위 주석 참조)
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
  export FAKE_PMSET_STATE="$TMP/flag" AWAKE_PMSET="$ROOT/tests/fake-pmset" \
         AWAKE_STATE_DIR="$TMP/state" AWAKE_SUDO="" AWAKE_OSASCRIPT="$ROOT/tests/fake-osascript" \
         AWAKE_SUDOERS_DIR="$TMP" AWAKE_SUDOERS_PATH="$TMP/sudoers-awake"
  unset FAKE_SUDO_DENY_N FAKE_SUDO_LIST_DELAY FAKE_SUDO_LIST_OUT FAKE_PMSET_FAIL_ON AWAKE_SUDO_LIST 2>/dev/null||true; }
rm_(){ rm -rf "$TMP"; }
flag(){ tr -d '[:space:]' < "$FAKE_PMSET_STATE"; }

# ── MAJOR-1 ────────────────────────────────────────────────────────────────
# 게이트 재현: 자식 = `trap "" TERM HUP; sleep 25` → awake 는 0.16초에 나가고
# FLAG_AFTER=0 인데 JOB_STILL_RUNNING=yes. 즉 «작업은 도는데 보호만 풀렸다».
t "MAJOR-1 시그널을 무시하는 자식이 고아가 되지 않는다"
mk
  cat > "$TMP/stub.sh" <<'EOS'
#!/bin/bash
trap "" TERM HUP
printf '%s' $$ > "$1"
sleep 25
EOS
  chmod +x "$TMP/stub.sh"
  "$AWAKE" run "$TMP/stub.sh" "$TMP/pid" >/dev/null 2>&1 &
  r=$!; sleep 1.5; c="$(cat "$TMP/pid" 2>/dev/null || printf '')"
  [ -n "$c" ] && ok "사전조건: 작업 pid 를 잡았다" || no "사전조건: 작업 pid 를 잡았다" "pid 기록" "비어 있음(측정 실패)"
  kill -TERM $r 2>/dev/null
  # ⚠ 시간을 «반드시» 재야 한다. wait 뒤에만 관측하면, 보호를 통째로 지운
  #   뮤턴트도 작업의 sleep 25 가 저절로 끝날 때까지 24초 기다린 뒤 초록이 된다
  #   (실측). 게이트가 본 증상은 「awake 는 0.16초에 나가는데 작업은 산다」이므로
  #   «유한한 창» 안에서 죽는지가 계약이다.
  dead=no; i=0
  while [ "$i" -lt 50 ]; do
    if [ -z "$c" ] || ! kill -0 "$c" 2>/dev/null; then dead=yes; break; fi
    i=$((i + 1)); sleep 0.1
  done
  eq "TERM 을 무시하는 작업도 5초 안에 끝난다" "yes" "$dead"
  wait $r 2>/dev/null
  [ -n "$c" ] && kill -9 "$c" 2>/dev/null
  eq "그 뒤 플래그가 해제된다" "0" "$(flag)"
rm_

t "MAJOR-1 대조군 — 시그널에 «순순히» 응하는 자식은 빨리 끝난다 (과잉 대기 금지)"
mk
  "$AWAKE" run /bin/sleep 30 >/dev/null 2>&1 & r=$!; sleep 1.2
  s0=$(date +%s); kill -TERM $r 2>/dev/null; wait $r 2>/dev/null; el=$(( $(date +%s) - s0 ))
  [ "$el" -lt 3 ] && ok "정상 자식은 3초 안에 정리된다 (${el}초)" || no "정상 자식은 3초 안에 정리" "3초 미만" "${el}초"
  eq "플래그 해제" "0" "$(flag)"
rm_

# ── MAJOR-2 ────────────────────────────────────────────────────────────────
# 게이트 재현: `-l` 이 6초 걸리는 sudo + pmset 이 끄기 거부 → awake off 가
# 6.09초 동안 락을 쥐어 동시 명령이 락 타임아웃으로 죽었다.
t "MAJOR-2 느린 sudo -l 이 임계구역을 붙잡지 않는다"
mk
  export AWAKE_SUDO="$ROOT/tests/fake-sudo" FAKE_SUDO_LIST_DELAY=6 FAKE_SUDO_LOG="$TMP/sudo.log"
  "$AWAKE" on 1h >/dev/null 2>&1
  export FAKE_PMSET_FAIL_ON=0
  s0=$(date +%s); "$AWAKE" off >/dev/null 2>&1; el=$(( $(date +%s) - s0 ))
  [ "$el" -lt 5 ] && ok "해제 실패 진단이 5초 안에 끝난다 (${el}초)" \
    || no "해제 실패 진단이 5초 안에 끝난다" "5초 미만" "${el}초"
rm_
t "MAJOR-2 대조군 — 빠른 sudo 에서는 그대로 빠르다"
mk
  export AWAKE_SUDO="$ROOT/tests/fake-sudo" FAKE_SUDO_LOG="$TMP/sudo.log"
  s0=$(date +%s); "$AWAKE" on 1h >/dev/null 2>&1; el=$(( $(date +%s) - s0 ))
  [ "$el" -lt 3 ] && ok "정상 경로는 3초 안 (${el}초)" || no "정상 경로는 3초 안" "3초 미만" "${el}초"
  eq "플래그가 켜진다" "1" "$(flag)"
rm_

# ── MAJOR-3 ────────────────────────────────────────────────────────────────
# 게이트 재현: `(ALL) NOPASSWD: ALL` 을 내놓는 sudo(= pmset 을 무비번으로 정말
# 실행할 수 있는 사용자)인데 "권한 없음"으로 오진하고, pmset 자체의 실패를
# sudo 문제로 잘못 안내했다.
t "MAJOR-3 넓은 권한(NOPASSWD: ALL)을 «권한 없음»으로 오진하지 않는다"
mk
  export AWAKE_SUDO="$ROOT/tests/fake-sudo" FAKE_SUDO_LOG="$TMP/sudo.log"
  export FAKE_SUDO_LIST_OUT="    (ALL) NOPASSWD: ALL"
  out="$("$AWAKE" status 2>&1)"
  case "$out" in *"권한 없음"*) no "NOPASSWD: ALL 을 권한 있음으로 본다" "권한 없음 아님" "권한 없음 표시" ;;
                 *) ok "NOPASSWD: ALL 을 권한 있음으로 본다" ;; esac
  export FAKE_PMSET_FAIL_ON=1
  err="$("$AWAKE" on 10m 2>&1 >/dev/null)"
  case "$err" in *"sudo 권한이 없습니다"*) no "pmset 실패를 sudo 문제로 오진하지 않는다" "sudo 탓 안 함" "sudo 탓" ;;
                 *) ok "pmset 실패를 sudo 문제로 오진하지 않는다" ;; esac
rm_
t "MAJOR-3 대조군 — 진짜로 권한이 없으면 그렇게 말한다"
mk
  export AWAKE_SUDO="$ROOT/tests/fake-sudo" FAKE_SUDO_DENY_N=1 FAKE_SUDO_LOG="$TMP/sudo.log"
  err="$("$AWAKE" on 10m 2>&1 >/dev/null)"
  case "$err" in *"sudo 권한이 없습니다"*) ok "권한이 없을 때는 그렇게 안내한다" ;;
                 *) no "권한이 없을 때는 그렇게 안내한다" "sudo 권한 안내" "[$err]" ;; esac
rm_

# ── MINOR-1 ────────────────────────────────────────────────────────────────
# 게이트 지적: pgrep 만 비수식이라 PATH 에 없으면 자손이 «조용히» 시그널을
# 못 받는다(|| true 가 부재를 삼킨다).
t "MINOR-1 PATH 를 갈아끼워도 손자까지 시그널이 닿는다"
mk
  mkdir -p "$TMP/shadow"
  # 결함의 «본질»은 부재가 아니라 PATH 의존성이다. PATH 를 통째로 비우면 awake 가
  # mkdir 부터 못 찾고 죽어 손자가 «생기지도» 않는다 → 테스트가 통과로 위장된다(실측).
  # 그래서 pgrep «만» 가짜로 가린다: 비수식 pgrep 이면 이걸 집어 자손을 못 찾는다.
  printf '#!/bin/bash\nexit 1\n' > "$TMP/shadow/pgrep"; chmod +x "$TMP/shadow/pgrep"
  cat > "$TMP/gp.sh" <<'EOS'
#!/bin/bash
/bin/sleep 30 &
printf '%s' $! > "$1"
wait
EOS
  chmod +x "$TMP/gp.sh"
  PATH="$TMP/shadow:$PATH" "$AWAKE" run "$TMP/gp.sh" "$TMP/gpid" >/dev/null 2>&1 &
  r=$!; sleep 1.5; g="$(cat "$TMP/gpid" 2>/dev/null || printf '')"
  # ⚠ 손자를 «못 잡았으면» 그건 통과가 아니라 측정 실패다. 앞선 판에서 정확히
  #   이 구멍(pid 없음 → 무조건 ok)이 결함을 가렸다.
  [ -n "$g" ] && ok "사전조건: 손자 pid 를 잡았다" || no "사전조건: 손자 pid 를 잡았다" "pid 기록" "비어 있음(측정 실패)"
  kill -TERM $r 2>/dev/null; wait $r 2>/dev/null; sleep 0.8
  if [ -z "$g" ]; then :
  elif kill -0 "$g" 2>/dev/null; then
    no "가짜 pgrep 을 앞세워도 손자가 종료된다" "종료" "여전히 실행 중"; kill -9 "$g" 2>/dev/null
  else ok "가짜 pgrep 을 앞세워도 손자가 종료된다"; fi
  eq "그 뒤 플래그가 해제된다" "0" "$(flag)"
rm_

printf '\n────────────────────────────\n'
printf '4R 오라클 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
