#!/usr/bin/env bash
# Joint a la release "latest" un fichier de version par systeme :
#   linux-sdl2-x86_64.zip -> linux-sdl2-x86_64.json
#
#   REPO=owner/fork .github/scripts/publish-version-file.sh <zip de la release>
#
# L'API de GitHub n'accepte que 60 requetes par heure et par adresse IP : au
# dela, Bootcade ne peut plus savoir quelle est la derniere version. Ce fichier
# se telecharge comme n'importe quel autre, sans cette limite. Il reprend tels
# quels les champs de l'API que Bootcade lit, sous les memes noms.
#
# A lancer une fois la release a jour (zip, commit annonce, date). L'ancien
# fichier doit avoir ete retire AVANT de remplacer le zip : absent, Bootcade
# interroge l'API ; perime, il annoncerait la version d'avant.
set -euo pipefail
zip="$1"; out="${zip%.zip}.json"
for i in 1 2 3 4 5; do
  # L'empreinte peut manquer un instant juste apres l'envoi du zip.
  if gh api "repos/$REPO/releases/tags/latest" --jq "
       {tag_name, target_commitish, name, published_at,
        assets: [.assets[] | select(.name == \"$zip\") | {name, browser_download_url, size, digest}]}
       | select((.assets | length) == 1 and .assets[0].digest != null)" > "$out" \
     && [ -s "$out" ] && gh release upload latest "$out" -R "$REPO" --clobber; then
    cat "$out"; exit 0
  fi
  echo "echec ($i/5), nouvel essai"; sleep $((i * 5))
done
exit 1
