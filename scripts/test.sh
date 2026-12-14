#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
stage="$(mktemp -d "${TMPDIR:-/tmp}/monitor-tokens-test.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

sdk="$(xcrun --sdk "${SDKROOT:-macosx}" --show-sdk-path)"
xcrun swiftc -sdk "$sdk" -module-cache-path "$stage/module-cache" \
    "$root"/Sources/{AdditionalUsage,ClaudeQuota,Localization,ProviderSettings,Quota,Usage}.swift \
    "$root/Tests/UsageTests.swift" -o "$stage/usage-tests"
"$stage/usage-tests"
