#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
mkdir -p .build
work=$(mktemp -d "$PWD/.build/language.XXXXXX")
swiftc -module-cache-path "$PWD/.build/ModuleCache" app/Studio/Core/{Language,ServiceText,Models}.swift tests/LanguageTests.swift -o "$work/LanguageTests"
export CFFIXED_USER_HOME="$work" HOME="$work"
"$work/LanguageTests"
"$work/LanguageTests" --reopen
