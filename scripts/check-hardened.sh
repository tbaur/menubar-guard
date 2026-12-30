#!/bin/sh
#
# Copyright (c) 2026 tbaur
#
# Licensed under the Apache License, Version 2.0
# See LICENSE file for full license text

# Check that a build of the program refuses injected libraries.
#
# The program holds the Accessibility permission. Without the hardened
# runtime, macOS loads any library named in DYLD_INSERT_LIBRARIES into it.
# Code that can edit the login agent file could then run with that
# permission, and macOS would never ask.
#
# This builds a library that prints a marker when it loads. It first runs
# an unhardened copy of the program with that library, to show that the
# check can see an injection on this Mac. Then it runs the build itself and
# fails if the marker appears. That test needs System Integrity Protection
# on, and without it only the signature is checked.
#
# Usage: check-hardened.sh BINARY

set -eu

if [ $# -ne 1 ]; then
    echo "usage: $0 BINARY" >&2
    exit 2
fi
bin=$1
marker=INJECTED-LIBRARY-RAN

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT

codesign --verify --strict "$bin"
if ! codesign --display --verbose "$bin" 2>&1 | grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime'; then
    echo "error: $bin is not signed with the hardened runtime" >&2
    exit 1
fi

# With System Integrity Protection off, macOS honors DYLD_INSERT_LIBRARIES
# even in a hardened program, so an injection test cannot pass there. GitHub's
# macOS runners have it off. Only the signature can be checked on such a Mac.
case $(csrutil status 2>/dev/null || true) in
    *"status: enabled."*) ;;
    *)
        echo "$bin is signed with the hardened runtime. System Integrity Protection is not fully on here, so the injection test was skipped."
        exit 0
        ;;
esac

printf '%s\n' \
    '#include <stdio.h>' \
    "__attribute__((constructor)) static void loaded(void) { fputs(\"$marker\\\\n\", stderr); }" \
    > "$work/inject.c"
cc -dynamiclib -o "$work/inject.dylib" "$work/inject.c"

cp "$bin" "$work/unhardened"
codesign --force --sign - "$work/unhardened" 2>/dev/null
control=$(DYLD_INSERT_LIBRARIES="$work/inject.dylib" "$work/unhardened" --version 2>&1 || true)
case $control in
    *"$marker"*) ;;
    *)
        echo "error: an unhardened copy did not load the test library, so this check cannot see an injection here" >&2
        exit 1
        ;;
esac

output=$(DYLD_INSERT_LIBRARIES="$work/inject.dylib" "$bin" --version 2>&1)
case $output in
    *"$marker"*)
        echo "error: $bin loaded an injected library" >&2
        exit 1
        ;;
esac

echo "$bin is signed with the hardened runtime and refuses injected libraries"
