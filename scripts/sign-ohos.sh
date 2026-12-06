#!/usr/bin/env bash
# Sign the HarmonyOS HAP so it can be installed on a HarmonyOS PC (2in1).
#
# Signing needs four pieces of material issued by a Huawei developer account:
#   - a keystore (.p12)      private key that signs the package
#   - app certificate (.cer) the certificate AGC issued for that key
#   - profile (.p7b)         the provisioning profile that binds
#                            bundleName + certificate (+ devices, for debug)
#   - the key alias and the keystore/key passwords
#
# DevEco Studio generates all of them for you: open the project, sign in with
# a Huawei account, then Project Structure > Signing Configs >
# "Automatically generate signature". They land in ~/.ohos/config and this
# script picks them up with no extra flags.
#
# Usage:
#   bash scripts/sign-ohos.sh                       # auto-detect material
#   bash scripts/sign-ohos.sh --install             # sign and hdc install
#   bash scripts/sign-ohos.sh --publish v2.16.0     # attach to a GitHub release
#   bash scripts/sign-ohos.sh --verify-only file.hap
#
# Overrides (all optional):
#   OHOS_SIGN_DIR    directory holding the material
#   OHOS_STORE_PWD   keystore password
#   OHOS_KEY_PWD     key password (defaults to OHOS_STORE_PWD)
#   OHOS_KEY_ALIAS   key alias inside the keystore
#   OHOS_SIGN_ALG    SHA256withECDSA (default) or SHA256withRSA
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OHOS_DIR="$ROOT/ohos"
DEFAULT_OUT_DIR="$OHOS_DIR/entry/build/default/outputs/default"

INPUT_HAP=""
OUT_HAP=""
SIGN_DIR="${OHOS_SIGN_DIR:-}"
PUBLISH_TAG=""
DO_INSTALL=0
VERIFY_ONLY=""

die() { printf 'error: %s\n' "$*" >&2; exit 1; }
note() { printf '==> %s\n' "$*"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --hap) INPUT_HAP="$2"; shift 2 ;;
    --out) OUT_HAP="$2"; shift 2 ;;
    --materials) SIGN_DIR="$2"; shift 2 ;;
    --publish) PUBLISH_TAG="$2"; shift 2 ;;
    --install) DO_INSTALL=1; shift ;;
    --verify-only) VERIFY_ONLY="$2"; shift 2 ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

# ---------------------------------------------------------------- toolchain --
detect_sdk() {
  [[ -n "${DEVECO_SDK_HOME:-}" ]] && { printf '%s' "$DEVECO_SDK_HOME"; return; }
  [[ -n "${OHOS_SDK:-}" ]] && { printf '%s' "$OHOS_SDK"; return; }
  local candidate
  for candidate in \
    "/Applications/DevEco-Studio.app/Contents/sdk" \
    "$HOME/Library/Huawei/Sdk" \
    "$HOME/ohos-sdk"; do
    [[ -d "$candidate" ]] && { printf '%s' "$candidate"; return; }
  done
}

detect_java() {
  if [[ -n "${JAVA_HOME:-}" && -x "$JAVA_HOME/bin/java" ]]; then
    printf '%s' "$JAVA_HOME/bin/java"
    return
  fi
  local bundled="/Applications/DevEco-Studio.app/Contents/jbr/Contents/Home/bin/java"
  [[ -x "$bundled" ]] && { printf '%s' "$bundled"; return; }
  command -v java 2>/dev/null || true
}

SDK_ROOT="$(detect_sdk)"
[[ -n "$SDK_ROOT" ]] || die "HarmonyOS SDK not found. Install DevEco Studio or set DEVECO_SDK_HOME."

SIGN_TOOL=""
for candidate in \
  "$SDK_ROOT/default/openharmony/toolchains/lib/hap-sign-tool.jar" \
  "$SDK_ROOT/darwin/toolchains/lib/hap-sign-tool.jar" \
  "$SDK_ROOT/linux/toolchains/lib/hap-sign-tool.jar"; do
  [[ -f "$candidate" ]] && { SIGN_TOOL="$candidate"; break; }
done
[[ -n "$SIGN_TOOL" ]] || die "hap-sign-tool.jar not found under $SDK_ROOT"

JAVA="$(detect_java)"
[[ -n "$JAVA" ]] || die "No Java runtime found. DevEco Studio bundles one in Contents/jbr."
KEYTOOL="$(dirname "$JAVA")/keytool"
[[ -x "$KEYTOOL" ]] || KEYTOOL="$(command -v keytool || true)"

run_signtool() { "$JAVA" -jar "$SIGN_TOOL" "$@"; }

# ------------------------------------------------------------ app metadata --
bundle_name() {
  sed -n 's/.*"bundleName"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' \
    "$OHOS_DIR/AppScope/app.json5" | head -1
}

# 5.0.2(14) -> 14; a bare number is used as-is.
compatible_version() {
  local raw version
  raw="$(grep -o '"compatibleSdkVersion"[^,]*' "$OHOS_DIR/build-profile.json5" | head -1)"
  version="$(printf '%s' "$raw" | sed -n 's/.*(\([0-9][0-9]*\)).*/\1/p')"
  [[ -n "$version" ]] || version="$(printf '%s' "$raw" | grep -o '[0-9][0-9]*' | head -1)"
  printf '%s' "${version:-14}"
}

# ---------------------------------------------------------------- materials --
search_dirs() {
  if [[ -n "$SIGN_DIR" ]]; then
    printf '%s\n' "$SIGN_DIR"
    return
  fi
  printf '%s\n' \
    "$OHOS_DIR/signing" \
    "$HOME/.ohos/config/openharmony" \
    "$HOME/.ohos/config"
}

# Prefer material whose filename mentions our bundleName: DevEco keeps one
# auto-generated set per project in the same directory. `head -1 || true`
# matters under pipefail, otherwise an empty probe aborts the whole script.
pick_file() {
  local pattern="$1" hint="${2:-}" dir found preferred
  while IFS= read -r dir; do
    [[ -d "$dir" ]] || continue
    found="$(find "$dir" -maxdepth 2 -type f -name "$pattern" 2>/dev/null |
      grep -v -i 'template\|unsigned' || true)"
    [[ -n "$found" ]] || continue
    if [[ -n "$hint" ]]; then
      preferred="$(printf '%s\n' "$found" | grep -F "$hint" | head -1 || true)"
      [[ -n "$preferred" ]] && { printf '%s\n' "$preferred"; return 0; }
    fi
    printf '%s\n' "$found" | head -1 || true
    return 0
  done < <(search_dirs)
  return 0
}

# Print "<alias>\t<key algorithm>" for every private-key entry in a keystore.
# keytool localises its output, so English is forced explicitly; a keystore can
# also hold CA certificates and several keys, and only PrivateKeyEntry rows can
# actually sign a package.
probe_keystore() {
  local keystore="$1" password="$2"
  [[ -x "$KEYTOOL" ]] || return 0
  "$KEYTOOL" -J-Duser.language=en -J-Duser.country=US -list -v \
    -keystore "$keystore" -storetype PKCS12 -storepass "$password" 2>/dev/null |
    awk '
      /^Alias name: / { alias = substr($0, 13); alg = ""; next }
      /Key Algorithm: / {
        if (alg == "") { line = $0; sub(/.*Key Algorithm: /, "", line); alg = line }
        next
      }
      /^Entry type: PrivateKeyEntry/ {
        if (alias != "") { print alias "\t" alg; alias = "" }
        next
      }
    ' || true
}

# DevEco's auto signature uses 123456 for both passwords; a manual keystore
# normally does not. Try the configured password first, then that default.
#
# Sets STORE_PWD, KEY_ENTRIES and KEY_ALIAS. It must not be called inside a
# command substitution: those run in a subshell and the values would be lost.
resolve_keystore() {
  local keystore="$1" entries candidate
  local candidates=()
  if [[ -n "${OHOS_STORE_PWD:-}" ]]; then
    candidates+=("$OHOS_STORE_PWD")
  fi
  # DevEco's auto signature uses 123456; an empty password is the last resort
  # for a hand-made keystore.
  candidates+=("123456" "")

  for candidate in "${candidates[@]}"; do
    entries="$(probe_keystore "$keystore" "$candidate")"
    if [[ -n "$entries" ]]; then
      STORE_PWD="$candidate"
      KEY_ENTRIES="$entries"
      KEY_ALIAS="$(printf '%s\n' "$entries" | head -1 | cut -f1)"
      return 0
    fi
  done
  return 0
}

detect_sign_alg() {
  if [[ -n "${OHOS_SIGN_ALG:-}" ]]; then
    printf '%s' "$OHOS_SIGN_ALG"
    return
  fi
  local alg
  alg="$(printf '%s\n' "${KEY_ENTRIES:-}" | head -1 | cut -f2)"
  case "$alg" in
    *RSA*) printf 'SHA256withRSA' ;;
    *)     printf 'SHA256withECDSA' ;;
  esac
}

verify_hap() {
  local hap="$1"
  local tmp
  tmp="$(mktemp -d)"
  note "Verifying $hap"
  if run_signtool verify-app -inFile "$hap" \
      -outCertChain "$tmp/cert.cer" -outProfile "$tmp/profile.p7b"; then
    if [[ -f "$tmp/profile.p7b" ]]; then
      note "Profile embedded in the package: $tmp/profile.p7b"
    fi
    note "Signing certificate chain: $tmp/cert.cer"
    echo "    Signature is valid."
  else
    rm -rf "$tmp"
    die "Signature verification failed for $hap"
  fi
  rm -rf "$tmp"
}

if [[ -n "$VERIFY_ONLY" ]]; then
  [[ -f "$VERIFY_ONLY" ]] || die "no such file: $VERIFY_ONLY"
  verify_hap "$VERIFY_ONLY"
  exit 0
fi

# ------------------------------------------------------------------ signing --
if [[ -z "$INPUT_HAP" ]]; then
  INPUT_HAP="$DEFAULT_OUT_DIR/entry-default-unsigned.hap"
  [[ -f "$INPUT_HAP" ]] || die "unsigned HAP not found. Run 'bash scripts/build-ohos.sh' first."
fi
[[ -f "$INPUT_HAP" ]] || die "no such file: $INPUT_HAP"

BUNDLE="$(bundle_name)"

KEYSTORE=""
APP_CERT=""
PROFILE=""
KEY_ALIAS=""
KEY_ENTRIES=""
STORE_PWD=""

KEYSTORE="$(pick_file '*.p12' "$BUNDLE")"
[[ -n "$KEYSTORE" ]] || die "No .p12 keystore found.
Generate one in DevEco Studio (Project Structure > Signing Configs >
Automatically generate signature) or drop your material into ohos/signing/.
See docs/ohos-signing.md for the full walkthrough."

APP_CERT="$(pick_file '*.cer' "$BUNDLE")"
[[ -n "$APP_CERT" ]] || die "No .cer certificate found next to $KEYSTORE"

PROFILE="$(pick_file '*.p7b' "$BUNDLE")"
[[ -n "$PROFILE" ]] || die "No .p7b profile found next to $KEYSTORE"

resolve_keystore "$KEYSTORE"
[[ -n "$KEY_ALIAS" ]] || die "Cannot read a private key from $KEYSTORE. Set OHOS_STORE_PWD to its password."
KEY_PWD="${OHOS_KEY_PWD:-$STORE_PWD}"
SIGN_ALG="$(detect_sign_alg)"
COMPATIBLE="$(compatible_version)"

if [[ -z "$OUT_HAP" ]]; then
  OUT_HAP="${INPUT_HAP%-unsigned.hap}-signed.hap"
fi
mkdir -p "$(dirname "$OUT_HAP")"

note "Bundle name     : $BUNDLE"
note "Keystore        : $KEYSTORE"
note "Key alias       : $KEY_ALIAS"
note "App certificate : $APP_CERT"
note "Profile         : $PROFILE"
note "Signature alg   : $SIGN_ALG"
note "Min API version : $COMPATIBLE"

run_signtool sign-app \
  -mode localSign \
  -keyAlias "$KEY_ALIAS" \
  -keyPwd "$KEY_PWD" \
  -appCertFile "$APP_CERT" \
  -profileFile "$PROFILE" \
  -inFile "$INPUT_HAP" \
  -signAlg "$SIGN_ALG" \
  -keystoreFile "$KEYSTORE" \
  -keystorePwd "$STORE_PWD" \
  -outFile "$OUT_HAP" \
  -compatibleVersion "$COMPATIBLE" \
  -signCode 1

[[ -f "$OUT_HAP" ]] || die "signing produced no output"
note "Signed HAP: $OUT_HAP ($(ls -lh "$OUT_HAP" | awk '{print $5}'))"

verify_hap "$OUT_HAP"

# ------------------------------------------------------------------- extras --
if [[ $DO_INSTALL -eq 1 ]]; then
  HDC=""
  for candidate in \
    "$SDK_ROOT/default/openharmony/toolchains/hdc" \
    "$SDK_ROOT/darwin/toolchains/hdc" \
    "$SDK_ROOT/linux/toolchains/hdc"; do
    [[ -x "$candidate" ]] && { HDC="$candidate"; break; }
  done
  [[ -n "$HDC" ]] || HDC="$(command -v hdc || true)"
  [[ -n "$HDC" ]] || die "hdc not found; install manually with 'hdc install <hap>'"

  if [[ -z "$("$HDC" list targets 2>/dev/null | tr -d '[:space:]')" ]]; then
    die "No device connected. Enable developer mode on the HarmonyOS PC and check 'hdc list targets'."
  fi
  note "Installing on the connected device"
  "$HDC" install -r "$OUT_HAP"
fi

if [[ -n "$PUBLISH_TAG" ]]; then
  command -v gh >/dev/null 2>&1 || die "gh CLI not found; cannot publish"
  note "Uploading to GitHub release $PUBLISH_TAG"
  gh release upload "$PUBLISH_TAG" "$OUT_HAP" --clobber
  echo "    https://github.com/gaowanlong/ppt-auto-capture-gui/releases/tag/$PUBLISH_TAG"
fi
