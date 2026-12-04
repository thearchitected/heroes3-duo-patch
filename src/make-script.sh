#!/bin/bash
# Generates ../heroes3-duo.sh: the template with the prebuilt helper files embedded.
set -e
cd "$(dirname "$0")"
[ -f ../assets/DuoShim.dylib ] && [ -d ../assets/LaunchScreen.storyboardc ] || { echo "Run build-assets.sh first."; exit 1; }
B64=$(mktemp)
COPYFILE_DISABLE=1 tar --no-xattrs -czf - -C ../assets DuoShim.dylib LaunchScreen.storyboardc | base64 -b 76 > "$B64"
awk -v f="$B64" '$0=="__ASSETS_BASE64__" { while ((getline line < f) > 0) print line; next } { print }' \
  heroes3-duo.template.sh > ../heroes3-duo.sh
rm -f "$B64"
chmod +x ../heroes3-duo.sh
bash -n ../heroes3-duo.sh
echo "Wrote heroes3-duo.sh ($(wc -c < ../heroes3-duo.sh | tr -d ' ') bytes)"
