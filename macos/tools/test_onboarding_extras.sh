#!/bin/bash
# Safe: no installs, no sudo, Git writes only an isolated temporary config.
set -euo pipefail
cd "$(dirname "$0")"
export HELFY_NO_PERMS=1   # never pop permission dialogs in tests
source ./Onboarding_Menu_mac.sh
TMP=$(mktemp -d "${TMPDIR:-/tmp}/onboarding-extras.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
(
    # Tasks run in a background subshell (timeout runner): record calls in a file.
    install_desktop() { printf ' %s' "$1" >> "$TMP/calls"; }
    sudo() { echo 'FAIL: desktop installs ran as root'; return 1; }
    WORK=$TMP; LOG_FILE=/dev/null
    for i in 10 11 12 13 16; do run_task "$i"; done
    [[ "$(cat "$TMP/calls")" == ' claude chatgpt google-gemini figma 1password' ]]
)
(
    WORK="$TMP"
    SELECTED=(0 0 0 0 0 0 0 0 0 0 1 0 0 0 0 0 0 0 0 0 0 0 0)
    unset ONBOARD_SRC
    fetch() { printf '#!/bin/bash\n' > "$2"; }
    prepare_tasks
    [[ -f "$WORK/homebrew-path.sh" ]]
)
# Unsupported casks must never reach Homebrew.
install_homebrew() { echo 'FAIL: unexpected Homebrew action'; return 99; }
if install_desktop gemini; then exit 1; fi
(
    export GIT_CONFIG_GLOBAL="$TMP/gitconfig" GIT_CONFIG_NOSYSTEM=1
    install_homebrew() { :; }
    fake_brew() { [[ "$1" != --prefix ]] || printf '/usr\n'; }
    resolve_brew() { echo fake_brew; }
    hostname() { echo test-mac; }
    id() { echo technician; }
    setup_git </dev/null
    [[ $(/usr/bin/git config --global user.name) == test-mac ]]
    [[ $(/usr/bin/git config --global user.email) == technician@test-mac.local ]]
    [[ $(/usr/bin/git config --global credential.helper) == osxkeychain ]]
    /usr/bin/git config --global credential.helper custom-helper
    /usr/bin/git config --global user.name 'Existing Person'
    /usr/bin/git config --global user.email person@example.com
    setup_git </dev/null
    [[ $(/usr/bin/git config --global credential.helper) == custom-helper ]]
    [[ $(/usr/bin/git config --global user.name) == 'Existing Person' ]]
    [[ $(/usr/bin/git config --global user.email) == person@example.com ]]
    hostname() { echo 'invalid host'; }
    if setup_git </dev/null; then exit 1; fi
    [[ $(/usr/bin/git config --global user.name) == 'Existing Person' ]]
)
echo 'PASS: app routing, correct Google Gemini cask, Git identity, Keychain default, preserved credentials and invalid-input guard'

# Permission popups: dialog closes by itself once granted; Skip returns not-allowed. No real GUI.
(
    set +e
    source ./Onboarding_Menu_mac.sh
    WORK=$(mktemp -d); LOG_FILE=/dev/null
    open_pane() { :; }
    sleep() { :; }
    N=0; granted_after_3() { N=$((N + 1)); [[ $N -ge 3 ]]; }
    # Re-point the dialog command through a function the test controls.
    ask_src=$(declare -f ask_allow | sed 's|/usr/bin/osascript|fake_osa|')
    eval "$ask_src"
    fake_osa() { command sleep 30; }
    ask_allow 'T' 'M' Privacy_AllFiles granted_after_3 >/dev/null || { echo 'FAIL: auto-close on grant'; exit 1; }
    never() { return 1; }
    fake_osa() { echo 'button returned:Skip, gave up:false'; }
    ask_allow 'T' 'M' Privacy_AllFiles never >/dev/null && { echo 'FAIL: skip'; exit 1; }
    already() { return 0; }
    ask_allow 'T' 'M' Privacy_AllFiles already >/dev/null || { echo 'FAIL: already allowed'; exit 1; }
    rm -rf "$WORK"
) || exit 1
echo 'PASS permission popups'
