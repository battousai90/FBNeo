#!/usr/bin/env bash
# Compile fbneo (Linux SDL2) par ccache : seuls les fichiers modifies depuis le
# dernier build sont recompiles. Utilise par sync-upstream.yml et
# build-check.yml, qui partagent le meme cache. Sans ccache : build complet.
set -euo pipefail
# Une mise a jour de gcc ou de binutils rend l'ancien cache inutilisable.
CCACHE_COMPILERCHECK="string:$({ gcc --version; as --version; } | sha256sum | cut -c1-32)"
export CCACHE_COMPILERCHECK
cc=gcc
if ccache --zero-stats; then cc="ccache gcc"; else echo "::warning::ccache indisponible, build complet"; fi
make -j"$(nproc)" sdl2 SKIPDEPEND=1 RELEASEBUILD=1 CC="$cc"
ccache --show-stats || true
