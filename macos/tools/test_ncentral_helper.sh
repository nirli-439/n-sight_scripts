#!/bin/bash
# Safe check: runs only install_mdm_helper with curl/installer/pkgutil stubbed. Installs nothing.
set -u
cd "$(dirname "$0")"
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
src=../tasks/Install_NCentral_Agent_mac.sh
eval "$(sed -n '/^signed()/p;/^install_mdm_helper()/,/^}/p;/^NABLE_SIGNER=/p' "$src")"
HELPER_URL=https://example.invalid/x; SIG=$NABLE_SIGNER; CURL=0
curl() { while [ "$1" != -o ]; do shift; done; [ $CURL = 0 ] && echo good >"$2"; }
pkgutil() { echo "$SIG"; }
installer() { echo ran >>"$T/ran"; : >"$HELPER_BIN"; }
GOOD=$(echo good | shasum -a 256 | cut -d' ' -f1)
try() {   # try NAME EXPECTED_TEXT EXPECTED_INSTALLS
    rm -f "$T/ran"; local out n; out=$(install_mdm_helper) || { echo "FAIL $1: must not fail the agent"; exit 1; }
    n=$(cat "$T/ran" 2>/dev/null | wc -l | tr -d ' ')
    [[ "$out" == $2* && $n == "$3" ]] || { echo "FAIL $1: '$out' installs=$n"; exit 1; }
}
HELPER_BIN=$T/a; HELPER_SHA256=$GOOD; try install OK 1
try 'already there' '' 0
HELPER_BIN=$T/b; HELPER_SHA256=bad;   try 'wrong checksum' WARNING 0
HELPER_SHA256=$GOOD; SIG=someone;     try 'wrong signer' WARNING 0
SIG=$NABLE_SIGNER; CURL=1;            try 'download fails' WARNING 0
h=$(grep -n '^install_mdm_helper$' "$src" | cut -d: -f1); a=$(grep -n '^if \[ -f "$AGENT_BIN" \]' "$src" | cut -d: -f1)
[[ -n $h && -n $a && $h -lt $a ]] || { echo 'FAIL: helper must come before the agent'; exit 1; }
echo 'PASS: MDM helper install, skip, checksum, signer, download failure, order'
