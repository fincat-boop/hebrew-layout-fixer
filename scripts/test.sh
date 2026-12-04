#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)/test"
swiftc -o "$OUT" scripts/test/main.swift $(ls Sources/HebrewLayoutFixer/*.swift | grep -vE '/main|HotKey|TextReplacer')
"$OUT"
