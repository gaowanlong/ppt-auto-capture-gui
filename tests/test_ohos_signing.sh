#!/usr/bin/env bash
# Contract test for the HarmonyOS signing pipeline.
#
# CI has no HarmonyOS SDK, so this cannot sign anything here. It asserts the
# invariants that matter instead: the scripts parse, the build hands off to
# signing, verification is mandatory, and private keys cannot be committed.
set -euo pipefail

PROJECT_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SIGN="$PROJECT_ROOT/scripts/sign-ohos.sh"
BUILD="$PROJECT_ROOT/scripts/build-ohos.sh"
DOC="$PROJECT_ROOT/docs/ohos-signing.md"
GITIGNORE="$PROJECT_ROOT/.gitignore"

fail() {
  printf 'ohos signing contract failed: %s\n' "$1" >&2
  exit 1
}

assert_contains() {
  local expected="$1" file="$2" label="$3"
  grep -F -- "$expected" "$file" >/dev/null || fail "$label is missing '$expected'"
}

assert_not_contains() {
  local unexpected="$1" file="$2" label="$3"
  if grep -F -- "$unexpected" "$file" >/dev/null; then
    fail "$label must not contain '$unexpected'"
  fi
}

[[ -f "$SIGN" ]] || fail "scripts/sign-ohos.sh is missing"
[[ -x "$SIGN" ]] || fail "scripts/sign-ohos.sh must be executable"
[[ -f "$BUILD" ]] || fail "scripts/build-ohos.sh is missing"
[[ -f "$DOC" ]] || fail "docs/ohos-signing.md is missing"
[[ -f "$GITIGNORE" ]] || fail ".gitignore is missing"

bash -n "$SIGN" || fail "scripts/sign-ohos.sh does not parse"
bash -n "$BUILD" || fail "scripts/build-ohos.sh does not parse"

# Signing must produce a package and then prove it: a package that only looks
# signed is worse than none, because users try to install it.
assert_contains "sign-app" "$SIGN" "sign-ohos.sh"
assert_contains "verify-app" "$SIGN" "sign-ohos.sh"
assert_contains "Signature verification failed" "$SIGN" "sign-ohos.sh"
assert_contains "-profileFile" "$SIGN" "sign-ohos.sh"
assert_contains "-compatibleVersion" "$SIGN" "sign-ohos.sh"

# The build has to invoke signing, but a missing certificate is normal for a
# fresh checkout, so it must degrade instead of failing.
assert_contains "scripts/sign-ohos.sh" "$BUILD" "build-ohos.sh"

# Private keys and provisioning profiles must never be committable.
assert_contains "*.p12" "$GITIGNORE" ".gitignore"
assert_contains "*.p7b" "$GITIGNORE" ".gitignore"
assert_contains "/ohos/signing/*" "$GITIGNORE" ".gitignore"
assert_contains "!/ohos/signing/README.md" "$GITIGNORE" ".gitignore"

# A keystore can hold CA certificates and several keys; only a private-key
# entry can sign, so the probe must filter on the entry type.
assert_contains "Entry type: PrivateKeyEntry" "$SIGN" "sign-ohos.sh"

# keytool output is localised, which would break alias parsing on a Chinese
# machine. The probe must force English.
assert_contains "user.language=en" "$SIGN" "sign-ohos.sh"

# The documentation must keep the two facts users get wrong: a debug profile is
# bound to device UDIDs, and CI cannot sign without the SDK.
assert_contains "debug-info.device-ids" "$DOC" "docs/ohos-signing.md"
assert_contains "not publicly redistributable" "$DOC" "docs/ohos-signing.md"

printf 'ohos signing contract tests passed\n'
