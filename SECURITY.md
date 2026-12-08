# Security Policy

`awake` installs a `sudoers` rule and a LaunchAgent. That makes its privileged
surface small but real, and worth reporting carefully.

## What the privileged surface actually is

| Thing | What it grants |
|---|---|
| `/etc/sudoers.d/awake` | `NOPASSWD` for **exactly two commands**: `/usr/bin/pmset -a disablesleep 0` and `… 1`. Scoped to **one user** (not `%admin`), `runas` root only. |
| `~/Library/LaunchAgents/com.awake-cli.watchdog.plist` | Runs `awake _watchdog` every 60s as **your user**, not root. |
| `/etc/sudoers.d/awake-audit` — opt-in, `awake audit enable` | Grants **nothing**. It is a `Defaults!` directive that logs `sudo pmset` invocations to a log path you pick, constrained to `/var/log` or your home directory. |

Everything else in the tool is unprivileged bash. The flag it manipulates,
`SleepDisabled`, is a single global kernel boolean that persists across reboots —
so a defect that leaves it **on** is a battery/thermal problem, and a defect that
lets someone else turn it **off** is a denial of the protection you asked for.

## Supported versions

Only the latest commit on `main` is supported. This is a single file with no
release branches; there is no backporting.

## Reporting a vulnerability

**Please do not open a public issue for a security problem.** Use GitHub's private
vulnerability reporting instead:

> **Security** tab → **Report a vulnerability**
> <https://github.com/K021/awake/security/advisories/new>

That goes to a private draft only the maintainer can see. No email address is
needed, and none is published here.

This is a one-person project with no service agreement. Expect a reply in days,
not hours. If a report is valid, the fix and the advisory are published together.

## In scope

- Broadening, bypassing or re-pointing the `sudoers` rule — anything that makes
  `/etc/sudoers.d/awake` grant more than those two exact commands, including via
  unqualified command lookup, symlink or path manipulation during `install`.
- Defeating the ownership rules: making `awake` disown a flag it set, adopt one it
  did not, or report the wrong actor in `awake who`.
- Stealing or corrupting the lock or a lease so that another user's or another
  process's protection is released, or so the flag is left on with no owner.
- Privilege escalation through the watchdog LaunchAgent, or through the opt-in
  audit rule — including steering its `logfile=` path past the `/var/log`-or-home
  constraint, or making that directive grant anything at all.
- Anything in the test harness that touches the **reader's real system** when they
  follow `README.md` — real `sudo`, real `pmset`, real `visudo`, real `launchctl`,
  their `~/Library/LaunchAgents`, or their `/etc/sudoers.d`.

## Out of scope

- Attacks that already assume root, or assume write access to `bin/awake` itself.
  Anyone who can edit the script can do anything the script can do.
- The flag staying on because you asked it to stay on (`awake on 8h` on battery is
  guarded, not forbidden).
- Any behaviour that `README.md` already states as a known limit. One in
  particular is documented and accepted rather than fixed: the audit that lists
  who *can* set the flag does not catch a binary that calls `/usr/bin/sudo` by
  absolute path.
- Social engineering, and anything requiring physical access to an unlocked Mac.

## If you are unsure

Report it privately anyway. An out-of-scope report costs a short reply; a
publicly disclosed `sudoers` bypass costs every user who installed this.

---

## 한국어 요약

`awake` 는 `/etc/sudoers.d/awake` 에 **정확히 두 명령**(`pmset -a disablesleep 0`/`1`)에
대한 `NOPASSWD` 규칙과, 사용자 권한으로 60초마다 도는 LaunchAgent 를 설치합니다.
선택 기능 `awake audit enable` 은 «아무 권한도 주지 않는» 로그 지시문 파일을 하나 더
만듭니다. 그 외는 전부 비특권 bash 입니다.

**보안 문제는 공개 이슈로 올리지 말아 주세요.** GitHub 비공개 신고를 써 주세요 —
저장소의 **Security** 탭 → **Report a vulnerability**
(<https://github.com/K021/awake/security/advisories/new>). 저만 보는 비공개 초안으로
들어가며, 이메일 주소는 필요하지도 공개되지도 않습니다. 1인 프로젝트라 응답은
시간 단위가 아니라 날 단위입니다.

범위 안: sudoers 규칙을 넓히거나 우회·재조준하는 것 · 소유권 판정을 속이는 것 ·
락·리스를 뺏거나 망가뜨려 남의 보호를 해제하거나 주인 없이 켜진 채 남기는 것 ·
워치독, 또는 선택 기능인 감사 규칙을 통한 권한 상승(`logfile=` 경로를
«/var/log 또는 홈» 제약 밖으로 돌리는 것, 그 지시문이 무언가를 «허용»하게 만드는 것 포함) · README 지시대로 테스트를 돌렸을 때
독자의 «실제» 시스템을 건드리는 경로.

범위 밖: 이미 root 를 가졌거나 `bin/awake` 자체를 고칠 수 있다고 전제한 공격 ·
사용자가 켜 두라고 한 대로 켜져 있는 것 · README 가 이미 한계로 밝힌 것(특히
«`/usr/bin/sudo` 를 절대 경로로 부르는 바이너리는 감사에 안 잡힌다» 는 기록된
한계입니다) · 사회공학 · 잠금 해제된 맥에 물리적으로 접근해야 하는 것.
