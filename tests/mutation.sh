#!/bin/bash
# 오라클의 «비공허» 상시 검증 — tests/mutants.json 의 각 뮤턴트를 심고,
# 그것을 죽여야 할 오라클이 «실제로 무는지» 확인한다.
#
# 왜 이게 스위트의 일부인가 (6R 게이트 실측)
# --------------------------------------------
# gate-repair 의 arm/land 기록은 「새 오라클이 통과함」만 증명하고
# 「옛 오라클이 여전히 무는가」는 증명하지 않는다. 6R 에서 착지한 커밋이
# 5R·3R 오라클 두 개를 조용히 공허하게 만들었고, 5R 수정을 그대로 되돌려도
# 전 스위트가 초록이었다 — 그 사이 누구도 알지 못했다.
#
# 이 스크립트가 그 구멍을 막는다. 보호를 되돌린 뮤턴트가 «죽지 않으면»
# 그 오라클은 이미 공허한 것이고, 그 순간 빨간불이 켜진다.
#
# ⚠ 이 저장소는 「깨진 뮤턴트를 생존으로 오판」한 사례가 세 번 있다. 그래서
#   매 뮤턴트마다 세 가지를 확인한다:
#     ① 앵커가 «정확히 1회» 나타난다 (0회·다회면 «측정 실패»로 보고. 통과 아님)
#     ② 치환 결과가 원본과 다르다
#     ③ bash -n 을 통과하고 최소 실행(-v)이 된다
#   셋 중 하나라도 어긋나면 「측정 실패」이지 「통과」가 아니다.
#
# 실행: tests/mutation.sh          (느리다 — 뮤턴트마다 오라클 한 벌을 돈다)
#       AWAKE_MUTANTS=3 로 앞의 N개만 돌릴 수 있다(개발 중 빠른 확인용).
set -uo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

exec python3 - "$ROOT" "${AWAKE_MUTANTS:-0}" <<'PY'
import json, os, subprocess, sys, tempfile, shutil

root, limit = sys.argv[1], int(sys.argv[2])
spec = json.load(open(os.path.join(root, "tests/mutants.json"), encoding="utf-8"))
src  = open(os.path.join(root, "bin/awake"), encoding="utf-8").read()
work = tempfile.mkdtemp()
G, R, E = "\033[32m", "\033[31m", "\033[0m"

muts = spec["mutants"]
if limit:
    muts = muts[:limit]

killed = survived = unmeasured = 0
for m in muts:
    name, old, new = m["name"], m["old"], m["new"]
    n = src.count(old)
    if n != 1:                                   # ① 앵커
        print(f"  \033[33m⚠\033[0m {name}\n     측정 실패: 앵커가 {n}회 (코드가 바뀌었으면 mutants.json 을 고쳐라)")
        unmeasured += 1
        continue
    mutated = src.replace(old, new)
    if mutated == src:                           # ② 실제로 달라졌나
        print(f"  \033[33m⚠\033[0m {name}\n     측정 실패: 치환 결과가 원본과 동일")
        unmeasured += 1
        continue
    path = os.path.join(work, "awake")
    open(path, "w", encoding="utf-8").write(mutated)
    os.chmod(path, 0o755)
    if subprocess.run(["bash", "-n", path], capture_output=True).returncode:   # ③ 살아 있나
        print(f"  \033[33m⚠\033[0m {name}\n     측정 실패: 뮤턴트의 문법이 깨졌다")
        unmeasured += 1
        continue
    smoke = subprocess.run([path, "-v"], capture_output=True, text=True,
                           env={**os.environ, "AWAKE_STATE_DIR": os.path.join(work, "st")})
    if smoke.returncode != 0:
        print(f"  \033[33m⚠\033[0m {name}\n     측정 실패: 뮤턴트가 -v 조차 못 돈다 (rc={smoke.returncode})")
        unmeasured += 1
        continue

    r = subprocess.run(["bash", os.path.join(root, "tests", m["suite"])],
                       env={**os.environ, "AWAKE_BIN": path},
                       capture_output=True, text=True, cwd=root)
    if f"FAILED {m['expect']}" in r.stdout:
        print(f"  {G}✓{E} {name}")
        killed += 1
    else:
        print(f"  {R}✗{E} {name}\n     {m['suite']} 가 «{m['expect']}» 로 물지 않았다 — 그 오라클은 이미 공허하다")
        survived += 1

shutil.rmtree(work, ignore_errors=True)
print("\n────────────────────────────")
print(f"뮤테이션 — 사살 {killed} · 생존 {survived} · 측정실패 {unmeasured}")
# ⚠ 「측정 실패」를 통과로 뭉개면 이 도구가 거짓말을 한다 — 실패로 센다.
sys.exit(0 if (survived == 0 and unmeasured == 0) else 1)
PY
