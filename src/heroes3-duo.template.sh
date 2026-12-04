#!/bin/bash
#
# heroes3-duo.sh - make Heroes of Might & Magic III HD (iPad, v1.2.0) run full screen on iPhone Duo.
#
# macOS only. Uses nothing but tools that ship with macOS: no Python, no Homebrew, no Xcode
# needed for patching. (The automatic install afterwards does need Xcode.)
#
# You bring your own DECRYPTED .ipa of the game. This script contains no game files,
# decrypts nothing and downloads nothing.
#
# Run:
#   bash heroes3-duo.sh                       pick the .ipa in a file dialog
#   bash heroes3-duo.sh --ipa game.ipa        skip the file dialog
#   bash heroes3-duo.sh --ipa game.ipa --install xcode|none
#
# What it does to a COPY of the app (your original file is never modified):
#   1. checks it is the right game, has 64-bit code and is not encrypted
#   2. keeps only the 64-bit code and marks it as built for iOS 27.1
#      (the Duo gives the full inner screen only to such apps)
#   3. adds DuoShim.dylib, a small helper that supplies the modern app structure, points the
#      game at the right display and rescales the picture on fold / unfold
#   4. edits Info.plist (iPhone support, launch screen, scene setup)
#   5. writes "Heroes III HD - Duo (unsigned).ipa" next to the original
# Then, if Xcode is set up and the iPhone is connected, it offers to sign and install it.
#
# This file is generated from src/heroes3-duo.template.sh by src/make-script.sh, which
# embeds the two prebuilt helper files (source: src/DuoShim.m, src/LaunchScreen.storyboard).

set -u

TITLE="Heroes III HD for iPhone Duo"
EXPECTED_BUNDLE_ID="com.ubisoft.mightandmagic.heroesiii"
SHIM_NAME="DuoShim.dylib"
SHIM_LOAD_PATH="@executable_path/DuoShim.dylib"
OUT_NAME="Heroes III HD - Duo (unsigned).ipa"
SDK_HEX="00011b00"            # iOS 27.1.0 as a little-endian 32-bit value (0x001B0100)
WORK=""

# Prebuilt helper files (gzipped tar, base64). Rebuild with src/build-assets.sh + src/make-script.sh.
assets_b64() {
cat <<'ASSETS_EOF'
__ASSETS_BASE64__
ASSETS_EOF
}

say()  { printf '%s\n' "$*"; }
step() { printf '\n%s\n' "$*"; }

cleanup() { [ -n "$WORK" ] && [ -d "$WORK" ] && rm -rf "$WORK"; }

die() {
  printf '\nCannot continue: %s\n' "$1" >&2
  if [ "${INTERACTIVE:-0}" = 1 ]; then
    osascript -e "display dialog \"$(printf '%s' "$1" | tr '\n"' ' \047')\" with title \"$TITLE\" buttons {\"OK\"} default button 1 with icon stop" >/dev/null 2>&1
  fi
  cleanup
  exit 1
}

# ---------------------------------------------------------------- reading the executable

# H holds the first 64 KB of the 64-bit executable as hex; these read numbers out of it.
le32() { local h=${H:$(( $1 * 2 )):8}; printf '%d' "$(( 16#${h:6:2}${h:4:2}${h:2:2}${h:0:2} ))"; }
hex_le32() { printf '%02x%02x%02x%02x' $(( $1 & 255 )) $(( $1 >> 8 & 255 )) $(( $1 >> 16 & 255 )) $(( $1 >> 24 & 255 )); }
be32_file() { printf '%d' "$(( 16#$(xxd -p -s "$2" -l 4 "$1") ))"; }
write_hex() { printf '%s' "$3" | xxd -r -p | dd of="$1" bs=1 seek="$2" conv=notrunc 2>/dev/null; }

# Writes the arm64 part of $1 to $2. Sets WAS_FAT.
extract_arm64() {
  local exe=$1 out=$2 magic n i pos cpu off size
  magic=$(xxd -p -l 4 "$exe")
  WAS_FAT=0
  case "$magic" in
    cafebabe)
      WAS_FAT=1
      n=$(be32_file "$exe" 4); pos=8; i=0
      while [ "$i" -lt "$n" ]; do
        cpu=$(xxd -p -s "$pos" -l 4 "$exe")
        if [ "$cpu" = "0100000c" ]; then
          off=$(be32_file "$exe" $(( pos + 8 ))); size=$(be32_file "$exe" $(( pos + 12 )))
          tail -c +$(( off + 1 )) "$exe" | head -c "$size" > "$out"
          return 0
        fi
        pos=$(( pos + 20 )); i=$(( i + 1 ))
      done
      die "This copy of the game has no 64-bit (arm64) code, only 32-bit. Modern iPhones cannot run 32-bit code, so it cannot be fixed. You need a copy of v1.2.0 that still contains the arm64 part." ;;
    cffaedfe)
      [ "$(xxd -p -s 4 -l 4 "$exe")" = "0c000001" ] || die "The game's executable is 64-bit but not for arm64 devices."
      cp "$exe" "$out" ;;
    *)
      die "This copy of the game is 32-bit only (or not a recognisable executable). Modern iPhones cannot run 32-bit code, so it cannot be fixed." ;;
  esac
}

# Walks the load commands of the thin arm64 file $1. Sets ENCRYPTED, SDK_POS, FIRST_SECTION, NCMDS, SIZEOFCMDS.
scan_macho() {
  local f=$1 pos i cmd size nsects j so
  H=$(xxd -p -l 65536 "$f" | tr -d '\n')
  NCMDS=$(le32 16); SIZEOFCMDS=$(le32 20)
  [ $(( 32 + SIZEOFCMDS )) -lt 65000 ] || die "The executable's header is larger than expected."
  ENCRYPTED=0; SDK_POS=""; FIRST_SECTION=$(stat -f %z "$f")
  pos=32; i=0
  while [ "$i" -lt "$NCMDS" ]; do
    cmd=$(le32 "$pos"); size=$(le32 $(( pos + 4 )))
    case "$cmd" in
      44) [ "$(le32 $(( pos + 16 )))" != 0 ] && ENCRYPTED=1 ;;          # LC_ENCRYPTION_INFO_64
      37) SDK_POS="$SDK_POS $(( pos + 12 ))" ;;                          # LC_VERSION_MIN_IPHONEOS
      50) SDK_POS="$SDK_POS $(( pos + 16 ))" ;;                          # LC_BUILD_VERSION
      25) nsects=$(le32 $(( pos + 64 ))); j=0                            # LC_SEGMENT_64
          while [ "$j" -lt "$nsects" ]; do
            so=$(le32 $(( pos + 72 + j * 80 + 48 )))
            [ "$so" -gt 0 ] && [ "$so" -lt "$FIRST_SECTION" ] && FIRST_SECTION=$so
            j=$(( j + 1 ))
          done ;;
    esac
    pos=$(( pos + size )); i=$(( i + 1 ))
  done
}

patch_macho() {
  local f=$1 p name_hex name_len pad size end zeros lc
  [ -n "$SDK_POS" ] || die "Could not find the build-version record in the game's executable."
  for p in $SDK_POS; do write_hex "$f" "$p" "$SDK_HEX"; done

  name_hex=$(printf '%s' "$SHIM_LOAD_PATH" | xxd -p | tr -d '\n')
  name_len=$(( (${#SHIM_LOAD_PATH} + 1 + 7) / 8 * 8 ))
  size=$(( 24 + name_len ))
  end=$(( 32 + SIZEOFCMDS ))
  [ $(( end + size )) -le "$FIRST_SECTION" ] || die "Not enough spare room in the executable's header to add the helper library."
  zeros=$(printf '%s' "${H:$(( end * 2 )):$(( size * 2 ))}" | tr -d '0')
  [ -z "$zeros" ] || die "The executable's header has no free space where the helper reference must go."
  pad=$(printf '%0*d' $(( (name_len - ${#SHIM_LOAD_PATH}) * 2 )) 0)
  # LC_LOAD_DYLIB: cmd, cmdsize, name offset 24, timestamp 2, current 1.0.0, compat 1.0.0, name
  lc="$(hex_le32 12)$(hex_le32 "$size")$(hex_le32 24)$(hex_le32 2)$(hex_le32 65536)$(hex_le32 65536)${name_hex}${pad}"
  write_hex "$f" "$end" "$lc"
  write_hex "$f" 16 "$(hex_le32 $(( NCMDS + 1 )))$(hex_le32 $(( SIZEOFCMDS + size )))"
}

# ---------------------------------------------------------------- Info.plist

patch_plist() {
  local p=$1 app=$2 i v icons n caps
  plutil -replace UIDeviceFamily -json '[1,2]' "$p" || die "Could not edit Info.plist."
  plutil -remove UIRequiresFullScreen "$p" >/dev/null 2>&1
  # Rebuild the list in one go ("plutil -replace list.N" inserts instead of replacing).
  caps=""; i=0
  while v=$(plutil -extract "UIRequiredDeviceCapabilities.$i" raw -o - "$p" 2>/dev/null); do
    [ "$v" = "armv7" ] && v=arm64
    caps="$caps\"$v\","
    i=$(( i + 1 ))
    [ "$i" -lt 64 ] || break
  done
  [ -n "$caps" ] && plutil -replace UIRequiredDeviceCapabilities -json "[${caps%,}]" "$p"
  plutil -replace UILaunchStoryboardName -string LaunchScreen "$p"
  plutil -replace UIApplicationSceneManifest -json '{"UIApplicationSupportsMultipleScenes":false,"UISceneConfigurations":{"UIWindowSceneSessionRoleApplication":[{"UISceneConfigurationName":"Default","UISceneDelegateClassName":"DuoSceneDelegate"}]}}' "$p"
  if ! plutil -extract CFBundleIcons xml1 -o - "$p" >/dev/null 2>&1; then
    icons=""
    for n in H3-Icon-76 H3-Icon-72 H3-Icon-Small-40 H3-Icon-Small; do
      if [ -f "$app/$n.png" ] || [ -f "$app/$n@2x.png" ]; then icons="$icons\"$n\","; fi
    done
    [ -n "$icons" ] && plutil -replace CFBundleIcons -json "{\"CFBundlePrimaryIcon\":{\"CFBundleIconFiles\":[${icons%,}]}}" "$p"
  fi
  plutil -lint "$p" >/dev/null || die "Info.plist is not valid after editing."
}

# ---------------------------------------------------------------- dialogs

choose_ipa() {
  osascript -e "POSIX path of (choose file with prompt \"Choose your decrypted Heroes III HD .ipa\" of type {\"ipa\", \"com.apple.itunes.ipa\", \"public.zip-archive\"})" 2>/dev/null
}

confirm() {   # confirm "question" "Yes label"  -> returns 0 on yes
  osascript -e "display dialog \"$1\" with title \"$TITLE\" buttons {\"Cancel\", \"$2\"} default button 2" >/dev/null 2>&1
}

# ---------------------------------------------------------------- patching

patch_ipa() {
  local ipa=$1 dir app plist bundle version exe name free need
  [ -f "$ipa" ] || die "File not found: $ipa"
  unzip -tq "$ipa" >/dev/null 2>&1 || unzip -l "$ipa" >/dev/null 2>&1 || die "That file is not an .ipa (an .ipa is a zip archive)."
  dir=$(cd "$(dirname "$ipa")" && pwd)
  OUT="$dir/$OUT_NAME"
  [ "$dir/$(basename "$ipa")" != "$OUT" ] || die "Rename your input file first; it has the name this script writes to."

  need=$(( $(stat -f %z "$ipa") / 1024 * 22 / 10 ))
  free=$(df -k "$dir" | awk 'NR==2 {print $4}')
  [ "$free" -gt "$need" ] || die "Not enough free disk space next to the .ipa (about $(( need / 1048576 + 1 )) GB needed while working)."

  WORK=$(mktemp -d "$dir/.heroes3duo.XXXXXX" 2>/dev/null) || WORK=$(mktemp -d "${TMPDIR:-/tmp}/heroes3duo.XXXXXX") || die "Could not create a working folder."

  step "Checking $(basename "$ipa")"
  say "  Unpacking..."
  unzip -q "$ipa" 'Payload/*' -d "$WORK" 2>/dev/null
  app=$(find "$WORK/Payload" -maxdepth 1 -name '*.app' -type d 2>/dev/null | head -1)
  [ -n "$app" ] && [ -f "$app/Info.plist" ] || die "This file does not look like an iOS app (.ipa): no Payload/*.app/Info.plist inside."
  plist="$app/Info.plist"
  bundle=$(plutil -extract CFBundleIdentifier raw -o - "$plist" 2>/dev/null)
  version=$(plutil -extract CFBundleShortVersionString raw -o - "$plist" 2>/dev/null)
  name=$(plutil -extract CFBundleExecutable raw -o - "$plist" 2>/dev/null)
  exe="$app/$name"
  [ -n "$name" ] && [ -f "$exe" ] || die "The app's main executable is missing from the .ipa."
  say "  App:        $(plutil -extract CFBundleDisplayName raw -o - "$plist" 2>/dev/null)  ($bundle)"
  say "  Version:    $version"

  [ ! -e "$app/$SHIM_NAME" ] || die "This .ipa has already been patched for the Duo. Use the original file instead."

  extract_arm64 "$exe" "$WORK/exe.arm64"
  scan_macho "$WORK/exe.arm64"
  if [ "$WAS_FAT" = 1 ]; then say "  64-bit:     yes (32-bit part will be removed)"; else say "  64-bit:     yes"; fi
  [ "$ENCRYPTED" = 0 ] || die "This .ipa is still encrypted (FairPlay), exactly as downloaded from the App Store. An encrypted app stops working as soon as it is modified, so it cannot be patched. This script needs a decrypted copy and does not decrypt anything itself."
  say "  Encrypted:  no"
  if head -c $(( 32 + SIZEOFCMDS )) "$WORK/exe.arm64" | grep -a -q 'libstdc++'; then
    die "This build depends on a system library (libstdc++) that iOS removed in 2018. It cannot start on a current iPhone. A later build of the game is needed."
  fi

  if [ "$bundle" != "$EXPECTED_BUNDLE_ID" ]; then
    say "  ! This is not the game this script was made for (expected $EXPECTED_BUNDLE_ID)."
    if [ "$ASSUME_YES" != 1 ]; then
      confirm "This is not Heroes III HD ($bundle). The patch is tailored to that game and is unlikely to work on other apps. Continue anyway?" "Continue" || die "Stopped: different app."
    fi
  elif [ "$version" != "1.2.0" ]; then
    say "  ! Only version 1.2.0 has been tested. Version $version may or may not work."
  fi

  step "Patching (your original file is not changed)"
  patch_macho "$WORK/exe.arm64"
  mv "$WORK/exe.arm64" "$exe" && chmod 755 "$exe"
  patch_plist "$plist" "$app"
  rm -rf "$app/_CodeSignature" "$app/SC_Info" "$app/embedded.mobileprovision"
  assets_b64 | base64 --decode | tar -xzf - -C "$app" || die "Could not unpack the helper files embedded in this script."
  [ -f "$app/$SHIM_NAME" ] && [ -d "$app/LaunchScreen.storyboardc" ] || die "The helper files embedded in this script are missing."
  chmod 755 "$app/$SHIM_NAME"
  find "$WORK/Payload" -name .DS_Store -delete

  say "  Writing the patched .ipa (this takes a minute)..."
  rm -f "$OUT"
  ( cd "$WORK" && zip -qry -1 "$OUT" Payload ) || die "Could not write the patched .ipa."
  say "  Created:    $OUT"
  APP="$app"; BUNDLE_ID="$bundle"
}

# ---------------------------------------------------------------- Xcode route

# Sets XC_OK and, if 1, XC_UDID XC_DEVNAME XC_IDENTITY XC_PROFILE XC_TEAM; otherwise XC_REASON.
detect_xcode() {
  local dev ids tmp i udid name devs="" f exp now appid j cert sha line
  XC_OK=0; XC_REASON=""
  dev=$(xcode-select -p 2>/dev/null) || { XC_REASON="Xcode is not installed"; return; }
  case "$dev" in
    *.app/*) ;;
    *) XC_REASON="full Xcode is not installed (only the Command Line Tools)"; return ;;
  esac
  xcrun --find devicectl >/dev/null 2>&1 || { XC_REASON="this Xcode is too old (no devicectl)"; return; }
  ids=$(security find-identity -v -p codesigning 2>/dev/null | awk '/Apple Development/ {print toupper($2)}')
  [ -n "$ids" ] || { XC_REASON="no Apple Development certificate (add your Apple ID in Xcode > Settings > Accounts)"; return; }

  tmp=$(mktemp -d "${TMPDIR:-/tmp}/heroes3duo-x.XXXXXX")
  xcrun devicectl list devices --json-output "$tmp/dev.json" >/dev/null 2>&1
  i=0
  while udid=$(plutil -extract "result.devices.$i.hardwareProperties.udid" raw -o - "$tmp/dev.json" 2>/dev/null); do
    if [ "$(plutil -extract "result.devices.$i.hardwareProperties.reality" raw -o - "$tmp/dev.json" 2>/dev/null)" = physical ] &&
       [ "$(plutil -extract "result.devices.$i.hardwareProperties.platform" raw -o - "$tmp/dev.json" 2>/dev/null)" = iOS ] &&
       { [ "$(plutil -extract "result.devices.$i.connectionProperties.tunnelState" raw -o - "$tmp/dev.json" 2>/dev/null)" = connected ] ||
         [ "$(plutil -extract "result.devices.$i.connectionProperties.pairingState" raw -o - "$tmp/dev.json" 2>/dev/null)" = paired ]; }; then
      name=$(plutil -extract "result.devices.$i.deviceProperties.name" raw -o - "$tmp/dev.json" 2>/dev/null)
      name=$(printf '%s' "$name" | tr -d '"\\|')
      devs="$devs$udid|${name:-iPhone}
"
    fi
    i=$(( i + 1 ))
  done
  [ -n "$devs" ] || { rm -rf "$tmp"; XC_REASON="no iPhone connected (plug it in, unlock it, and trust this Mac)"; return; }

  now=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  for f in "$HOME/Library/Developer/Xcode/UserData/Provisioning Profiles"/*.mobileprovision \
           "$HOME/Library/MobileDevice/Provisioning Profiles"/*.mobileprovision; do
    [ -f "$f" ] || continue
    security cms -D -i "$f" > "$tmp/p.plist" 2>/dev/null || continue
    exp=$(plutil -extract ExpirationDate raw -o - "$tmp/p.plist" 2>/dev/null)
    [ -n "$exp" ] && [ "$exp" \< "$now" ] && continue
    appid=$(plutil -extract Entitlements.application-identifier raw -o - "$tmp/p.plist" 2>/dev/null)
    case "$appid" in *.\*) ;; *) continue ;; esac
    sha=""; j=0
    while cert=$(plutil -extract "DeveloperCertificates.$j" raw -o - "$tmp/p.plist" 2>/dev/null); do
      line=$(printf '%s' "$cert" | base64 --decode | openssl dgst -sha1 | awk '{print toupper($NF)}')
      if printf '%s\n' "$ids" | grep -q "^$line$"; then sha=$line; break; fi
      j=$(( j + 1 ))
    done
    [ -n "$sha" ] || continue
    while IFS='|' read -r udid name; do
      [ -n "$udid" ] || continue
      if [ "$(plutil -extract ProvisionsAllDevices raw -o - "$tmp/p.plist" 2>/dev/null)" = true ] ||
         plutil -extract ProvisionedDevices json -o - "$tmp/p.plist" 2>/dev/null | grep -q "\"$udid\""; then
        XC_OK=1; XC_UDID=$udid; XC_DEVNAME=$name; XC_IDENTITY=$sha; XC_PROFILE=$f
        XC_TEAM=$(plutil -extract TeamIdentifier.0 raw -o - "$tmp/p.plist" 2>/dev/null)
        rm -rf "$tmp"; return
      fi
    done <<EOF
$devs
EOF
  done
  rm -rf "$tmp"
  XC_REASON="no development profile on this Mac covers the connected iPhone (run any app on it from Xcode once to create one)"
}

install_xcode() {
  local ent="$WORK/entitlements.plist" out try
  step "Installing on \"$XC_DEVNAME\" with Xcode's tools"
  cp "$XC_PROFILE" "$APP/embedded.mobileprovision"
  security cms -D -i "$XC_PROFILE" > "$WORK/profile.plist" 2>/dev/null
  plutil -extract Entitlements xml1 -o "$ent" "$WORK/profile.plist" || die "Could not read the signing profile."
  plutil -replace application-identifier -string "$XC_TEAM.$BUNDLE_ID" "$ent"
  say "  Signing with your development certificate..."
  out=$(codesign -f -s "$XC_IDENTITY" "$APP/$SHIM_NAME" 2>&1) || die "Signing failed: $out"
  out=$(codesign -f -s "$XC_IDENTITY" --entitlements "$ent" --generate-entitlement-der "$APP" 2>&1) || die "Signing failed: $out"
  say "  Copying to the iPhone (about 1.8 GB, this takes a minute)..."
  out=$(xcrun devicectl device install app --device "$XC_UDID" "$APP" 2>&1) || die "Install failed: $(printf '%s' "$out" | tail -5)"
  say "  Installed."
  try=0
  while [ "$try" -lt 3 ]; do      # the phone can need a moment right after an install
    sleep 3
    if xcrun devicectl device process launch --device "$XC_UDID" --terminate-existing "$BUNDLE_ID" >/dev/null 2>&1; then
      say "  Launched. Look at your iPhone."; return
    fi
    try=$(( try + 1 ))
  done
  say "  Could not launch it automatically (is the phone unlocked?). Open it from the Home Screen."
}

# ---------------------------------------------------------------- after patching

show_file() {
  step "The patched file is ready"
  say "  $OUT"
  say "  It is NOT signed, so it cannot be installed as it is. To install it automatically, set up"
  say "  Xcode as the README describes and run this script again. Other signing tools that accept"
  say "  an .ipa may work too, but are untested."
  [ "$INTERACTIVE" = 1 ] && open -R "$OUT"
}

choose_install() {
  local forced=$1
  if [ "$forced" = none ]; then show_file; return; fi
  step "Checking whether it can be installed from this Mac"
  detect_xcode
  if [ "$XC_OK" != 1 ]; then
    [ "$forced" = xcode ] && die "Automatic install is not available: $XC_REASON."
    say "  Automatic install is not available: $XC_REASON."
    show_file; return
  fi
  say "  Xcode, a signing certificate and \"$XC_DEVNAME\" are ready."
  if [ "$forced" = xcode ] || confirm "The game is patched. Sign it and install it on $XC_DEVNAME now?" "Install"; then
    install_xcode
  else
    show_file
  fi
}

# ---------------------------------------------------------------- main

main() {
  local ipa="" install=""
  ASSUME_YES=0; INTERACTIVE=1
  while [ $# -gt 0 ]; do
    case "$1" in
      --ipa) ipa=${2:-}; shift 2 ;;
      --install) install=${2:-}; shift 2 ;;
      --yes) ASSUME_YES=1; shift ;;
      -h|--help) sed -n '2,25p' "$0" 2>/dev/null | sed 's/^# \{0,1\}//'; exit 0 ;;
      *) [ -z "$ipa" ] && ipa=$1; shift ;;
    esac
  done
  case "$install" in ""|xcode|none) ;; *) die "Unknown --install value: $install (use xcode or none)." ;; esac
  [ -n "$install" ] && [ -n "$ipa" ] && INTERACTIVE=0
  [ "$(uname)" = Darwin ] || { INTERACTIVE=0; die "This script only runs on macOS."; }
  trap 'cleanup' EXIT
  trap 'printf "\nStopped.\n"; cleanup; exit 130' INT TERM

  say "$TITLE - patcher"
  say "You need your own decrypted .ipa of the game. Nothing is downloaded or decrypted."

  if [ -z "$ipa" ]; then
    ipa=$(choose_ipa)
    ipa=${ipa%$'\n'}
    [ -n "$ipa" ] || { say; say "No file chosen. Nothing was changed."; exit 0; }
  fi
  patch_ipa "$ipa"
  choose_install "$install"
  say
  say "Done."
}

main "$@"
