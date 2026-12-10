#!/bin/zsh
set -e
cd "$(dirname "$0")/.."
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
files=()
for f in RBook/Core/**/*.swift(N); do files+=("$f"); done
for arg in "$@"; do
  if [[ -d "$arg" ]]; then
    for f in "$arg"/**/*.swift(N); do files+=("$f"); done
  else
    files+=("$arg")
  fi
done
typeset -U files
xcrun swiftc -typecheck -module-name RBook \
  -sdk "$SDK" -target arm64-apple-ios26.0-simulator \
  -swift-version 5 -default-isolation=MainActor \
  -enable-upcoming-feature DisableOutwardActorInference \
  -enable-upcoming-feature InferSendableFromCaptures \
  -enable-upcoming-feature GlobalActorIsolatedTypesUsability \
  -enable-upcoming-feature MemberImportVisibility \
  -enable-upcoming-feature InferIsolatedConformances \
  -enable-upcoming-feature NonisolatedNonsendingByDefault \
  -enable-bare-slash-regex \
  -module-cache-path .build/TypecheckModuleCache \
  "${files[@]}"
echo "TYPECHECK OK (${#files[@]} files)"
