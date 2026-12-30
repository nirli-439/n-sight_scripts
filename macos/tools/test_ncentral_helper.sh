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
# Menu: mdm_ready reinstalls a removed helper, at most every 30 s, and never once enrolled.
menu=Onboarding_Menu_mac.sh; WORK=$T; LOG_FILE=/dev/null; MDM_HELPER=$T/ctl; MDM_NEXT_TRY=0; ENR=1
eval "$(sed -n '/^mdm_ready()/,/^}/p' "$menu" | sed 's|/usr/bin/sudo -n /bin/bash|fake_root|')"
mdm_enrolled() { return $ENR; }; stage_file() { :; }; fake_root() { echo x >>"$T/fix"; : >"$MDM_HELPER"; }
fixes() { cat "$T/fix" 2>/dev/null | wc -l | tr -d ' '; }
mdm_ready && { echo 'FAIL: not enrolled yet'; exit 1; }
[[ $(fixes) == 1 ]] || { echo 'FAIL: missing helper not reinstalled'; exit 1; }
mdm_ready; rm "$MDM_HELPER"; mdm_ready
[[ $(fixes) == 1 ]] || { echo 'FAIL: must skip when present and wait between tries'; exit 1; }
MDM_NEXT_TRY=0; mdm_ready; [[ $(fixes) == 2 ]] || { echo 'FAIL: helper removed by the agent not put back'; exit 1; }
rm "$MDM_HELPER"; MDM_NEXT_TRY=0; ENR=0; mdm_ready && [[ $(fixes) == 2 ]] || { echo 'FAIL: enrolled = done'; exit 1; }
last=$(sed -n '/^request_permissions()/,/^}/p' "$menu" | grep "ask_allow '" | tail -1)
[[ $last == *'Enroll this Mac in MDM'* ]] || { echo 'FAIL: MDM must be the last approval'; exit 1; }
echo 'PASS: MDM last step + helper put back, helper install, skip, checksum, signer, download failure, order'
