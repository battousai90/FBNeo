#!/usr/bin/env bash
# Teste l'etape "Publish release" de sync-upstream.yml avec un faux `gh` :
# rien n'est envoye a GitHub. Cas couverts :
#   - release presente : mise a jour sur place (tag, binaire, titre), jamais
#     de suppression ;
#   - release absente : creation ;
#   - erreur passagere de GitHub (HTTP 500) : l'appel est retente et reussit ;
#   - erreur qui dure : l'etape echoue, toujours sans rien supprimer.
#
#   .github/scripts/test-publish-release.sh     -> 0 si tout passe
set -u
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
fails=0

python3 - "$ROOT/.github/workflows/sync-upstream.yml" > "$WORK/step.sh" <<'EOF'
import sys, yaml
wf = yaml.safe_load(open(sys.argv[1]))
step = next(s for s in wf["jobs"]["sync"]["steps"] if s.get("name") == "Publish release")
print(step["run"].replace("${{ github.repository }}", "owner/fork"))
EOF

mkdir -p "$WORK/bin" "$WORK/repo/.github"
cat > "$WORK/bin/gh" <<'EOF'
#!/usr/bin/env bash
echo "gh $*" >> "$GH_LOG"
if [ "$1 $2" = "release view" ]; then
  [ "$RELEASE_EXISTS" = 1 ]; exit
fi
n=$(cat "$GH_COUNT" 2>/dev/null || echo 0); echo $((n + 1)) > "$GH_COUNT"
if [ "$n" -lt "$GH_FAILS" ]; then echo "HTTP 500 (https://api.github.com/...)" >&2; exit 1; fi
exit 0
EOF
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/sleep"
chmod +x "$WORK/bin/gh" "$WORK/bin/sleep"
(cd "$WORK/repo" && git init -q && echo "77a0bfa5d0123456789abcdef0123456789abcde" > .github/upstream-synced \
  && git add -A && git -c user.name=t -c user.email=t@t commit -qm t)

run() {   # run <release existe 0|1> <echecs avant succes>
  : > "$WORK/log"; rm -f "$WORK/count"
  (cd "$WORK/repo" && PATH="$WORK/bin:$PATH" GH_LOG="$WORK/log" GH_COUNT="$WORK/count" \
    RELEASE_EXISTS="$1" GH_FAILS="$2" bash -e "$WORK/step.sh" > "$WORK/out" 2>&1)
}
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; cat "$WORK/log"; fails=$((fails + 1)); fi; }

run 1 0; rc=$?
check "release presente : succes" '[ $rc = 0 ]'
check "release presente : jamais supprimee" '! grep -q "release delete" "$WORK/log"'
check "release presente : tag deplace sur le build" 'grep -q "api -X PATCH repos/owner/fork/git/refs/tags/latest -f sha=$(git -C "$WORK/repo" rev-parse HEAD) -F force=true" "$WORK/log"'
check "release presente : binaire remplace" 'grep -q "release upload latest linux-sdl2-x86_64.zip -R owner/fork --clobber" "$WORK/log"'
check "release presente : titre avec le commit amont" 'grep -q "release edit latest -R owner/fork --title FBNeo-sdl (upstream 77a0bfa5d, " "$WORK/log"'
check "release presente : notes avec le lien du commit" 'grep -q "commit/77a0bfa5d0123456789abcdef0123456789abcde) inclus" "$WORK/log"'
check "release presente : pas de creation" '! grep -q "release create" "$WORK/log"'

run 0 0; rc=$?
check "release absente : creee" '[ $rc = 0 ] && grep -q "release create latest -R owner/fork --title FBNeo-sdl" "$WORK/log"'
check "release absente : avec le binaire, sur le build" 'grep -q -- "--latest --target $(git -C "$WORK/repo" rev-parse HEAD) linux-sdl2-x86_64.zip" "$WORK/log"'

run 0 2; rc=$?
check "HTTP 500 passager a la creation : retente, succes" '[ $rc = 0 ] && [ "$(grep -c "release create" "$WORK/log")" = 3 ]'
run 1 1; rc=$?
check "HTTP 500 passager sur le tag : retente, succes" '[ $rc = 0 ] && [ "$(grep -c "refs/tags/latest" "$WORK/log")" = 2 ]'

run 1 99; rc=$?
check "erreur qui dure : l'etape echoue" '[ $rc != 0 ]'
check "erreur qui dure : 5 essais puis abandon" '[ "$(grep -c "refs/tags/latest" "$WORK/log")" = 5 ]'
check "erreur qui dure : rien de supprime" '! grep -q "delete" "$WORK/log"'

[ "$fails" = 0 ] && echo "tout passe" || echo "$fails echec(s)"
exit "$fails"
