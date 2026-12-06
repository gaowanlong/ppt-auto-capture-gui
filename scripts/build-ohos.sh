#!/usr/bin/env bash
# Build the HarmonyOS PC (2in1) debug HAP.
#
# Requires:
#   - Rust with the aarch64-unknown-linux-ohos target
#   - DevEco Studio 6.x (SDK API 24 is what this project targets)
#
# The script auto-detects the SDK that ships inside DevEco Studio. Override it
# with DEVECO_SDK_HOME (SDK root, the directory that contains `default/`).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OHOS_DIR="$ROOT/ohos"
TARGET=aarch64-unknown-linux-ohos

detect_sdk() {
  if [[ -n "${DEVECO_SDK_HOME:-}" ]]; then
    echo "$DEVECO_SDK_HOME"
    return
  fi
  if [[ -n "${OHOS_SDK:-}" ]]; then
    echo "$OHOS_SDK"
    return
  fi
  local candidate
  for candidate in \
    "/Applications/DevEco-Studio.app/Contents/sdk" \
    "$HOME/Library/Huawei/Sdk" \
    "$HOME/ohos-sdk"; do
    if [[ -d "$candidate" ]]; then
      echo "$candidate"
      return
    fi
  done
}

SDK_ROOT="$(detect_sdk)"
if [[ -z "$SDK_ROOT" ]]; then
  echo "HarmonyOS SDK not found. Install DevEco Studio or set DEVECO_SDK_HOME." >&2
  exit 1
fi
export DEVECO_SDK_HOME="$SDK_ROOT"

# DevEco 6 keeps the SDK at <root>/default/openharmony/native; older layouts
# used <root>/<host>/native.
if [[ -d "$SDK_ROOT/default/openharmony/native" ]]; then
  NATIVE="$SDK_ROOT/default/openharmony/native"
elif [[ -d "$SDK_ROOT/darwin/native" ]]; then
  NATIVE="$SDK_ROOT/darwin/native"
elif [[ -d "$SDK_ROOT/linux/native" ]]; then
  NATIVE="$SDK_ROOT/linux/native"
else
  echo "Native NDK not found under $SDK_ROOT" >&2
  exit 1
fi

LINKER="$NATIVE/llvm/bin/aarch64-unknown-linux-ohos-clang"
SYSROOT="$NATIVE/sysroot"
if [[ ! -x "$LINKER" ]]; then
  echo "HarmonyOS NDK linker not found: $LINKER" >&2
  exit 1
fi

if ! rustup target list --installed | grep -qx "$TARGET"; then
  echo "Installing Rust target $TARGET" >&2
  rustup target add "$TARGET"
fi

export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_OHOS_LINKER="$LINKER"
export RUSTFLAGS="-C link-arg=--sysroot=$SYSROOT"

echo "==> Building the shared Rust core for $TARGET"
cargo build --manifest-path "$ROOT/ohos/rust_core/Cargo.toml" --target "$TARGET" --release

# A manually supplied .so is packaged from the module-level libs directory,
# not from src/main/libs.
LIB_DIR="$OHOS_DIR/entry/libs/arm64-v8a"
mkdir -p "$LIB_DIR"
cp "$ROOT/ohos/rust_core/target/$TARGET/release/libppt_capture_ohos_core.so" "$LIB_DIR/"
echo "==> NAPI module copied to $LIB_DIR"

HVIGOR=""
if command -v hvigorw >/dev/null 2>&1; then
  HVIGOR="$(command -v hvigorw)"
elif [[ -x "/Applications/DevEco-Studio.app/Contents/tools/hvigor/bin/hvigorw" ]]; then
  DEVECO_TOOLS="/Applications/DevEco-Studio.app/Contents"
  HVIGOR="$DEVECO_TOOLS/tools/hvigor/bin/hvigorw"
  # hvigor needs Node and a Java runtime; DevEco bundles both.
  export PATH="$DEVECO_TOOLS/tools/node/bin:$PATH"
  if [[ -x "$DEVECO_TOOLS/jbr/Contents/Home/bin/java" ]]; then
    export JAVA_HOME="$DEVECO_TOOLS/jbr/Contents/Home"
    export PATH="$JAVA_HOME/bin:$PATH"
  fi
fi

if [[ -n "$HVIGOR" ]]; then
  echo "==> Building debug HAP"
  (cd "$OHOS_DIR" && "$HVIGOR" assembleHap --mode module -p product=default -p buildMode=debug --no-daemon)
  HAP="$OHOS_DIR/entry/build/default/outputs/default/entry-default-unsigned.hap"
  if [[ -f "$HAP" ]]; then
    echo "==> Unsigned HAP: $HAP"
    # Sign when material exists; a missing certificate is a normal state for a
    # fresh checkout, so it must not fail the build.
    if bash "$ROOT/scripts/sign-ohos.sh" --hap "$HAP"; then
      :
    else
      echo "==> Left unsigned: no usable certificate yet."
      echo "    DevEco: Project Structure > Signing Configs > Automatically generate signature"
      echo "    Then:   bash scripts/sign-ohos.sh"
      echo "    Guide:  docs/ohos-signing.md"
    fi
  fi
else
  echo "hvigorw not found. Open $OHOS_DIR in DevEco Studio and run 'Build > Build HAP(s)'." >&2
fi
