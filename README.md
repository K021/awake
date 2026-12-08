# awake

Keep a MacBook running **with the lid closed** — from the command line, without an external display.

> 한국어 문서: [README.ko.md](README.ko.md)

```bash
awake run python train.py    # awake only while the job runs, released when it exits
awake on 2h                  # manual, time-boxed
awake status                 # is it on? who turned it on? when does it end?
awake off                    # release
```

---

## Why `caffeinate` cannot do this

`caffeinate` creates power assertions (`PreventUserIdleSystemSleep` and friends). Those block **idle** sleep.

**Closing the lid is a different code path.** macOS treats it as an explicit sleep request, and no assertion vetoes it. `caffeinate -dimsu` — every flag on — still sleeps the moment you close the lid. Apple's clamshell mode is not an escape either: it requires an external display.

The only lever that survives a lid-close event is a kernel flag:

```bash
sudo pmset -a disablesleep 1
```

This sets `SleepDisabled`, which `IOPMrootDomain` honors as a veto on sleep — including the lid switch.

If you use Amphetamine, this is also exactly what its "Closed-Display Mode / Power Protect" does. You can verify it yourself:

```bash
cat /etc/sudoers.d/amphetamine_PowerProtect
# Cmnd_Alias PMSET_AMPHETAMINE= /usr/bin/pmset -a disablesleep 1, /usr/bin/pmset -a disablesleep 0
# %admin ALL=(ALL) NOPASSWD: PMSET_AMPHETAMINE
```

## So why a tool, if it's one line?

Because turning it **on** is one line. Guaranteeing it turns **off** is a state management problem, and three measured facts make it harder than it looks.

**1. It survives reboot.** `SleepDisabled` is persisted to `/Library/Preferences/com.apple.PowerManagement.plist` under `SystemPowerSettings`. "I'll just reboot if I forget" does not hold. Set it once and forget, and your Mac never sleeps again — across reboots.

**2. One global boolean, several actors.** Manual `sudo pmset`, Amphetamine, and any script all write the same flag. Run `disablesleep 0` without checking who wants it on, and you **silently destroy someone else's intent**. This project started from exactly that incident — an investigation script clobbered a setting the user had turned on by hand five minutes earlier.

**3. Closed-lid means unattended.** A drained battery in a bag loses your work. A heavy workload in a closed bag is a thermal problem.

`awake` addresses these with a **lease model**, an **ownership rule**, and a **battery guard**.

---

## Where this sits among existing tools

**This is not a new idea, and the two things it looked like it invented, it did not.** A survey of 48 macOS wake tools (written up in the private development notes) found both:

| Claim once made here | Reality |
|---|---|
| "Process-lifetime binding from a CLI is unique" | **At least 6 tools already do it**, all predating this one — `vigil run <cmd>` (2026-05), `agent-awake --lid -- <cmd>`, `afk-run <cmd>`, `lidkeep -- <cmd>`, `dopamine on --until-exit`, `pmset-session` |
| "Nobody puts ownership/refcount on the global flag" | **`vigil` does, and better.** Its docs say *"vigil never lowers a sleep-prevention flag it didn't originally raise"* — the same rule. And where `awake` forces the flag to `0`, `vigil` snapshots the prior value and restores **that** |

Those tools were found by searching GitHub **code** (`disablesleep SleepDisabled refcount`), not product names — this kind of behavior never appears on a landing page, only in source comments.

So the honest framing: several people independently hit the same problem in the first half of 2026, driven by wanting AI coding agents to keep running overnight, and converged on the same lever and similar designs. `awake` is one of those, not the first.

### What is actually different here

Two things, neither found in the other 48:

**`awake who` — attribution with confidence labels.** It reports *what it knows and what it cannot know*, separately: when the flag went up (a lower bound, with the reason it's only a bound), whether `awake` owns it, and an enumeration of every actor on this Mac that could have set it. Critically it states outright that **who turned it on in the past is not recoverable**, because macOS does not log `sudo` by default (verified against `log show`, `/var/log/system.log`, and `pmset -g log`).

**`awake audit`** — optionally installs a *command-scoped* sudo log covering `pmset` only, so future manual invocations become attributable. Uses `Defaults!<Cmnd_Alias>` so no other sudo command is logged.

### What is worse here

- **Maturity.** 20 commits, one user, no GUI, one machine tested (M4 Pro / macOS 15). KeepingYouAwake has ~6,900 stars and 12 years. Amphetamine is free on the App Store.
- **Name collision.** `tanabee/awake` (2026-05, ⭐9) already exists and does a similar thing. A rename is likely needed before any public release.
- **Not Intel-tested, not multi-user tested.**

If you want something dependable today, use [Amphetamine](https://apps.apple.com/app/amphetamine/id937984704) or [`vigil`](https://github.com/thangaram611/vigil). Use this one if you specifically want the attribution reporting, or you want a single auditable shell file rather than a binary.

### Layered auto-release

Because reboot is not a safety net, the safety net is built:

| Layer | Triggers on | Covers |
|---|---|---|
| `run` traps | exit · `Ctrl-C` · `TERM` · `HUP` — in a terminal **and** in scripts | normal exits, closing the terminal |
| Lease expiry | `on` duration, `run` ceiling (48h default) | forgetting |
| Process fingerprint | `kill -0` + process start time | **PID reuse** after `SIGKILL` |
| Corrupt-lease fail-closed | lease with no usable fields | truncated / 0-byte lease files |
| Watchdog (60s) | dead and expired leases | crashes |
| `RunAtLoad` | login | kernel panic, forced shutdown |

Plus a **battery guard**: discharging below 15% releases the flag and notifies. If the flag is not owned by `awake`, it notifies **without** touching it.

---

## Install

```bash
git clone https://github.com/K021/awake ~/projects/awake
ln -s ~/projects/awake/bin/awake ~/.local/bin/awake    # anywhere on PATH
awake install
```

`awake install` does two things, and you can run them separately:

| Component | What | Password |
|---|---|---|
| `/etc/sudoers.d/awake` | NOPASSWD for **exactly two commands**: `pmset -a disablesleep 0` and `1`. Scoped to **your user** (not `%admin`) and `runas` **root only**. | required |
| `~/Library/LaunchAgents/com.awake-cli.watchdog.plist` | watchdog every 60s + `RunAtLoad` | not required |

```bash
awake install --watchdog-only    # no password needed
awake install --sudoers-only
awake install --sudoers-only --print-only   # show the rule, install nothing
```

The exact rule is printed before the password prompt — you approve what you can see. `--print-only` prints it and stops, if you would rather install it yourself with `sudo visudo -f /etc/sudoers.d/awake`.

**On the sudoers write.** It goes through one elevated shell that stages the file with a name `sudo` ignores, moves it into place atomically, then runs a **whole-tree `visudo -c`** and rolls itself back on failure. That last part matters: a single-file `visudo -c -f` does not catch an alias redefined in another file, and if you install a broken drop-in, `sudo` stops working entirely — including the `sudo` you would need to undo it. Validating inside the same already-elevated shell is what makes rollback possible.

### Uninstall

```bash
awake uninstall
```

Lowers the flag **first**, then removes the watchdog and sudoers. The order is not cosmetic: remove the sudoers rule first and you lose the privilege needed to lower the flag, leaving a Mac that can never sleep and no way to fix it. If lowering fails, `uninstall` **stops**, keeps both recovery paths, and exits non-zero.

---

## Usage

```
awake status              state · leases · ownership · battery (read-only)
awake run <cmd...>        awake only while the command runs      ← recommended
awake on [duration]       manual. default 4h; 90s / 30m / 2h / forever
    -r, --reason <text>
awake off                 release your manual leases
awake who                 who turned it on, since when, with confidence labels
awake audit <enable|disable|status>    pmset-scoped sudo audit log
awake force-off           ignore ownership and release (escape hatch)
awake install [--watchdog-only | --sudoers-only | --print-only]
awake uninstall
```

`awake on 0` is rejected — "0 minutes" must not silently become an infinite session. Use `forever` explicitly.

### Environment

| Variable | Default | Purpose |
|---|---|---|
| `AWAKE_STATE_DIR` | `~/.local/state/awake` | leases, marker, logs |
| `AWAKE_DEFAULT_DURATION` | `4h` | default for `awake on` |
| `AWAKE_MIN_BATTERY` | `15` | battery guard threshold (%) |
| `AWAKE_RUN_MAX_SECS` | `172800` | ceiling on `run` leases |

Others (`AWAKE_PMSET`, `AWAKE_SUDO`, `AWAKE_LAUNCHCTL`, …) exist for testing.

---

## Using it on the move

- **Heat.** A heavy local workload in a closed bag is a real thermal risk. Network-bound work (an agent waiting on API calls) is not.
- **Power adapter.** Some Apple Silicon Macs sleep immediately when the adapter is connected or disconnected mid-session. Amphetamine documents this as undetectable; `awake` cannot detect it either.
- **Display.** Closing the lid turns the internal display off anyway. `awake` deliberately does not block display sleep.

---

## Status and honest limits

This is a personal tool that was reviewed harder than most personal tools. It is **not** a polished product with a user base.

**Verified**

- 489 isolated test cases, all passing; 4-way parallel runs clean. A dedicated pty suite covers terminal behavior, which pipe-based tests **cannot** reproduce — a job-control regression that hung every interactive command went undetected by 18 pipe-based `run` tests. Fake `pmset` and `launchctl` are injected, so the suite never touches real power settings or LaunchAgents.
- Test *discriminating power* is measured, not assumed: replaying the regression suite against the defective commit fails 53-54 cases, and re-planting mutants the audit found surviving kills them.
- Four rounds of independent adversarial review (correctness / security / test-completeness / design-direction). Round 1: 6 blocking. Round 2: 6 blocking — **four of which were regressions introduced by round 1's fixes**. Round 3: 2 blocking plus a design-direction audit that found 2 more, again including a regression from round 2's fix. Round 4: 2 blocking, again including one. Everything found is fixed or documented.
- **That pattern — four consecutive rounds where the previous round's fix produced the next round's blocking defect — is why repairs now go through an oracle-first procedure.** The test is written from the reviewer's reproduction and must *fail* against the pre-fix commit before the fix counts. Applied retroactively to round 4's repairs, it found **three of my own oracles passing against the defective code**: one bypassed the permission check entirely, one left `pgrep` on `PATH` while claiming to remove it, and one never measured time, so deleting the protection outright still went green (the job simply outlived the test by expiring on its own after 24s). Written after the fix instead of before, all three would have been reported as verified.
- Defense-layer detection was measured, not assumed: an audit found that **5 of 7 newly added safety layers could be deleted entirely without any test failing**. Tests now exist for each; all four still-applicable mutants are killed.
- Lid closed, ~2 hours, real workload.

**Not verified**

- One machine only: M4 Pro, macOS 15 (Darwin 24.6). Intel and older macOS untested. Multi-user login out of scope.
- ~~The `sudo` path is structurally untested~~ → **closed.** `tests/fake-sudo` injects denial, cancellation, and command failure; `tests/sudo.sh` covers 28 cases across `on`/`off`/`install`/`uninstall`/watchdog/`status`.
- ~~No test double for `osascript` / notifications.~~ → **closed.** `tests/fake-osascript` is injected by every suite, and `tests/gate5t.sh` asserts each of the five notification sites by the call it actually makes rather than by a log line awake wrote about itself. That distinction is not academic: silencing four of the five used to pass every suite.
- Mutation kill rate was 57.6% at the last **full-corpus** measurement by an independent audit, and that corpus has not been re-run since. Targeted passes after it killed 24 of 24 planted mutants and 9 of 9 defense layers (up from 2 of 7), but a targeted pass measures a chosen sample, not the corpus. Remaining gaps are listed in the private development notes, which are not part of this repository.
- **A 100% kill rate on a chosen sample coexisted with 2 blocking and 3 major findings in round 4.** Mutation testing asks whether the tests defend the contract you wrote; it cannot tell you the contract is wrong.

If your tolerance for "my Mac must never fail to sleep" is low, use [Amphetamine](https://apps.apple.com/app/amphetamine/id937984704) — it is free, mature, and has a large user base. `awake` is for people who want this from a terminal, bound to a process, with the ownership guarantee.

## Tests

```bash
tests/run-all.sh        # all 489
tests/test.sh           # 31   core behavior
tests/regressions.sh    # 99   one per adversarial-review finding
tests/coverage.sh       # 143  targets mutation-audit survivors
tests/pty.sh            # 23   real-tty behavior (pipes cannot reproduce this class)
tests/sudo.sh           # 28   privileged paths, via a fake sudo
tests/gate4r.sh         # 14   oracles for round-4 findings, written before the fix
tests/gate5r.sh         # 20   oracles for round-5 findings (sudoers path sealing, rollback)
tests/pty-stable.sh     # 7    the pty harness measures awake's exit, not a race
tests/gate5t.sh         # 12   every notification is asserted by its external effect
tests/gate5c.sh         # 14   process-tree teardown, exec semantics, lock timeout
tests/gate6.sh          # 25   what the tool tells you after it does the right thing
tests/gate6b.sh         # 15   invariants the adversarial gate found still broken
tests/gate7.sh          # 32   crash & concurrency: ENOSPC, clock skew, torn leases
tests/gate7b.sh         # 18   mutual exclusion under clock rollback; ownership on read failure
tests/gate7c.sh         # 8    the verification layer's own false greens
tests/mutation.sh       #      re-plants 34 reverted protections; each must still be caught
tests/harness.sh        #      proves the harness cannot reach the real system
tests/docs.sh           #      the numbers on this page, checked against the suites
```

`tests/mutation.sh` exists because an oracle can go quietly vacuous. In round 6 a
commit added a writability check to `ensure_dirs` — a correct fix — and in doing so
made two earlier oracles unreachable: both injected their defect by making the state
directory unwritable, which now fails *before* the code they were measuring. Reverting
round 5's lock-timeout fix outright left the whole suite green. `arm`/`land` records
prove a *new* oracle passes; they say nothing about whether the *old* ones still bite.
So each protection now declares the mutant that must kill it (`tests/mutants.json`),
and the suite re-plants all 34 every run. A mutant that survives means that oracle is
already vacuous, and it turns red the moment that happens. "Not measurable" counts as
failure, not as a pass — an anchor that no longer resolves is reported, never skipped.

`tests/docs.sh` exists because these numbers went stale. This README claimed 304
cases, `coverage 127`, and `pty 19` while the suites actually produced 338, 143,
and 23 — and it contradicted itself on the comparison below (23 in one paragraph,
53 in the command). `run-all.sh` now records what each suite really produced and
`docs.sh` fails if this page disagrees.

Test count proves nothing on its own — this project is the evidence. The first version passed 31/31 while containing six blocking defects. Point the suite at a known-bad build and check that it *fails*:

```bash
# 371398d is an early, defective build of this tool. It lives only in the
# private development history, so this repository cannot hand it to you.
AWAKE_BIN=/path/to/old-awake tests/regressions.sh    # expect 53-54 failures (~2.5 min)
```

The count is a range because it is **not deterministic** — consecutive runs produce
53 or 54. This is narrowed but not solved, and the honest summary is:

- Exactly **one** case flips: the battery-guard notification in `R21`. Everything else
  is byte-identical across runs.
- When it flips, the old binary's watchdog leaves **no log line at all** — it never
  reaches the battery guard.
- In isolation the same scenario passes 10/10. It only flips inside the full suite.
- Five hypotheses were tested and **rejected**: CPU load, concurrent suite runs, the
  `sudo` seal, real `osascript` being called, and a `SIGPIPE` race in the old binary's
  `pmset | grep | head` pipeline (0 of 200 reproductions).

It concerns the *old* binary — the current one passes 99/99 either way — so it is a
yardstick artifact, not a product defect. The re-measurement helper that records the
full failure set lives in the private development repository. Measure on an otherwise
idle machine.

Older versions of this page were **not safe to run**, in two ways that share one
root cause: safety was resting on injection points, and an injection point only
works if the target binary cooperates. `371398d` predates most of them.

- It ignores `AWAKE_AGENT_PLIST` and hardcodes `$HOME`, so this command installed a
  LaunchAgent pointing at `/tmp/old-awake` into the reader's real `~/Library/LaunchAgents`.
  One was found on the author's machine and removed.
- Worse: its `uninstall` calls a **literal `sudo`**, not the `$SUDO` that `AWAKE_SUDO=""`
  is supposed to disable — and `tests/regressions.sh` invokes `uninstall` in four
  places. Pointing the harness at it attempts **`sudo rm -f /etc/sudoers.d/awake`**,
  the reader's real recovery rule. It survived only because `sudo` demanded a password,
  not because anything stopped it.

Both are now closed at the *environment* level rather than the injection level: every
suite sandboxes `HOME` per test case and shadows `sudo` on `PATH` with a stub that
refuses. `tests/harness.sh` proves it by pointing the harness at a deliberately
uncooperative probe binary and checking what it managed to reach. The residual limit
is stated there: a binary calling `/usr/bin/sudo` by absolute path would not be caught.

## Design notes

- Single file, zero dependencies, bash 3.2 (macOS stock). A tool that calls `sudo` should be auditable in one sitting.

## License

MIT — see [LICENSE](LICENSE).
