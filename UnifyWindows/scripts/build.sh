#!/bin/sh
# Builds a project (the app by default) for this machine and prints only what is wrong.
cd "$(dirname "$0")/.."
dotnet build "${1:-src/Unify}" -f net10.0 -v q -nologo 2>&1 | grep -E "error|warning CS" | sed 's/\[.*//' | sort -u | head -60
