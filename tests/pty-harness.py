#!/usr/bin/env python3
"""awake run 을 «진짜 터미널(pty)» 아래에서 돌려 자식 상태를 관측한다.

왜 필요한가
-----------
이 저장소의 다른 테스트는 전부 파이프로 stdin 을 준다. 그런데 터미널 관련
결함은 파이프에서는 «원리적으로» 재현되지 않는다:

  잡 제어(`set -m`)를 켜면 자식이 자기 프로세스 그룹을 갖는데, bash 는
  백그라운드 잡에 터미널 전경권을 주지 않는다 → 자식이 배경 프로세스 그룹이
  되어 터미널을 읽는 순간 SIGTTIN 으로 T(stopped) 정지 → awake 는 wait 에서
  안 돌아오고 수면 차단 플래그가 켜진 채 «영구 고착»된다.

실측으로 `awake run cat`·`less`·`python3`·`ssh` 가 전부 이 상태였는데
파이프 기반 테스트 18개는 하나도 잡지 못했다. 그래서 이 하네스가 있다.

사용법:  pty-harness.py <awake 경로> <상태디렉토리> <플래그파일> <시나리오>
시나리오: cat | readtty | interrupt
출력:    KEY=VALUE 줄들 (셸에서 파싱)
"""
import os
import pty
import signal
import subprocess
import sys
import time


def children_of(pid):
    ps = subprocess.run(["ps", "-o", "pid,ppid,pgid,stat,comm"],
                        capture_output=True, text=True).stdout.splitlines()
    out = []
    for line in ps[1:]:
        f = line.split(None, 4)
        if len(f) >= 5 and f[1] == str(pid):
            out.append({"pid": f[0], "pgid": f[2], "stat": f[3], "comm": f[4]})
    return out


def main():
    awake, state_dir, flag_file, scenario = sys.argv[1:5]

    if scenario == "interactive":
        return interactive_ctrlc(awake, state_dir, flag_file)

    if scenario == "cat":
        argv, feed, wait_s = ["run", "cat"], b"MARKER-A\n", 1.2
    elif scenario == "readtty":
        argv = ["run", "bash", "-c", "read -r v </dev/tty; printf 'GOT=%s\\n' \"$v\""]
        feed, wait_s = b"MARKER-B\n", 1.2
    elif scenario in ("interrupt", "term", "hup"):
        argv, feed, wait_s = ["run", "/bin/sleep", "45"], None, 1.2
    else:
        print("BAD_SCENARIO=1")
        return 2

    open(flag_file, "w").write("0\n")
    env = dict(
        os.environ,
        FAKE_PMSET_STATE=flag_file,
        AWAKE_PMSET=os.path.join(os.path.dirname(os.path.abspath(__file__)), "fake-pmset"),
        AWAKE_SUDO="",
        AWAKE_AMPHETAMINE="0",
        AWAKE_STATE_DIR=state_dir,
    )

    pid, fd = pty.fork()
    if pid == 0:
        # ⚠ 비대화식 셸이 «백그라운드»로 띄운 프로세스는 SIGINT·SIGQUIT 을
        #   무시하도록 상속받는다(POSIX). 그게 여기까지 전파되면 awake 가
        #   INT 트랩을 «설치조차 못 해» Ctrl-C 테스트가 제품이 아니라 하네스를
        #   측정하게 된다(실측: 전경 실행 11/11, 백그라운드 8/11).
        #   실제 터미널의 전경 프로세스는 무시 상태가 아니므로 기본값으로 되돌린다.
        signal.signal(signal.SIGINT, signal.SIG_DFL)
        signal.signal(signal.SIGQUIT, signal.SIG_DFL)
        os.execve(awake, [awake] + argv, env)
        os._exit(127)

    time.sleep(wait_s)
    kids = children_of(pid)
    print("CHILD_COUNT=%d" % len(kids))
    stopped = any(k["stat"].startswith("T") for k in kids)
    print("CHILD_STOPPED=%s" % ("yes" if stopped else "no"))
    same_pgid = all(k["pgid"] == str(os.getpgid(pid)) for k in kids) if kids else False
    print("CHILD_SAME_PGID=%s" % ("yes" if same_pgid else "no"))
    print("FLAG_DURING=%s" % open(flag_file).read().strip())

    output = b""
    if feed is not None:
        os.write(fd, feed)
        time.sleep(1.0)
        try:
            os.set_blocking(fd, False)
            output = os.read(fd, 8192)
        except Exception:
            output = b""
        # 에코를 뺀 «처리 결과»가 있는지 — cat 이면 두 번, read 면 GOT=
        text = output.decode(errors="replace")
        marker = feed.decode().strip()
        print("ECHO_ONLY=%s" % ("yes" if text.count(marker) <= 1 and "GOT=" not in text else "no"))
        print("SAW_GOT=%s" % ("yes" if "GOT=" in text else "no"))

    rc = None
    if scenario in ("interrupt", "term", "hup"):
        # ⚠ 진짜 Ctrl-C 는 «전경 프로세스 그룹 전체»에 SIGINT 를 보낸다.
        #   os.kill(pid, SIGINT) 로는 awake 한 프로세스에만 가서, 전경 자식을
        #   기다리는 bash 가 트랩을 자식 종료까지 미루므로 «제품이 아니라
        #   하네스를» 측정하게 된다. pty 라인 디시플린에 ^C(0x03)를 써서
        #   커널이 그룹에 보내게 한다.
        t0 = time.time()
        if scenario == "interrupt":
            os.write(fd, b"\x03")   # 진짜 Ctrl-C — 커널이 전경 그룹에 보낸다
        elif scenario == "term":
            os.kill(pid, signal.SIGTERM)   # 외부에서 awake 에만 보내는 kill
        else:
            os.kill(pid, signal.SIGHUP)    # 터미널 닫힘 상당
        # ⚠ 대기 중 pty 마스터를 «드레인»해야 한다. 안 읽으면 버퍼가 차서
        #   자식의 write 가 막히고 종료가 지연된다 — 그러면 제품이 아니라
        #   하네스를 측정하게 된다(실측: STAT=?Es 로 8초 이상 정체).
        os.set_blocking(fd, False)
        for _ in range(60):
            try:
                os.read(fd, 8192)
            except Exception:
                pass
            w, st = os.waitpid(pid, os.WNOHANG)
            if w:
                rc = st
                break
            time.sleep(0.1)
        print("INT_EXITED=%s" % ("yes" if rc is not None else "no"))
        print("ELAPSED=%.1f" % (time.time() - t0))
        time.sleep(0.4)
        alive = [k for k in kids if _alive(k["pid"])]
        print("CHILD_ALIVE_AFTER_INT=%s" % ("yes" if alive else "no"))
        print("FLAG_AFTER=%s" % open(flag_file).read().strip())

    for k in kids:
        _kill(k["pid"])
    _kill(pid)
    return 0


def _alive(pid):
    try:
        os.kill(int(pid), 0)
        return True
    except Exception:
        return False


def _kill(pid):
    try:
        os.kill(int(pid), signal.SIGKILL)
    except Exception:
        pass



def interactive_ctrlc(awake, state_dir, flag_file):
    """실제 사용자 환경: «대화형 셸»이 세션 리더이고 awake 는 그 셸의 전경 잡.

    왜 이 형태여야 하나 — pty.fork() 로 awake 를 «직접» 띄우면 awake 가 세션
    리더가 된다. 그러면 awake 가 exit 할 때 커널이 전경 그룹에 SIGHUP 을 쏘고,
    자식은 «SIGINT 가 전달돼서»가 아니라 그 SIGHUP 으로 죽는다. 즉 시그널
    전달이 깨져 있어도 테스트가 초록이 된다(4R 리뷰 지적, 실측 확인).
    실제 터미널에서는 «셸»이 세션 리더라 그 SIGHUP 이 없다.
    """
    import os, pty, time, signal, subprocess
    job = os.path.join(state_dir + "-job.sh")
    os.makedirs(os.path.dirname(job) or ".", exist_ok=True)
    got = state_dir + "-gotint"
    pidf = state_dir + "-jobpid"
    with open(job, "w") as f:
        f.write("#!/bin/bash\n"
                "printf '%s' $$ > '" + pidf + "'\n"
                "trap 'printf GOTINT > \"" + got + "\"; exit 130' INT\n"
                "sleep 40\n")
    os.chmod(job, 0o755)
    open(flag_file, "w").write("0\n")
    env = dict(os.environ,
               FAKE_PMSET_STATE=flag_file,
               AWAKE_PMSET=os.path.join(os.path.dirname(os.path.abspath(__file__)), "fake-pmset"),
               AWAKE_SUDO="", AWAKE_STATE_DIR=state_dir, PS1="P$ ")
    pid, fd = pty.fork()
    if pid == 0:
        os.execve("/bin/bash", ["/bin/bash", "--norc", "--noprofile", "-i"], env)
        os._exit(127)
    time.sleep(0.8)
    os.write(fd, ("%s run %s\n" % (awake, job)).encode())
    time.sleep(2.0)
    print("FLAG_DURING=%s" % open(flag_file).read().strip())
    jobpid = ""
    try: jobpid = open(pidf).read().strip()
    except Exception: pass
    print("JOB_PID=%s" % (jobpid or "-"))
    os.write(fd, b"\x03")            # 진짜 Ctrl-C — 커널이 전경 그룹에 보낸다
    os.set_blocking(fd, False)
    for _ in range(60):
        try: os.read(fd, 8192)
        except Exception: pass
        time.sleep(0.1)
        if jobpid and not _alive(jobpid):
            break
    alive = bool(jobpid) and _alive(jobpid)
    print("JOB_ALIVE_AFTER_CTRLC=%s" % ("yes" if alive else "no"))
    print("JOB_GOT_INT=%s" % ("yes" if os.path.exists(got) else "no"))

    # ⚠ 여기서 곧바로 플래그를 읽으면 «제품이 아니라 경주»를 재게 된다.
    #   작업이 죽은 그 순간의 awake 는 아직 run_signal → run_cleanup(락 획득 →
    #   flag_set 0, pmset fork) 중이다. 계약은 「작업이 죽은 즉시」가 아니라
    #   「awake 가 나갈 때 플래그가 내려가 있다」이므로, awake 의 종료를 기다린다.
    #   (실측: 이 대기가 없으면 부하에 따라 4/6 이 빨간색이 됐고, run-all.sh 는
    #    set -e 라 그 뒤 스위트가 아예 안 돌아 「전부 초록」이 무작위로 거짓이 됐다.)
    #   상한을 두되, 초과를 «조용히 통과»시키지 않고 값으로 드러낸다.
    awake_gone = False
    for _ in range(150):             # 최대 15초
        try: os.read(fd, 8192)
        except Exception: pass
        if not children_of(pid):
            awake_gone = True
            break
        time.sleep(0.1)
    print("AWAKE_EXITED=%s" % ("yes" if awake_gone else "no"))
    print("FLAG_AFTER=%s" % open(flag_file).read().strip())
    if jobpid: _kill(jobpid)
    _kill(pid)
    for f in (job, got, pidf):
        try: os.remove(f)
        except Exception: pass
    return 0

if __name__ == "__main__":
    sys.exit(main())
