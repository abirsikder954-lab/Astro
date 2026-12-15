#!/bin/bash
#
# FFX static checks.
#
# Runs without Xcode: it validates the parts of the FF External integration
# that break silently when a file is added but not wired up —
# project registration, localization parity, and profile invariants.
#
# Usage: bash Tests/run_ffx_tests.sh
#
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

FAILED=0
pass() { printf '  ok    %s\n' "$1"; }
fail() { printf '  FAIL  %s\n' "$1"; FAILED=$((FAILED + 1)); }

echo "== FFX: source files present =="
for name in FFXKernel FFXTask FFXOffsets FFXScanner FFXWorld FFXAimbot FFXHID FFXESP FFXController FFXBackgroundKeeper; do
    for ext in h m; do
        if [[ -f "ThreeOneOSSix/ffx/$name.$ext" ]]; then
            pass "$name.$ext"
        else
            fail "$name.$ext missing"
        fi
    done
done

if [[ -f "ThreeOneOSSix/views/FFExternalView.swift" ]]; then
    pass "FFExternalView.swift"
else
    fail "FFExternalView.swift missing"
fi

echo
echo "== FFX: pbxproj registration =="
PBX="ThreeOneOSSix.xcodeproj/project.pbxproj"
for name in FFXKernel FFXTask FFXOffsets FFXScanner FFXWorld FFXAimbot FFXHID FFXESP FFXController FFXBackgroundKeeper; do
    if grep -q "/\* $name.m in Sources \*/" "$PBX"; then
        pass "$name.m in Sources"
    else
        fail "$name.m not in Sources build phase"
    fi
done

if grep -q "/\* FFExternalView.swift in Sources \*/" "$PBX"; then
    pass "FFExternalView.swift in Sources"
else
    fail "FFExternalView.swift not in Sources build phase"
fi

# Every build-file entry must point at a file reference that exists.
ORPHANS=0
while read -r ref; do
    if ! grep -q "^\s*$ref /\*" "$PBX"; then
        ORPHANS=$((ORPHANS + 1))
    fi
done < <(grep -o 'fileRef = FF[0-9A-F]*' "$PBX" | awk '{print $3}' | sort -u)

if [[ "$ORPHANS" -eq 0 ]]; then
    pass "no orphaned build-file references"
else
    fail "$ORPHANS build-file reference(s) point at a missing PBXFileReference"
fi

echo
echo "== FFX: localization parity =="
for lang in en zh-Hans vi ko; do
    count=$(grep -c '^"ffx\.' "ThreeOneOSSix/$lang.lproj/Localizable.strings" || true)
    if [[ "$count" -ge 40 ]]; then
        pass "$lang: $count ffx keys"
    else
        fail "$lang: only $count ffx keys"
    fi
done

BASELINE=$(grep -o '^"ffx\.[^"]*"' "ThreeOneOSSix/en.lproj/Localizable.strings" | sort)
for lang in zh-Hans vi ko; do
    OTHER=$(grep -o '^"ffx\.[^"]*"' "ThreeOneOSSix/$lang.lproj/Localizable.strings" | sort)
    if [[ "$BASELINE" == "$OTHER" ]]; then
        pass "$lang key set matches en"
    else
        fail "$lang key set differs from en"
    fi
done

# Every key the SwiftUI view references must exist.
MISSING=0
while read -r key; do
    if ! grep -q "^\"$key\"" "ThreeOneOSSix/en.lproj/Localizable.strings"; then
        echo "        missing key: $key"
        MISSING=$((MISSING + 1))
    fi
done < <(grep -o 'language\.text("[^"]*")' ThreeOneOSSix/views/FFExternalView.swift \
         | sed 's/language\.text("//; s/")//' | sort -u)

if [[ "$MISSING" -eq 0 ]]; then
    pass "all view keys localized"
else
    fail "$MISSING view key(s) missing from en.lproj"
fi

echo
echo "== FFX: offset profile invariants =="
python3 - "$ROOT" <<'PY'
import re
import sys

root = sys.argv[1]
source = open(f"{root}/ThreeOneOSSix/ffx/FFXOffsets.m", encoding="utf-8").read()

problems = []

# Defaults must satisfy the same rules `validate:` enforces at runtime.
def default_u32(name):
    match = re.search(rf"profile\.{name}\s*=\s*(0x[0-9A-Fa-f]+|\d+)", source)
    return int(match.group(1), 0) if match else None

items = default_u32("listItemsOffset")
size = default_u32("listSizeOffset")
stride = default_u32("boneStride")

if items is None or size is None:
    problems.append("list offsets not found in defaults")
else:
    if items % 4 or size % 4:
        problems.append("list offsets are unaligned")
    if size <= items:
        problems.append("list size offset does not follow items offset")

if stride is None or stride == 0 or stride % 4:
    problems.append("bone_stride is not a positive multiple of 4")

if "processNames" not in source or "unityModule" not in source:
    problems.append("process / module defaults missing")

if problems:
    for problem in problems:
        print(f"  FAIL  {problem}")
    sys.exit(1)

print("  ok    default profile invariants hold")
PY
if [[ $? -ne 0 ]]; then
    FAILED=$((FAILED + 1))
fi

echo
if [[ "$FAILED" -eq 0 ]]; then
    echo "FFX_OK — all checks passed"
    exit 0
fi

echo "FFX_FAIL — $FAILED check(s) failed"
exit 1
