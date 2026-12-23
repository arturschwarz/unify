#!/bin/sh
# Builds and runs the tests; a word such as "Queue" runs only those whose name holds it.
# UNIFY_LIVE=1 also runs the tests against the real services, without an account.
cd "$(dirname "$0")/.."
scripts/build.sh tests/Unify.Tests
exec dotnet test tests/Unify.Tests --no-build -nologo --logger "console;verbosity=${V:-minimal}" ${1:+--filter "FullyQualifiedName~$1"}
