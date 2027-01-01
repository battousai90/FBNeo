#!/usr/bin/env bash
# Teste le cache de compilation des builds Windows et Linux (windows-sdl2.yml,
# sync-upstream.yml, build-check.yml).
#
#   .github/scripts/test-build-cache.sh
#       le workflow : rien de ce qui existait n'a disparu, le cache ne peut pas
#       faire echouer un build, un ccache absent donne un build normal.
#   .github/scripts/test-build-cache.sh <ancien commit> <nouveau commit>
#       en plus, sous Linux, long : compile l'ancien avec ccache, le nouveau par
#       dessus, puis le nouveau sans cache ; les objets doivent etre identiques.
#       CCACHE=<chemin> si ccache n'est pas dans le PATH, JOBS=<n> (4 par defaut).
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d -p "${TEST_TMP:-${TMPDIR:-/tmp}}")"
trap 'rm -rf "$WORK"' EXIT

python3 - "$ROOT/.github/workflows/windows-sdl2.yml" "$WORK" <<'EOF' || exit 1
import os, subprocess, sys, yaml
wf = yaml.safe_load(open(sys.argv[1])); work = sys.argv[2]
job = wf["jobs"]["build"]; steps = job["steps"]
fails = 0
def check(name, ok):
    global fails
    print("ok  " if ok else "FAIL", name); fails += not ok
at = lambda part: next((i for i, s in enumerate(steps) if part in s.get("name", s.get("uses", ""))), -1)
order = [at(x) for x in ("checkout", "setup-msys2", "Restore the compiler", "Build Windows",
                         "Package", "Smoke test", "upload-artifact", "Add the zip", "Add the version file", "Save the compiler")]
check("etapes toutes presentes et dans l'ordre", -1 not in order and order == sorted(order))
restore, save = steps[order[2]], steps[order[9]]
check("restaurer et enregistrer ne bloquent jamais", restore.get("continue-on-error") is True and save.get("continue-on-error") is True)
check("meme dossier et meme cle", all(restore["with"][k] == save["with"][k] for k in ("path", "key")))
check("le build reprend le cache le plus recent", restore["with"]["key"].startswith(restore["with"]["restore-keys"]))
check("le cache est bien le dossier de ccache", job["env"]["CCACHE_DIR"].endswith("\\" + restore["with"]["path"]))
check("le fichier de version ne bloque jamais", steps[order[8]].get("continue-on-error") is True and steps[order[8]]["if"] == "inputs.publish")
check("ccache installe", "mingw-w64-ucrt-x86_64-ccache" in steps[order[1]]["with"]["install"])
check("le cache ne part pas dans le zip", ".ccache" not in steps[order[4]]["run"])

# L'etape de build, jouee avec de faux outils.
bin_ = os.path.join(work, "bin"); os.mkdir(bin_)
def tool(name, body):
    p = os.path.join(bin_, name); open(p, "w").write("#!/bin/bash\n" + body + "\n"); os.chmod(p, 0o755)
def run(ccache_ok=True, make_rc=0, gcc="16.1.0"):
    log = os.path.join(work, "log"); open(log, "w").close()
    tool("pacman", f'echo "gcc {gcc}"')
    tool("ccache", "exit 0" if ccache_ok else "exit 127")
    tool("make", f'for a in "$@"; do echo "arg=$a"; done >> {log}; echo "check=$CCACHE_COMPILERCHECK" >> {log}; exit {make_rc}')
    r = subprocess.run(["bash", "-e", "-c", steps[order[3]]["run"]], env={**os.environ, "PATH": bin_ + ":" + os.environ["PATH"]},
                       capture_output=True, text=True)
    return r.returncode, open(log).read().splitlines()
rc, a = run()
check("build par ccache", rc == 0 and "arg=CC=ccache gcc" in a)
check("options de make d'avant conservees", all(f"arg={x}" in a for x in ("sdl2", "SKIPDEPEND=1", "RELEASEBUILD=1")) and any(x.startswith("arg=-j") for x in a))
rc, b = run(ccache_ok=False)
check("ccache en panne : build normal, reussi", rc == 0 and "arg=CC=gcc" in b)
check("erreur de compilation : l'etape echoue", run(make_rc=2)[0] != 0)
check("nouveau gcc : ancien cache ignore", run(gcc="16.2.0")[1][-1] != a[-1])

# Les deux builds Linux.
root = os.path.dirname(os.path.dirname(sys.argv[1]))
script = open(os.path.join(root, "scripts", "build-linux-sdl2.sh")).read()
keys = set()
for file, name in (("sync-upstream.yml", "sync"), ("build-check.yml", "build")):
    job = yaml.safe_load(open(os.path.join(root, "workflows", file)))["jobs"][name]; steps = job["steps"]
    want = ["checkout", "Install dependencies", "Restore the compiler", "Build Linux"]
    if name == "sync": want[1:1] = ["Merge upstream", "Push the sync"]; want += ["Publish release", "Generate the DAT"]
    order = [at(x) for x in want + ["Save the compiler"]]
    check(f"{file} : etapes dans l'ordre, cache enregistre en dernier", -1 not in order and order == sorted(order) and order[-1] == len(steps) - 1)
    a, b = steps[at("Restore the compiler")], steps[at("Save the compiler")]
    check(f"{file} : cache jamais bloquant, meme dossier et meme cle", a.get("continue-on-error") is b.get("continue-on-error") is True
          and all(a["with"][k] == b["with"][k] for k in ("path", "key")) and a["with"]["key"].startswith(a["with"]["restore-keys"])
          and job["env"]["CCACHE_DIR"].endswith("/" + a["with"]["path"]))
    check(f"{file} : ccache installe, script commun", "ccache" in steps[at("Install dependencies")]["run"] and "build-linux-sdl2.sh" in steps[at("Build Linux")]["run"])
    keys.add(a["with"]["restore-keys"])
check("Linux : un seul cache pour les deux, distinct de Windows", len(keys) == 1 and keys != {restore["with"]["restore-keys"]})
steps = [{"run": script}]; order = [0] * 4
def gcc(v): tool("gcc", f'echo "gcc {v}"')
gcc("13.3.0"); rc, a = run()
check("Linux : build par ccache, options d'avant", rc == 0 and all(f"arg={x}" in a for x in ("CC=ccache gcc", "sdl2", "SKIPDEPEND=1", "RELEASEBUILD=1")))
rc, b = run(ccache_ok=False)
check("Linux : ccache en panne, build normal", rc == 0 and "arg=CC=gcc" in b)
check("Linux : erreur de compilation, l'etape echoue", run(make_rc=2)[0] != 0)
gcc("13.4.0")
check("Linux : nouveau gcc, ancien cache ignore", run()[1][-1] != a[-1])
sys.exit(1 if fails else 0)
EOF

[ $# = 2 ] || { echo "workflow : tout passe"; exit 0; }
C="${CCACHE:-ccache}"; export CCACHE_DIR="$WORK/cache" CCACHE_MAXSIZE=600M
build() {   # build <nom> <commit> <CC>
  rm -rf "$WORK/src"; mkdir "$WORK/src"; git -C "$ROOT" archive "$2" | tar x -C "$WORK/src"
  "$C" -z > /dev/null; local t=$SECONDS
  (cd "$WORK/src" && nice -n 19 make -j"${JOBS:-4}" sdl2 SKIPDEPEND=1 RELEASEBUILD=1 CC="$3") > "$WORK/$1.log" 2>&1 \
    || { tail -20 "$WORK/$1.log"; echo "FAIL build $1"; exit 1; }
  echo "$1 : $((SECONDS - t)) s, $("$C" --print-stats | awk '/^(direct_cache_hit|preprocessed_cache_hit|cache_miss)\t/{printf "%s=%s ", $1, $2}')"
  (cd "$WORK/src" && sha256sum fbneo && find obj -name '*.o' -exec sha256sum {} + | sort -k2) > "$WORK/$1.sums"
}
build ancien "$1" "$C gcc"; build avec-cache "$2" "$C gcc"; build sans-cache "$2" gcc
cmp "$WORK/avec-cache.sums" "$WORK/sans-cache.sums" || { echo "FAIL le cache change le resultat"; exit 1; }
echo "ok   avec ou sans cache : $(wc -l < "$WORK/sans-cache.sums") fichiers identiques"
