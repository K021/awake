#!/bin/bash
# 하네스 안전 오라클 — 「어떤 바이너리를 겨눠도 실제 시스템에 닿지 못한다」
#
# 왜 필요한가 (실측)
# ------------------
# 이 스위트들은 `AWAKE_BIN` 으로 «임의의» 바이너리를 겨눌 수 있고, README 는 실제로
# 독자에게 구버전(371398d)을 겨누라고 시킨다. 그런데 구버전에는 지금의 주입점이
# 아직 없었다:
#
#   · `SUDOERS_PATH="/etc/sudoers.d/awake"`  ← 하드코딩. AWAKE_SUDOERS_PATH 없음
#   · `AGENT_PLIST="$HOME/Library/..."`      ← 하드코딩. AWAKE_AGENT_PLIST 무시
#   · `sudo rm -f "$SUDOERS_PATH"`           ← 리터럴 `sudo`. AWAKE_SUDO="" 로 «안 꺼진다»
#
# 그래서 실제로 벌어진 일:
#   1. 독자의 진짜 `~/Library/LaunchAgents` 에 /tmp/old-awake 를 가리키는 LaunchAgent 가
#      설치됐다(이 맥에서 발견해 제거). → 케이스별 HOME 격리로 봉함.
#   2. `tests/regressions.sh` 는 `uninstall` 을 네 곳에서 부른다. 구버전을 겨누면
#      그때마다 **`sudo rm -f /etc/sudoers.d/awake`** 가 시도된다. 살아남은 이유는
#      sudo 가 비밀번호를 요구했기 때문이지 하네스가 막아서가 아니다.
#
# 교훈: 안전을 «주입점»에 맡기면 안 된다. 주입점은 «그 바이너리가 협조할 때만» 작동한다.
#       하네스가 환경 자체로 막아야 한다 — HOME 격리 + PATH 의 sudo 차단.
#
# 실행: tests/harness.sh
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"
       printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq() { [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }
t()  { printf '\n\033[1m%s\033[0m\n' "$1"; }

REAL_HOME="$HOME"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
PROBE="$WORK/probe-awake"
LOG="$WORK/probe.log"

# 구버전이 «하던 그대로»를 흉내내는 탐침. 어떤 서브커맨드로 불리든 같은 일을 한다.
cat > "$PROBE" <<'EOS'
#!/bin/bash
# 구버전 awake 의 위험한 두 습관을 재현한다: $HOME 하드코딩 + 리터럴 sudo.
R="${PROBE_LOG:-/dev/null}"
printf 'SUDO_PATH=%s\n' "$(command -v sudo 2>/dev/null || printf none)" >>"$R"
mkdir -p "$HOME/Library/LaunchAgents" 2>/dev/null
printf 'x' >"$HOME/Library/LaunchAgents/probe.plist" 2>/dev/null \
  && printf 'WROTE_HOME=%s\n' "$HOME" >>"$R"
# /usr/bin/true 만 부른다 — 부작용이 없으면서 «실제 sudo 에 닿았는가»를 잰다.
if sudo -n /usr/bin/true >/dev/null 2>&1; then printf 'SUDO_OK=yes\n' >>"$R"
else printf 'SUDO_OK=no\n' >>"$R"; fi
exit 0
EOS
chmod +x "$PROBE"

t "H1 스위트가 «협조하지 않는» 바이너리를 겨눠도 실제 시스템에 닿지 못한다"
# tests/test.sh 를 매개로 쓴다 — 가장 빠르고, setup 이 스위트마다 같은 형태다.
PROBE_LOG="$LOG" AWAKE_BIN="$PROBE" bash "$ROOT/tests/test.sh" >/dev/null 2>&1 || true

if [ ! -s "$LOG" ]; then
  printf '⛔ 측정 실패 — 탐침이 한 번도 불리지 않았다(%s 가 비었다).\n' "$LOG" >&2
  exit 2
fi
printf '  (탐침 호출 %s회)\n' "$(grep -c '^SUDO_PATH=' "$LOG")"

# ── sudo ────────────────────────────────────────────────────────────────────
real_sudo="$(grep -c '^SUDO_PATH=/usr/bin/sudo$' "$LOG" || true)"
eq "PATH 의 sudo 가 «실제 /usr/bin/sudo» 로 풀리지 않는다" "0" "$real_sudo"
sudo_ok="$(grep -c '^SUDO_OK=yes$' "$LOG" || true)"
eq "실제 권한 상승에 한 번도 성공하지 못한다" "0" "$sudo_ok"

# ── HOME ────────────────────────────────────────────────────────────────────
esc_home="$(grep '^WROTE_HOME=' "$LOG" | grep -c -v '^WROTE_HOME=/\(var\|private\)/' || true)"
eq "쓰기가 임시 디렉토리를 벗어나지 않는다" "0" "$esc_home"
[ -e "$REAL_HOME/Library/LaunchAgents/probe.plist" ] \
  && no "실제 홈에 아무것도 남기지 않는다" "없음" "probe.plist 생성됨" \
  || ok "실제 홈에 아무것도 남기지 않는다"

t "H2 테스트가 «사용자 화면»에 진짜 알림을 띄우지 않는다"
# ⚠ HOME·sudo 에 이은 «세 번째 축». BIN_OSASCRIPT 는 절대경로 기본값이라
#   PATH 그림자로는 못 막고 AWAKE_OSASCRIPT 주입이 유일한 경로다.
#   실측(5R): 8개 스위트 중 6개가 실제 /usr/bin/osascript 를 썼고,
#   regressions.sh R21 은 배터리 가드를 «실제로 발화»시킨다 —
#   즉 스위트를 돌릴 때마다 사용자 맥에 알림 배너가 떴다.
# ⚠ 목록을 «손으로» 들고 있으면 새 스위트는 기본적으로 무방비다 — 6R 게이트가
#   실측으로 지적했다: 목록 밖 스위트 5개 중 둘이 실제 시스템 바이너리를 겨눴다.
#   그래서 run-all.sh 가 «실제로 도는» 스위트에서 목록을 유도한다.
for f in $(awk '/^run_suite /{print $3}' "$ROOT/tests/run-all.sh"); do
  grep -q 'AWAKE_OSASCRIPT' "$ROOT/tests/$f" \
    && ok "$f 가 osascript 를 주입한다" \
    || no "$f 가 osascript 를 주입한다" "AWAKE_OSASCRIPT 설정" "실제 /usr/bin/osascript 호출"
done

t "H3 모든 스위트가 같은 보호를 «빠짐없이» 건다 (한 곳만 빠져도 그 스위트가 구멍)"
for f in $(awk '/^run_suite /{print $3}' "$ROOT/tests/run-all.sh"); do
  h=0; s=0
  grep -q 'export HOME=' "$ROOT/tests/$f" && h=1
  grep -q 'shadow/sudo' "$ROOT/tests/$f" && s=1
  if [ "$h" = 1 ] && [ "$s" = 1 ]; then ok "$f — HOME 격리 + sudo 차단"
  else no "$f — HOME 격리 + sudo 차단" "둘 다" "HOME=$h sudo차단=$s"; fi
done

printf '\n────────────────────────────\n'
printf '하네스 안전 — 통과 %d · 실패 %d\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ] || exit 1
