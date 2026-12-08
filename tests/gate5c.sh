#!/bin/bash
# 5차 적대 리뷰(정확성) 발견의 오라클.
#
# ⚠ 수리 «전»에 썼고, 리뷰어가 보고한 재현을 내가 직접 돌려 확인한 뒤 옮겼다.
#
# 세 가지를 잰다. 앞의 둘은 «내가 4R 에서 넣은 수정»이 만든 것이다.
#
#  C1  4R 은 「보호만 풀리고 작업은 산다」를 유한 대기 + KILL 격상으로 막았다고
#      선언했다. 그런데 대기 루프가 «직접 자식» 하나만 본다. 자식이 시그널에
#      순순히 죽고 손자가 버티면 루프가 즉시 끝나 KILL 격상이 발동하지 않는다.
#      실측: flag_after=0 인데 손자 생존 = 뚜껑 보호 없이 작업이 계속 돈다.
#      (SIGTERM 정리에 5초 걸리는 평범한 워커도 같다 — 그 5초가 무방비다.)
#      코드 주석이 "부모를 먼저 죽이면 손자가 고아가 된다"라고 손자를 계약에
#      명시하고 있으므로 범위 밖이 아니라 «같은 계약의 미이행»이다.
#
#  C2  4R 이 SIGINT 처분 복원을 위해 넣은 perl 래퍼가 «실행 의미»를 바꿨다.
#      perl 의 exec LIST 는 원소가 하나면 /bin/sh -c 로 넘긴다(문서화된 동작).
#      → 공백이 든 경로 하나를 주면 셸이 쪼개서 깨지고,
#        메타문자가 든 문자열은 «의도치 않게 셸 해석»된다.
#      awake 는 "명령을 그대로 exec 한다"고 약속하는 도구다. 실측:
#        awake run "/tmp/My Tools/build.sh"  → Died at -e line 1.
#        awake run '/bin/echo A; /bin/echo B' → B 까지 실행됨(셸 해석)
#      해법은 블록 형태 exec { $ARGV[0] } @ARGV — 원소 수와 무관하게 셸을 안 거친다.
#
#  C3  락 stale 회수 분기의 continue 가 waited 증가와 sleep 을 «둘 다» 건너뛴다.
#      mv 회수가 계속 실패하면 LOCK_TIMEOUT 을 우회해 바쁜 대기로 영원히 돈다.
#      = 플래그를 내리는 모든 경로(off·force-off·워치독)가 막힌다.
#
# 실행: tests/gate5c.sh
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
  export HOME="$TMP/home"; mkdir -p "$HOME" "$TMP/shadow"
  printf '#!/bin/bash\nexit 1\n' >"$TMP/shadow/sudo"; chmod +x "$TMP/shadow/sudo"
  PATH="$TMP/shadow:$AWAKE_ORIG_PATH"; export PATH
  printf '0\n' >"$TMP/flag"
  export FAKE_PMSET_STATE="$TMP/flag" AWAKE_PMSET="$ROOT/tests/fake-pmset" AWAKE_SUDO="" \
         AWAKE_STATE_DIR="$TMP/state" AWAKE_OSASCRIPT="$ROOT/tests/fake-osascript" \
         FAKE_OSA_LOG="$TMP/osa.log" AWAKE_AGENT_PLIST="$TMP/agent.plist"
}
teardown() { chflags -R nouchg "$TMP" 2>/dev/null || true; rm -rf "$TMP"; PATH="$AWAKE_ORIG_PATH"; }
flag() { tr -d '[:space:]' <"$FAKE_PMSET_STATE"; }

# ═══════════════════════════════════════════════════════════════════════════
t "C1 BLOCKING — 직접 자식이 죽어도 «손자»가 남으면 보호를 풀지 않는다"
setup
  cat >"$TMP/w.sh" <<EOS
#!/bin/bash
/bin/bash -c 'trap "" TERM HUP; printf %s \$\$ >"$TMP/g"; sleep 60' &
wait
EOS
  chmod +x "$TMP/w.sh"
  "$AWAKE" run "$TMP/w.sh" >/dev/null 2>&1 & r=$!
  sleep 1.5; g="$(cat "$TMP/g" 2>/dev/null || printf '')"
  [ -n "$g" ] && ok "사전조건: 손자 pid 를 잡았다" \
              || no "사전조건: 손자 pid 를 잡았다" "pid 기록" "비어 있음(측정 실패)"
  kill -TERM $r 2>/dev/null
  dead=no; i=0
  while [ "$i" -lt 60 ]; do
    if [ -z "$g" ] || ! kill -0 "$g" 2>/dev/null; then dead=yes; break; fi
    i=$((i + 1)); sleep 0.1
  done
  eq "손자도 6초 안에 정리된다" "yes" "$dead"
  wait $r 2>/dev/null; [ -n "$g" ] && kill -9 "$g" 2>/dev/null
  eq "그 뒤 플래그가 해제된다" "0" "$(flag)"
teardown

t "C1 대조군 — 평범한 자식은 여전히 빨리 끝난다 (과잉 대기 금지)"
setup
  "$AWAKE" run /bin/sleep 30 >/dev/null 2>&1 & r=$!; sleep 1.2
  s0=$(date +%s); kill -TERM $r 2>/dev/null; wait $r 2>/dev/null; el=$(( $(date +%s) - s0 ))
  [ "$el" -lt 4 ] && ok "정상 자식은 4초 안에 정리된다 (${el}초)" \
                  || no "정상 자식은 4초 안에 정리된다" "4초 미만" "${el}초"
  eq "플래그 해제" "0" "$(flag)"
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "C2 MAJOR — awake run 은 명령을 «그대로» exec 한다 (셸을 거치지 않는다)"
setup
  mkdir -p "$TMP/My Tools"
  printf '#!/bin/bash\nprintf RAN_OK\n' >"$TMP/My Tools/build.sh"; chmod +x "$TMP/My Tools/build.sh"
  out="$("$AWAKE" run "$TMP/My Tools/build.sh" 2>/dev/null || true)"
  case "$out" in *RAN_OK*) ok "공백이 든 경로가 실행된다" ;;
                 *) no "공백이 든 경로가 실행된다" "RAN_OK" "[$out]" ;; esac
teardown
setup
  out="$("$AWAKE" run '/bin/echo A; /bin/echo LEAKED' 2>/dev/null || true)"
  case "$out" in *LEAKED*) no "단일 인자를 셸 해석하지 않는다" "LEAKED 없음" "[$out]" ;;
                 *) ok "단일 인자를 셸 해석하지 않는다" ;; esac
teardown
setup
  "$AWAKE" run /definitely/not/here >/dev/null 2>&1; rc=$?
  eq "없는 명령은 127 (셸 규약)" "127" "$rc"
  : >"$TMP/noexec"; chmod 644 "$TMP/noexec"
  "$AWAKE" run "$TMP/noexec" >/dev/null 2>&1; rc=$?
  eq "실행 권한이 없으면 126 (셸 규약)" "126" "$rc"
  eq "실패해도 플래그를 남기지 않는다" "0" "$(flag)"
teardown
t "C2 대조군 — 평범한 다중 인자 실행은 그대로 동작한다"
setup
  out="$("$AWAKE" run /bin/echo hello world 2>/dev/null || true)"
  case "$out" in *"hello world"*) ok "다중 인자가 그대로 전달된다" ;;
                 *) no "다중 인자가 그대로 전달된다" "hello world" "[$out]" ;; esac
teardown

# ═══════════════════════════════════════════════════════════════════════════
t "C3 MAJOR — stale 락 회수에 실패해도 LOCK_TIMEOUT 안에 포기한다"
setup
  export AWAKE_LOCK_TIMEOUT=5
  "$AWAKE" on 1h >/dev/null 2>&1
  # ⚠ 주입을 바꿨다. 예전에는 chmod 555 "$AWAKE_STATE_DIR" 로 mv 를 막았는데,
  #   6R 이 ensure_dirs 에 「쓰기 가능한가」 검사를 넣으면서 그 주입이 «측정하려던
  #   코드에 도달하기 전에» 죽게 됐다 — 오라클이 조용히 공허해졌고 5R 수정을
  #   그대로 되돌려도 전 스위트가 초록이었다(6R 게이트 실측).
  #   지금은 «부모는 쓰기 가능한데 .lock 만 immutable» 로 같은 상황을 만든다:
  #   stale 판정은 나지만 mv 회수가 EPERM 으로 실패한다.
  mkdir -p "$AWAKE_STATE_DIR/.lock"; printf '999999' >"$AWAKE_STATE_DIR/.lock/pid"  # 죽은 pid = stale
  chflags uchg "$AWAKE_STATE_DIR/.lock"                                              # mv 회수 불가
  "$AWAKE" off >/dev/null 2>&1 & q=$!
  i=0; done_=no
  while [ "$i" -lt 150 ]; do            # 최대 15초
    kill -0 $q 2>/dev/null || { done_=yes; break; }
    i=$((i + 1)); sleep 0.1
  done
  eq "타임아웃(5초) 을 넘겨 매달리지 않는다" "yes" "$done_"
  kill -9 $q 2>/dev/null; wait $q 2>/dev/null
  chflags nouchg "$AWAKE_STATE_DIR/.lock" 2>/dev/null || true
teardown
t "C3 대조군 — 정상 상태에서는 락을 문제없이 잡는다"
setup
  "$AWAKE" on 1h >/dev/null 2>&1
  eq "on 이 정상 동작한다" "1" "$(flag)"
  "$AWAKE" off >/dev/null 2>&1
  eq "off 가 정상 동작한다" "0" "$(flag)"
teardown

printf '\n────────────────────────────\n'
printf '5R 정확성 오라클 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
