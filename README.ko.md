# awake (한국어)

> English documentation: [README.md](README.md)

맥북 **뚜껑을 닫아도 잠들지 않게** 하는 CLI. Amphetamine 없이 동작한다.

```bash
awake run python train.py    # 학습이 도는 동안만 깨어있음 (끝나면 자동 해제)
awake on 2h                  # 2시간만 켠다
awake status                 # 지금 켜져 있나? 누가 켰나? 언제 꺼지나?
awake off                    # 끈다
```

---

## 왜 `caffeinate`로는 안 되는가

`caffeinate`는 power assertion(`PreventUserIdleSystemSleep` 등)을 만든다. 그런데 **뚜껑 닫기는 idle sleep과 완전히 다른 경로**다 — macOS는 이걸 "명시적 sleep 요청"으로 처리하고, 어떤 assertion도 이를 거부하지 못한다. `caffeinate -dimsu`로 플래그를 전부 켜도 뚜껑을 닫으면 잠든다. 외부 모니터가 없으면 애플 공식 클램셸 모드도 성립하지 않는다.

뚜껑을 막는 유일한 레버는 커널의 `SleepDisabled` 플래그다:

```bash
sudo pmset -a disablesleep 1
```

이건 `IOPMrootDomain`이 lid-close 이벤트까지 거부하게 만든다. Amphetamine의 "Closed-Display Mode / Power Protect"가 내부적으로 하는 일도 정확히 이것이다 (`/etc/sudoers.d/amphetamine_PowerProtect` 참조).

## 그럼 왜 도구가 필요한가 — 켜기가 아니라 **끄기**가 어렵다

한 줄이면 켜지는데 도구를 만드는 이유는 세 가지 실측된 위험 때문이다.

**1. 재부팅해도 안 풀린다.**
`SleepDisabled`는 `/Library/Preferences/com.apple.PowerManagement.plist`의 `SystemPowerSettings`에 **디스크로 저장된다.** "잊어도 재부팅하면 되겠지"가 성립하지 않는다. 한 번 켜두고 잊으면 영구히 켜진 채로 남는다.

**2. 전역 플래그를 여러 주체가 공유한다.**
수동 `sudo pmset`, Amphetamine, 스크립트가 모두 같은 플래그 하나를 만진다. 소유권 추적 없이 `disablesleep 0`을 실행하면 **남이 켜둔 것을 조용히 덮어쓴다.** (이 프로젝트는 실제로 그 사고에서 출발했다 — `tests/test.sh`의 테스트 2가 그 회귀 테스트다.)

**3. 이동 중에는 방전·과열이 실재한다.**
가방 안에서 수면이 차단된 채 배터리가 끝까지 빠지면 데이터를 잃는다. 무거운 워크로드면 과열까지 겹친다.

`awake`는 이 셋을 각각 **리스(lease) 모델 · 만료와 워치독 · 배터리 가드**로 다룬다.

---

## 설치

```bash
git clone https://github.com/K021/awake ~/projects/awake
ln -s ~/projects/awake/bin/awake ~/.local/bin/awake   # 또는 PATH 안의 아무 곳
awake install
```

`awake install`은 두 가지를 하고, **비밀번호가 필요한 쪽만 분리**할 수 있다.

| 대상 | 내용 | 비밀번호 |
|---|---|---|
| `/etc/sudoers.d/awake` | `pmset -a disablesleep 0`과 `1` **두 명령만** NOPASSWD 허용. 대상은 **현재 사용자**(그룹 전체가 아님), 실행 계정은 **root로 한정**. | 필요 |
| `~/Library/LaunchAgents/com.awake-cli.watchdog.plist` | 60초마다 워치독 실행 + 로그인 시 자동 실행(`RunAtLoad`) | 불필요 |

```bash
awake install --watchdog-only    # 워치독만 (비밀번호 없이)
awake install --sudoers-only     # sudoers 만
```

sudoers 쓰기는 **한 번의 상승된 셸 안에서** 끝난다: ① 0700 임시 디렉토리에서 규칙을 만들어 설치 «전» `visudo -c -f` 로 문법을 확인하고, ② `sudo` 가 읽지 않는 이름(`.awake-staging`)으로 스테이징한 뒤 `mv -f` 로 원자적으로 배치하고, ③ 배치 후 **트리 전체** `visudo -c` 로 검증해 실패하면 **같은 셸 안에서 스스로 되돌린다**.

③이 핵심이다 — 단일 파일 `visudo -c -f` 는 «다른 파일에서 재정의된 별칭 충돌»을 못 잡는다. 그 상태로 설치하면 `sudo` 가 통째로 죽고, 되돌리는 데 필요한 `sudo` 조차 함께 사라진다. 그래서 이미 특권을 가진 그 셸 안에서 검증하고 롤백해야 한다. 호출하는 외부 명령은 전부 절대경로다(sudoers에 `secure_path`가 없으면 비수식 이름은 사용자 PATH로 해석된다).

> 다른 도구(예: Amphetamine)가 이미 `pmset` 용 sudoers 규칙을 깔아뒀다면 `install` 전에도 동작한다. 다만 그 도구를 지우면 권한도 함께 사라지므로, 독립적으로 쓰려면 `awake install --sudoers-only` 로 자체 규칙을 갖는 편이 좋다. `awake status` 의 「설치 상태」 줄이 셋 중 어디인지 알려준다 — `awake 전용` / `없음 — 다른 규칙에 편승 중` / `없음 · 권한 없음`.
>
> ⚠ awake 는 **어떤 외부 앱도 조회하지 않는다.** 「편승 중」은 sudoers 규칙을 보고 아는 것이지 그 앱을 식별한 것이 아니다.

### 제거

```bash
awake uninstall
```

**플래그를 먼저 내리고** 그 다음에 sudoers를 지운다. 순서가 반대면 NOPASSWD를 잃어 플래그를 못 내리고, 맥이 영구히 안 자는 상태로 고정된다. 해제에 실패하면 성공했다고 말하지 않고 수동 복구 명령을 안내하며, 소유권 기록을 남긴다.

## 사용법

```
awake status              현재 상태 · 리스 · 소유권 · 배터리 · 설치 상태
awake run <명령...>       명령이 도는 동안만 깨어있음 (끝나면 자동 해제) ★권장
awake on [기간]           수동으로 켠다. 기본 4h, 형식: 90s 30m 2h forever
    -r, --reason <사유>   status에 표시될 사유
awake off                 수동 리스를 해제한다 (남의 설정은 건드리지 않음)
awake who                 누가 언제부터 켰는지 추적 (근거와 한계를 함께 표시)
awake audit <enable|disable|status>
                          pmset 에 한정된 sudo 감사 로그
awake force-off           소유권을 무시하고 강제 해제 (탈출구)
awake install             sudoers + 워치독 설치
awake uninstall           설치한 것 전부 제거
```

## 기존 도구들 사이에서 이것의 위치

**새로운 발상이 아니고, 발명한 줄 알았던 두 가지도 발명이 아니었습니다.** macOS 수면 방지 도구 48종을 조사한 결과(보고서는 비공개 개발 기록에 있습니다) 둘 다 반증됐습니다.

| 한때 여기서 한 주장 | 실제 |
|---|---|
| "프로세스 수명 결속 CLI 는 없다" | **최소 6종이 이미 한다.** 전부 이것보다 앞섬 — `vigil run <cmd>`(2026-05) · `agent-awake --lid -- <cmd>` · `afk-run` · `lidkeep --` · `dopamine on --until-exit` · `pmset-session` |
| "전역 플래그에 소유권을 두는 도구는 없다" | **`vigil` 이 하고, 더 정교하다.** 문서 원문 *"vigil never lowers a sleep-prevention flag it didn't originally raise"* — 같은 규칙. 게다가 `awake` 는 무조건 `0` 으로 내리는데 `vigil` 은 이전 값을 스냅샷해 **그 값으로** 복원한다 |

이 도구들은 제품 이름이 아니라 GitHub **코드 검색**(`disablesleep SleepDisabled refcount`)으로 찾았습니다 — 이런 동작은 랜딩 페이지에 안 적히고 소스 주석에만 있습니다.

정직한 표현: 2026년 상반기에 여러 사람이 같은 문제(AI 에이전트를 밤새 돌리고 싶다)에 부딪혀 같은 레버와 비슷한 설계에 도달했습니다. `awake` 는 그중 하나이고, 최초가 아닙니다.

### 그래도 실제로 다른 점

48종 어디에도 없는 것 둘입니다.

**`awake who` — 신뢰도 라벨이 붙은 주체 추적.** *아는 것과 모르는 것을 구분해서* 보고합니다: 언제 켜졌는지(하한값이며 왜 하한인지까지), awake 소유인지, 이 맥에서 플래그를 켤 수 있는 주체 전부. 그리고 **과거에 누가 켰는지는 복원 불가능**하다고 명시합니다 — macOS 가 기본적으로 `sudo` 를 기록하지 않기 때문입니다(`log show`·`/var/log/system.log`·`pmset -g log` 로 확인).

**`awake audit`** — 원하면 `pmset` 에만 한정된 sudo 로그를 설치합니다. `Defaults!<Cmnd_Alias>` 를 써서 다른 sudo 명령은 기록하지 않습니다.

### 더 나쁜 점

- **성숙도.** 커밋 20개, 사용자 1명, GUI 없음, 검증 기종 1대(M4 Pro/macOS 15). KeepingYouAwake 는 별 약 6,900개에 12년, Amphetamine 은 App Store 무료.
- **이름 충돌.** `tanabee/awake`(2026-05, ⭐9)가 이미 있고 비슷한 일을 합니다. 공개 전 개명이 필요할 가능성이 큽니다.
- Intel 맥·다중 사용자 미검증.

당장 믿을 만한 게 필요하면 [Amphetamine](https://apps.apple.com/app/amphetamine/id937984704) 이나 [`vigil`](https://github.com/thangaram611/vigil) 을 쓰세요. 이걸 쓸 이유는 «주체 추적 보고»가 필요하거나, 바이너리 대신 «한 자리에서 감사 가능한 셸 파일»을 원할 때입니다.

### 자동 해제 — 겹겹의 안전망

| 겹 | 언제 | 무엇이 막히나 |
|---|---|---|
| `run`의 trap | 명령 종료·Ctrl-C·TERM·HUP | 평범한 종료, 터미널 닫기 |
| 리스 만료 | `on`의 기간 경과, `run`의 상한(기본 48h) | 켜두고 잊음 |
| 프로세스 지문 | `kill -0` + **프로세스 시작 시각 대조** | SIGKILL 후 **PID 재사용** |
| 손상 리스 fail-closed | 판정 근거가 없는 리스는 죽은 것으로 | 0바이트·잘린 리스 파일 |
| 워치독 (60초) | 죽은·만료 리스 회수 | 크래시·SIGKILL |
| 워치독 `RunAtLoad` | 로그인 시 | 커널 패닉·강제 종료 후 재부팅 |

> 초기 버전은 이걸 "4겹"이라 불렀으나 적대적 리뷰에서 **PID 재사용과 0바이트 리스 앞에서는 4겹이 전부 무력화된다**는 것이 재현됐다(`force-off` 외 복구 경로 없음). 위 표의 3·4번째 겹이 그 대응이며, `tests/regressions.sh`의 R3·R2가 회귀 테스트다.

여기에 **배터리 가드**가 더해진다 — 방전 중이고 배터리가 15% 미만이면 워치독이 리스를 전부 버리고 강제 해제한 뒤 알림을 띄운다. 플래그가 awake 소유가 아니면 끄지 않고 **알림만** 보낸다(남의 설정을 덮어쓰지 않는다). `AWAKE_MIN_BATTERY`로 조정한다.

## 이동 중 사용 시 주의

- **과열.** 닫힌 가방 안에서 로컬 LLM 같은 무거운 워크로드는 위험하다. Claude Code처럼 네트워크 대기가 대부분인 작업은 발열이 미미하다.
- **전원 착탈.** Apple Silicon은 세션 중 전원 어댑터를 꽂거나 빼면 즉시 sleep에 빠질 수 있다. `SleepDisabled`가 이걸 막아주지만 일부 기종에서는 실패 보고가 있다.
- **디스플레이.** 뚜껑을 닫으면 내장 디스플레이는 어차피 꺼진다. awake는 display sleep을 따로 막지 않는다 (배터리에 유리).

## 환경변수

| 변수 | 기본값 | 용도 |
|---|---|---|
| `AWAKE_STATE_DIR` | `~/.local/state/awake` | 리스·마커·로그 위치 |
| `AWAKE_DEFAULT_DURATION` | `4h` | `awake on`의 기본 기간 |
| `AWAKE_MIN_BATTERY` | `15` | 배터리 가드 임계값(%) |
| `AWAKE_PMSET` | `/usr/bin/pmset` | 테스트에서 가짜 pmset 주입용 |
| `AWAKE_SUDO` | `/usr/bin/sudo` | 빈 문자열이면 sudo 없이 실행 |

## 테스트

```bash
tests/run-all.sh        # 전체 489케이스
tests/test.sh           # 31   기본 동작
tests/regressions.sh    # 99   적대적 리뷰 발견에 대한 회귀
tests/coverage.sh       # 143  뮤테이션 감사 생존자를 겨냥한 커버리지
tests/pty.sh            # 23   진짜 터미널 동작 (파이프로는 재현 불가한 계열)
tests/sudo.sh           # 28   특권 경로 (가짜 sudo 로 거부·취소·실패 주입)
tests/gate4r.sh         # 14   4차 리뷰 발견의 오라클 — 수리 «전»에 먼저 쓴 것
tests/gate5r.sh         # 20   5차 리뷰 발견의 오라클 (sudoers 경로 봉인·롤백)
tests/pty-stable.sh     # 7    pty 하네스가 «경주»가 아니라 awake 종료를 재는지
tests/gate5t.sh         # 12   알림 전건을 «외부에서 관측 가능한 효과»로 단언
tests/gate5c.sh         # 14   프로세스 트리 정리·exec 의미·락 타임아웃
tests/gate6.sh          # 25   옳은 일을 한 «뒤» 사용자에게 무엇을 말하는가
tests/gate6b.sh         # 15   적대 게이트가 찾은 남은 불변식 위반
tests/gate7.sh          # 32   크래시·동시성: 디스크 가득·시계 역행·잘린 리스
tests/gate7b.sh         # 18   시계 역행 중의 상호배제·읽기 실패 시 소유권 유지
tests/gate7c.sh         # 8    검증 층 «자신»의 거짓 초록
tests/mutation.sh       #      되돌린 보호 34종을 다시 심어 «여전히 잡히는지» 확인
tests/harness.sh        #      하네스가 실제 시스템에 닿지 못함을 증명
tests/docs.sh           #      이 문서의 숫자를 스위트 실측과 대조
```

`tests/mutation.sh` 가 있는 이유: **오라클은 «조용히» 공허해진다.** 6차에서 어떤 커밋이
`ensure_dirs` 에 쓰기검사를 넣었는데(그 자체는 옳은 수정), 그 바람에 앞 라운드 오라클 두 개가
도달 불가가 됐다 — 둘 다 «상태 디렉토리를 못 쓰게 만들어» 결함을 주입하던 것이라, 이제
측정하려던 코드보다 «먼저» 죽는다. 5차의 락 타임아웃 수정을 그대로 되돌려도 전 스위트가
초록이었다. `arm`/`land` 기록은 «새» 오라클이 통과함을 증명할 뿐, «옛» 오라클이 여전히 무는지는
증명하지 않는다. 그래서 이제 각 보호가 «자기를 죽여야 하는 뮤턴트»를 `tests/mutants.json` 에
선언하고, 스위트가 매 실행마다 34종을 다시 심는다. 살아남는 뮤턴트가 있으면 그 오라클은 이미
공허한 것이고 그 순간 빨간불이 켜진다. **「측정 실패」는 통과가 아니라 실패로 센다** — 앵커가
안 잡히면 조용히 건너뛰지 않고 보고한다.

`tests/docs.sh` 가 있는 이유: **이 숫자들이 실제로 낡았다.** 문서가 304케이스·
커버리지 127·pty 19 를 주장하는 동안 스위트는 338·143·23 을 냈고, 영문 README 는
같은 문서 안에서 「23건 실패」와 「53건 실패」로 자기모순이었다. 이제 `run-all.sh`
가 각 스위트의 실측값을 기록하고, `docs.sh` 가 문서와 다르면 실패한다.

가짜 `pmset`·가짜 `launchctl`을 주입하므로 **실제 시스템 전원 설정이나 LaunchAgent를 전혀 건드리지 않는다.** `tests/fixtures/`에는 이 맥의 **실제 `pmset` 출력**을 캡처한 골든 픽스처가 있어, 파서가 자기가 만든 가짜만 상대하지 않도록 한다.

### 통과 개수는 근거가 아니다

이 프로젝트의 초판은 31케이스가 전부 통과했지만, 이후 적대적 리뷰가 찾은 **BLOCKING 6건을 하나도 잡지 못했다.** 독립 감사에서 고의 결함 54개를 심었더니 **29개(54%)가 통과했다** (뮤테이션 킬률 46%).

그래서 이 스위트의 값어치는 **뮤테이션 대조**로 측정한다:

```bash
# 결함이 있던 커밋에 회귀 스위트를 돌린다 → 53~54건이 실패해야 한다 (약 2분 30초)
# ⚠ 371398d 는 이 도구의 결함 있던 초기 빌드로, 비공개 개발 기록에만 있다.
#   이 저장소는 그 바이너리를 줄 수 없다.
AWAKE_BIN=/path/to/old-awake tests/regressions.sh

# 고의 결함을 심고 죽는지 본다
cp bin/awake /tmp/mut && sed -i '' 's|<key>RunAtLoad</key><true/>|<key>RunAtLoad</key><false/>|' /tmp/mut
AWAKE_BIN=/tmp/mut tests/coverage.sh    # 실패해야 정상
```

측정된 변별력:
- 회귀 스위트를 결함 커밋(`371398d`)에 돌리면 **53~54건 실패**
- ⚠ 이 값은 **결정적이지 않다.** 좁혀졌지만 해결되진 않았고, 지금까지 알아낸 것은 이렇다:
  - 뒤집히는 것은 **정확히 한 케이스** — `R21` 배터리 가드 알림. 나머지는 바이트 단위로 동일하다
  - 뒤집힐 때 구버전 워치독은 **로그를 한 줄도 남기지 않는다** — 배터리 가드에 도달조차 못 한다
  - 같은 시나리오를 **격리해서 돌리면 10/10 통과**한다. 스위트 «안»에서만 난다
  - 가설 다섯 개를 세워 **전부 기각**했다: CPU 부하 · 스위트 동시 실행 · `sudo` 봉인 ·
    실제 `osascript` 호출 · 구버전의 `pmset | grep | head` 파이프라인 SIGPIPE 경쟁(200회 중 0회)
  - 이건 «구버전»의 성질이다(현재 버전은 어느 쪽이든 99/99 통과) — 잣대의 흠이지 제품 결함이 아니다.
    실패 «집합»을 남기는 재측정 보조 스크립트는 비공개 개발 저장소에 있다.
    **유휴 상태에서 재라**
- ⚠ 예전 판의 이 명령은 **돌리면 안 되는 것이었다.** 원인은 하나다 — 안전을 «주입점»에
  기대고 있었는데, 주입점은 **대상 바이너리가 협조할 때만** 작동한다. `371398d` 는 지금의
  주입점 대부분보다 앞선 버전이다:
  - `AWAKE_AGENT_PLIST` 를 무시하고 `$HOME` 을 하드코딩 → 독자의 **실제
    `~/Library/LaunchAgents`** 에 `/tmp/old-awake` 를 가리키는 LaunchAgent 를 설치했다
    (이 맥에서 발견해 제거)
  - 더 나쁜 것: `uninstall` 이 `AWAKE_SUDO=""` 로 꺼지는 `$SUDO` 가 아니라 **리터럴 `sudo`**
    를 쓴다. 회귀 스위트는 `uninstall` 을 네 곳에서 부르므로, 이 명령은 독자의 실제 복구
    수단인 **`sudo rm -f /etc/sudoers.d/awake`** 삭제를 시도한다. 살아남은 이유는 `sudo` 가
    비밀번호를 요구했기 때문이지 무언가가 막아서가 아니다
  - 이제 둘 다 «주입» 이 아니라 «환경» 층위에서 막는다: 모든 스위트가 케이스마다 `HOME` 을
    격리하고 `PATH` 의 `sudo` 를 거부 스텁으로 가린다. `tests/harness.sh` 가 **일부러
    협조하지 않는 탐침 바이너리**를 겨눠 무엇에 닿았는지 재서 이를 증명한다.
    남는 한계도 거기 적혀 있다 — `/usr/bin/sudo` 를 절대경로로 부르는 바이너리는 못 막는다
- 독립 감사가 뮤턴트 118종(전건 적용 검증)을 심어 측정한 킬률 **57.6%** → 고위험 생존자를 겨냥해 C17~C26 추가
- **병렬 안전**: 하네스가 전역 `pgrep -f`로 옆 런의 자식을 오인해 2병렬 88%·8병렬 96% 실패했다(감사 실측). 실행별 고유 마커 + PID 지정 정리로 교체 → **4병렬 4/4 통과**. 그 전에는 `pkill -f`가 사용자의 무관한 프로세스까지 죽였다
- 감사에서 살아남았던 뮤턴트 11종(소유권 검사 제거, sudoers 전체 허용, `RunAtLoad` off, `StartInterval` 86400, 기본값 forever, 분 단위 오류, 디스패치 변경, plist 인자 변경, `%` 앵커 제거, 배터리 가드 소유권 제거, 모순 경고 제거)을 다시 심어 **전부 KILLED**

### 수리 절차 — 오라클을 «먼저» 쓴다

적대 리뷰를 **4라운드** 돌렸는데, **4라운드 연속으로 「직전 라운드의 내 수정」이 다음
라운드의 BLOCKING 을 만들었다.** 원인은 순서였다 — 고치고 «나서» 시험을 쓰면, 시험은
내가 방금 만든 (틀린) 모델대로 쓰이므로 통과가 보장돼 있다.

그래서 이제 수리는 `gate-repair` 절차를 따른다: 오라클을 **리뷰어의 재현 절차**에서
뽑아 먼저 쓰고, **수리 직전 커밋에 겨눠 실제로 FAIL 하는 것을 확인한 뒤에야** 손을 댄다.

4라운드 수리에 소급 적용했더니 **내가 쓴 오라클 3개가 결함 코드에서도 초록**이었다:

| 오라클 | 왜 헛돌았나 |
|---|---|
| 권한 오진 | `AWAKE_SUDO=""` 라 권한 검사가 「sudo 없이 직접 실행」 분기로 빠져 두 버전 모두 무조건 통과 |
| `pgrep` 경로 | PATH 를 비운다면서 `/usr/bin` 을 남겼는데 `pgrep` 이 거기 있다. 통째로 비우면 이번엔 `mkdir` 부터 못 찾고 죽어 관측 대상이 «생기지도» 않았다 |
| 고아 프로세스 | **시간을 안 쟀다.** 보호를 통째로 지운 뮤턴트도 작업의 `sleep 25` 가 저절로 끝날 때까지 24초 기다린 뒤 초록이 됐다 |

셋 다 수리 «후»에 썼다면 「검증 완료」로 보고됐을 것이다.

### 커버리지 공백 (정직 조항)

- `cmd_install`의 **실제** `launchctl` 등록은 테스트하지 않는다(가짜로 대체) — 진짜 LaunchAgent를 등록하게 되므로. 수동 검증으로 대체했다.
- ~~`flag_set`의 실제 `sudo` 분기는 테스트에서 `AWAKE_SUDO=""`로 우회된다~~ → **닫혔다.** `tests/fake-sudo` 가 거부·취소·명령실패·느린 `sudo -l`·허용목록 주입을 흉내내고, `tests/sudo.sh` 28케이스가 `on`/`off`/`install`/`uninstall`/워치독/`status` 의 특권 경로를 덮는다.
- 재부팅 후 `RunAtLoad` 동작은 원리상 스위트로 검증할 수 없다. plist의 `RunAtLoad`/`StartInterval` 값만 단언한다.
- 뚜껑을 닫은 실사용은 **약 2시간 1회**뿐이다(실제 워크로드, 정상 동작). 장시간·반복·다른 기종에서의 종단 검증은 없다.
- ~~`osascript`(알림)에는 테스트 더블이 없다~~ → **닫혔다.** 모든 스위트가 `tests/fake-osascript` 를
  주입하고, `tests/gate5t.sh` 가 알림 5곳 전부를 «awake 자신이 쓴 로그»가 아니라 «실제로 건 호출»로
  단언한다. 이 구분은 말장난이 아니다 — 5곳 중 4곳을 무음화한 뮤턴트가 9개 스위트를 «전부 통과»했고
  (5R 실측), 그 전엔 `run_timeout` 이 사라지며 모든 알림이 무음 실패했는데 로그만 세던 테스트가
  초록이었다.

## 라이선스

MIT — [LICENSE](LICENSE) 참조.
