#!/usr/bin/env bash
# Teste l'etape "Publish release" de sync-upstream.yml avec un faux `gh` :
# rien n'est envoye a GitHub. Cas couverts :
#   - release presente : mise a jour sur place (tag, binaire, titre), jamais
#     de suppression ;
#   - release absente : creation ;
#   - erreur passagere de GitHub (HTTP 500) : l'appel est retente et reussit ;
#   - erreur qui dure : l'etape echoue, toujours sans rien supprimer ;
#   - la release annonce le commit du build (target_commitish, compare par
#     Bootcade), apres le binaire et sans l'ancien zip Windows.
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
if [ "$1 $2" = "release view" ] && [[ "$*" == *"--json assets"* ]]; then
  printf '%s\n' $ASSETS; exit 0
fi
# Comme GitHub : target_commitish ne change que par --target, pas avec le tag.
if [ "$1" = api ] && [[ "$*" == *"{tag_name"* ]]; then
  [ "${NO_DIGEST:-0}" = 1 ] || printf '{"target_commitish":"%s"}\n' "$(cat "$GH_TARGET")"; exit 0
fi
if [ "$1" = api ] && [[ "$*" == *published_at* ]]; then echo 2000-01-01T00:00:00Z; exit 0; fi
if [ "$1" = api ] && [[ "$*" == *target_commitish* ]]; then cat "$GH_TARGET"; exit 0; fi
if [ "$1 $2" = "release view" ]; then
  [ "$RELEASE_EXISTS" = 1 ]; exit
fi
n=$(cat "$GH_COUNT" 2>/dev/null || echo 0); echo $((n + 1)) > "$GH_COUNT"
if [ "$n" -lt "$GH_FAILS" ]; then echo "HTTP 500 (https://api.github.com/...)" >&2; exit 1; fi
while [ $# -gt 0 ]; do
  if [ "$1" = --target ] && [ "${IGNORE_TARGET:-0}" = 0 ]; then echo "$2" > "$GH_TARGET"; fi
  shift
done
exit 0
EOF
printf '#!/bin/sh\nexit 0\n' > "$WORK/bin/sleep"
chmod +x "$WORK/bin/gh" "$WORK/bin/sleep"
mkdir -p "$WORK/repo/.github/scripts"; cp "$ROOT/.github/scripts/publish-version-file.sh" "$WORK/repo/.github/scripts/"
(cd "$WORK/repo" && git init -q && echo "77a0bfa5d0123456789abcdef0123456789abcde" > .github/upstream-synced \
  && git add -A && git -c user.name=t -c user.email=t@t commit -qm t)

run() {   # run <release existe 0|1> <echecs avant succes>
  : > "$WORK/log"; rm -f "$WORK/count"; echo ancien-commit > "$WORK/target"
  (cd "$WORK/repo" && PATH="$WORK/bin:$PATH" GH_LOG="$WORK/log" GH_COUNT="$WORK/count" \
    GH_TARGET="$WORK/target" ASSETS="${ASSETS-linux-sdl2-x86_64.zip windows-sdl2-x86_64.zip linux-sdl2-x86_64.json windows-sdl2-x86_64.json}" \
    RELEASE_EXISTS="$1" GH_FAILS="$2" bash -e "$WORK/step.sh" > "$WORK/out" 2>&1)
}
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; cat "$WORK/log"; fails=$((fails + 1)); fi; }

run 1 0; rc=$?
check "release presente : succes" '[ $rc = 0 ]'
check "release presente : jamais supprimee" '! grep -q "release delete latest" "$WORK/log"'
check "release presente : tag deplace sur le build" 'grep -q "api -X PATCH repos/owner/fork/git/refs/tags/latest -f sha=$(git -C "$WORK/repo" rev-parse HEAD) -F force=true" "$WORK/log"'
check "release presente : binaire remplace" 'grep -q "release upload latest linux-sdl2-x86_64.zip -R owner/fork --clobber" "$WORK/log"'
check "release presente : titre avec le commit amont" 'grep -q "release edit latest -R owner/fork --title FBNeo-sdl (upstream 77a0bfa5d, " "$WORK/log"'
check "release presente : notes avec le lien du commit" 'grep -q "commit/77a0bfa5d0123456789abcdef0123456789abcde) inclus" "$WORK/log"'
HEAD_SHA="$(git -C "$WORK/repo" rev-parse HEAD)"
line() { grep -n -- "$1" "$WORK/log" | head -1 | cut -d: -f1; }
check "release presente : annonce le commit du build" '[ "$(cat "$WORK/target")" = "$HEAD_SHA" ]'
check "release presente : ancien zip Windows retire" 'grep -q "release delete-asset latest windows-sdl2-x86_64.zip -R owner/fork --yes" "$WORK/log"'
check "release presente : binaire, puis retrait Windows, puis annonce" '[ "$(line "release upload")" -lt "$(line "delete-asset latest windows-sdl2-x86_64.zip")" ] && [ "$(line "delete-asset latest windows-sdl2-x86_64.zip")" -lt "$(line "release edit")" ]'
check "release presente : date renouvelee (brouillon puis publiee), apres l'annonce" '[ "$(line "release edit latest -R owner/fork --title")" -lt "$(line "--draft=true")" ] && [ "$(line "--draft=true")" -lt "$(line "--draft=false --latest")" ]'
check "release presente : finit publiee" '[ "$(grep -- "--draft=" "$WORK/log" | tail -1)" = "gh release edit latest -R owner/fork --draft=false --latest" ]'
check "release presente : date figee signalee sans echec" 'grep -q "::warning::la date" "$WORK/out"'
check "fichiers de version retires avant le nouveau binaire" '[ "$(line "delete-asset latest linux-sdl2-x86_64.json")" -lt "$(line "release upload latest linux-sdl2-x86_64.zip")" ] && [ "$(line "delete-asset latest windows-sdl2-x86_64.json")" -lt "$(line "release upload latest linux-sdl2-x86_64.zip")" ]'
check "fichier de version Linux publie en dernier" 'tail -1 "$WORK/log" | grep -qx "gh release upload latest linux-sdl2-x86_64.json -R owner/fork --clobber"'
check "fichier de version : commit du build" 'grep -q "$HEAD_SHA" "$WORK/repo/linux-sdl2-x86_64.json"'
check "fichier de version Windows laisse au build Windows" '! grep -q "upload.*windows" "$WORK/log"'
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

ASSETS="linux-sdl2-x86_64.zip" run 1 0; rc=$?
check "zip Windows deja absent : succes, rien a retirer" '[ $rc = 0 ] && ! grep -q "delete-asset" "$WORK/log"'
NO_DIGEST=1; export NO_DIGEST; run 1 0; rc=$?; unset NO_DIGEST
check "fichier de version impossible : signale, publication reussie" '[ $rc = 0 ] && grep -q "::warning::fichier de version" "$WORK/out" && ! grep -q "upload latest linux-sdl2-x86_64.json" "$WORK/log"'
export IGNORE_TARGET=1; run 1 0; rc=$?
check "commit non annonce : l'etape echoue" '[ $rc != 0 ]'

[ "$fails" = 0 ] && echo "tout passe" || echo "$fails echec(s)"
exit "$fails"
