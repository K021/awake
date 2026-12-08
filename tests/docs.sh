#!/bin/bash
# 문서 정합성 오라클 — README 의 «주장»을 기계가 검증한다.
#
# 왜 필요한가
# -----------
# 이 저장소의 문서는 사람이 숫자를 세어 옮겨 적었고, 그래서 낡았다. 실측 상태:
#   · README.md 는 「304 isolated test cases」·「coverage 127」·「pty 19」를 주장했지만
#     실제는 338·143·23 이었다.
#   · 같은 README 안에서 「replaying … fails 23 cases」와 「expect 53 failures」가
#     서로 충돌했다. 둘 다 틀렸다 — 격리된 하네스의 실측값은 54 다(D4 주석 참조).
#   · README 가 독자에게 시키는 대조 명령이 «독자의 실제 ~/Library/LaunchAgents»
#     에 LaunchAgent 를 만들었다 — 구버전 awake 는 AWAKE_AGENT_PLIST 주입을 무시하고
#     $HOME 을 하드코딩하기 때문이다(실측: /tmp/old-awake 를 가리키는 plist 발견).
#
# 그래서 숫자를 사람이 아니라 «스위트가 낸 값»(tests/.counts)과 대조한다.
# .counts 는 run-all.sh 가 매 실행마다 쓴다.
#
# 실행: tests/docs.sh      (tests/.counts 가 필요 — 없으면 «측정 실패»로 exit 2)
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# ⚠ 테스트에서 다른 파일을 겨눌 수 있어야 한다(이 오라클 자신을 시험하기 위해).
COUNTS="${AWAKE_COUNTS:-$ROOT/tests/.counts}"

PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); printf '  \033[32m✓\033[0m %s\n' "$1"; }
no() { FAIL=$((FAIL+1)); printf '  \033[31m✗\033[0m %s\n     기대: %s\n     실제: %s\n' "$1" "$2" "$3"
       printf 'FAILED %s\n' "$(printf '%s' "$1" | tr ' ' '_')"; }
eq() { [ "$2" = "$3" ] && ok "$1" || no "$1" "$2" "$3"; }
t()  { printf '\n\033[1m%s\033[0m\n' "$1"; }

# ── 측정 실패와 「불합격」을 «구분»한다 ────────────────────────────────────
# .counts 가 없는 것을 통과로 뭉개면 문서가 낡아도 초록이 된다.
if [ ! -s "$COUNTS" ]; then
  printf '⛔ 측정 실패 — %s 가 없다. 먼저 tests/run-all.sh 를 돌려라.\n' "$COUNTS" >&2
  exit 2
fi
# ⚠ 예전에는 이 파일을 «source» 했다. 두 가지가 틀렸다(7R 실측):
#   ① 손상된 내용이 «셸 명령으로 실행»된다 — 데이터 파일을 실행하면 안 된다.
#      (실측: .counts 에 넣은 `touch /tmp/...` 가 실제로 실행됐다.)
#   ② 키가 하나만 빠져도 set -u 가 산술식에서 터지는데 스크립트는 «계속 돌아»
#      rc=0 으로 「문서 정합성 통과」를 보고했다 — 검증 층 자신의 거짓 초록.
#      두 세션이 run-all 을 동시에 돌리면 append 가 뒤섞여 실제로 그렇게 된다.
# 그래서 «파싱»하고, 조금이라도 이상하면 통과가 아니라 «측정 실패»(2)로 끝낸다.
# ⚠ 손목록 금지(6R 교훈) — run-all.sh 가 «실제로 도는» 스위트에서 유도한다.
#   손으로 들고 있으면 스위트를 추가할 때마다 여기가 낡고, 낡으면 조용히 어긋난다.
NEEDED="$(awk '/^run_suite /{print $2}' "$ROOT/tests/run-all.sh" | tr '\n' ' ')"
counts_die() { printf '⛔ 측정 실패 — %s\n' "$1" >&2; exit 2; }
TOTAL=0
for k in $NEEDED; do
  hits="$(grep -c "^${k}=" "$COUNTS" 2>/dev/null)"; hits="${hits:-0}"
  [ "$hits" = "1" ] || counts_die "$COUNTS 에 «${k}» 이 ${hits}회 (1회여야 한다. 0=중간에 죽은 런, 2+=동시 실행이 섞임)"
  v="$(sed -n "s/^${k}=//p" "$COUNTS")"
  case "$v" in ''|*[!0-9]*) counts_die "«${k}» 의 값이 숫자가 아니다: [$v]" ;; esac
  TOTAL=$(( TOTAL + v ))
  eval "${k}=\$v"
done
# 아는 키 말고 다른 줄이 있으면 그것도 손상 신호다.
# ⚠ 이 가드는 «한 번도 발화한 적이 없었다»(7R 검증체계 리뷰 실측). NEEDED 는
#   `tr '\n' ' '` 산물이라 끝에 공백이 붙고, 그것이 tr 로 «빈 대안»(…|gate7b|)이
#   되어 BSD grep 이 `empty (sub)expression` 으로 rc=2 를 낸다. 2>/dev/null 이
#   메시지를 삼키고 ${extra:-0} 이 0 으로 뭉개서 조건이 «항상 참» 이었다.
#   이 파일이 스스로 금지한 「측정 실패를 통과로 뭉개기」를 그대로 저지른 것이다.
#   → 끝 공백을 없애고, grep 의 rc 를 «검사» 해서 0/1 이 아니면 측정 실패로 끝낸다.
_alt="$(printf '%s' "$NEEDED" | sed 's/[[:space:]]*$//' | tr ' ' '|')"
[ -n "$_alt" ] || counts_die "스위트 목록을 run-all.sh 에서 뽑지 못했다"
extra="$(grep -vcE "^(${_alt})=[0-9]+$" "$COUNTS")"; _grc=$?
[ "$_grc" -le 1 ] || counts_die "«알 수 없는 줄» 검사를 수행하지 못했다 (grep rc=$_grc)"
[ "${extra:-0}" = "0" ] || counts_die "$COUNTS 에 알 수 없는 줄이 ${extra}개 있다"

claim() { # 파일 정규식 → 첫 캡처
  grep -oE "$2" "$ROOT/$1" 2>/dev/null | head -1 | grep -oE '[0-9]+' | head -1
}

t "D1 README.md 의 «총 케이스 수»가 실제와 같다"
eq "all NNN"        "$TOTAL" "$(claim README.md 'all [0-9]+')"
eq "NNN isolated"   "$TOTAL" "$(claim README.md '[0-9]+ isolated test cases')"

t "D2 README.ko.md 의 «총 케이스 수»가 실제와 같다"
eq "전체 NNN케이스"  "$TOTAL" "$(claim README.ko.md '전체 [0-9]+케이스')"

t "D3 스위트별 수치가 실제와 같다"
# ⚠ 손목록 금지 — run-all.sh 에서 유도한다(gate7b 추가 때 실제로 손으로 고쳐야 했다).
for pair in $(awk '/^run_suite /{print $2":"$3}' "$ROOT/tests/run-all.sh"); do
  key="${pair%%:*}"; file="${pair##*:}"
  eval "want=\$$key"
  for doc in README.md README.ko.md; do
    got="$(grep -E "tests/$file" "$ROOT/$doc" 2>/dev/null | grep -oE '#[[:space:]]+[0-9]+' | grep -oE '[0-9]+' | head -1)"
    if [ -z "$got" ]; then
      no "$doc 가 tests/$file 의 수를 적는다" "숫자 있음" "없음"
    else
      eq "$doc · tests/$file" "$want" "$got"
    fi
  done
done

t "D4 «구버전 대조» 실패 건수 주장이 서로 일치한다"
# 실측(2026-09-03, HOME 격리 도입 후): 371398d 에 회귀 스위트를 돌리면
# 45 통과 · 54 실패, 약 153초. 격리 «전»에는 53 이었다 — 케이스 간에 HOME 을
# 공유하던 탓에 배터리 알림 케이스 하나의 결과가 앞선 케이스의 잔재에 좌우됐다.
# 즉 옛 53 은 «누수의 산물»이고 54 가 격리된 하네스의 값이다.
# ⚠ 이 값은 하네스에 의존한다 — 스위트를 고치면 구버전 대조를 재측정해야 한다
#   (재측정 보조 스크립트는 비공개 개발 저장소에 있다).
# ⚠ 이 값은 «결정적이지 않다» — 연속 실행에서 53 과 54 가 번갈아 나온다(케이스 하나가
#   뒤집힌다. 원인 미확정). 그래서 단일 값이 아니라 «세 곳이 서로 일치하는가» 와
#   «관측 범위 안인가» 를 잰다. 단일 값을 박으면 문서가 절반의 확률로 거짓이 된다.
en="$(claim README.md 'fails [0-9]+-[0-9]+ cases')"
en2="$(claim README.md 'expect [0-9]+-[0-9]+ failures')"
ko="$(claim README.ko.md '\*\*[0-9]+~[0-9]+건 실패\*\*')"
eq "세 곳의 «하한»이 일치한다 (본문·명령)" "$en" "$en2"
eq "세 곳의 «하한»이 일치한다 (영문·한글)" "$en" "$ko"
case "$en" in 53) ok "하한이 관측 범위(53~54) 안이다" ;;
              *)  no "하한이 관측 범위(53~54) 안이다" "53" "$en" ;; esac
grep -q 'not deterministic' "$ROOT/README.md" \
  && ok "README.md 가 «결정적이지 않음»을 밝힌다" \
  || no "README.md 가 «결정적이지 않음»을 밝힌다" "명시 있음" "없음"
grep -q '결정적이지 않다' "$ROOT/README.ko.md" \
  && ok "README.ko.md 가 «결정적이지 않음»을 밝힌다" \
  || no "README.ko.md 가 «결정적이지 않음»을 밝힌다" "명시 있음" "없음"

t "D5 문서가 시키는 대조 명령이 «독자의 실제 홈»을 오염시키지 않는다"
# 구버전 awake 는 AWAKE_AGENT_PLIST 를 무시하고 $HOME 을 하드코딩한다. 그러므로
# 안전은 문서의 주의문이 아니라 «하네스»가 보장해야 한다.
miss=""
# ⚠ 손목록 금지 — run-all.sh 가 실제로 도는 스위트에서 유도한다(6R).
for f in $(awk '/^run_suite /{print $3}' "$ROOT/tests/run-all.sh"); do
  grep -q 'export HOME=' "$ROOT/tests/$f" || miss="$miss $f"
done
eq "모든 스위트가 HOME 을 격리한다" "" "$miss"

t "D8 «검증 도구 자신» 의 수치도 문서와 대조한다"
# ⚠ D3 은 run_suite 목록만 본다. mutation/harness/docs 는 그 «밖»이라 어떤 셀도
#   그 수치를 안 봤고, 그래서 README 가 「뮤턴트 20종」이라 적은 채 실제 32종이
#   되도록 계속 초록이었다(오차 12). 뮤턴트를 «조용히 지워도» 초록이라는 뜻이다 —
#   수렴 주장의 토대가 스스로 감시되지 않았다.
_nmut="$(grep -c '"suite":' "$ROOT/tests/mutants.json")"
for doc in README.md README.ko.md; do
  _got="$(grep -oE '(re-plants|되돌린 보호|매 실행마다) [0-9]+' "$ROOT/$doc" \
          | grep -oE '[0-9]+' | head -1)"
  eq "${doc} 의 뮤턴트 종수" "$_nmut" "${_got:-없음}"
done

t "D6 문서가 «제품 출력»이라고 인용한 문자열이 실제로 존재한다"
# ⚠ 6R 실측: docs/awake-사용법.md 의 두 핵심 표가 «제거된 Amphetamine 연동» 기준이라
#   제품에 존재하지 않는 출력으로 안내하고 있었다. 그 표를 따라간 사용자는
#   「Amphetamine 은 아니구나」라고 잘못 배제한 뒤 있지도 않은 수동 sudo 를 찾는다.
#   숫자만 검사하던 이 오라클이 산문 주장을 못 봤기 때문에 5R 까지 살아남았다.
for str in "awake 전용" \
           "없음 — 다른 규칙에 편승 중" \
           "awake 아님 → 수동 sudo 또는 미탐지 주체"; do
  if grep -qF -- "$str" "$ROOT/bin/awake"; then
    for doc in docs/awake-사용법.md; do
      grep -qF -- "$str" "$ROOT/$doc" \
        && ok "${doc} 가 인용한 «${str}» 이 제품에 있다" \
        || no "${doc} 가 «${str}» 을 인용한다" "인용 있음" "문서에 없음"
    done
  else
    no "제품에 «${str}» 이 있다" "존재" "bin/awake 에 없음"
  fi
done

t "D7 «제거된» 기능을 문서가 여전히 광고하지 않는다"
# awake 는 어떤 외부 앱도 조회하지 않는다(코드 헤더의 명시적 약속).
for doc in README.md README.ko.md docs/awake-사용법.md; do
  n="$(grep -c "AWAKE_AMPHETAMINE" "$ROOT/$doc" 2>/dev/null || true)"
  eq "${doc} 에 AWAKE_AMPHETAMINE 없음" "0" "$n"
done
eq "제품에도 AWAKE_AMPHETAMINE 없음" "0" "$(grep -c 'AWAKE_AMPHETAMINE' "$ROOT/bin/awake" || true)"

printf '\n────────────────────────────\n'
printf '문서 정합성 — 통과 %d · 실패 %d   (실측 총계 %d)\n' "$PASS" "$FAIL" "$TOTAL"
[ "$FAIL" -eq 0 ] || exit 1
