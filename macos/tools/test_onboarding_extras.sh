#!/bin/bash
# Safe: no installs, no sudo, Git writes only an isolated temporary config.
set -euo pipefail
cd "$(dirname "$0")"
export HELFY_NO_PERMS=1 HELFY_QUIET=1 HELFY_RETRY_WAIT=0 HELFY_NC_WAIT=0   # no dialogs, banners, sounds or waits in tests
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
    : >"$WORK/calls"; fake_osa() { echo x >>"$WORK/calls"; echo 'button returned:Done, gave up:false'; }
    ask_allow 'T' 'M' Privacy_AllFiles never >/dev/null; rc=$?
    CALLS=$(wc -l <"$WORK/calls" | tr -d ' ')
    [[ $rc == 3 && $CALLS == 1 ]] || { echo "FAIL: Done must end the popup (rc $rc, dialogs $CALLS)"; exit 1; }
    [[ "$(allow_result 3)" == *'not verified'* ]] || { echo 'FAIL: Done result text'; exit 1; }
    N=0; fake_osa() { echo 'button returned:Done, gave up:false'; }
    ask_allow 'T' 'M' Privacy_AllFiles granted_after_3 >/dev/null || { echo 'FAIL: Done + late TCC grant must verify'; exit 1; }
    printf '%s\n' com.epsecurity.agent | grep -Eiq "$BD_RE" || { echo 'FAIL: epsecurity component not matched'; exit 1; }
    already() { return 0; }
    ask_allow 'T' 'M' Privacy_AllFiles already >/dev/null || { echo 'FAIL: already allowed'; exit 1; }
    rm -rf "$WORK"
) || exit 1
echo 'PASS permission popups'

# Tweak checks read the live settings (stubbed here) and flag what did not stick.
(
    source ./Onboarding_Menu_mac.sh
    SELECTED=(0 0 0 0 0 1 0 0 0 0 0 0 0 0 0 0 0 0 1 1 1 0 0)
    pmset() { printf 'Battery Power:\n sleep 1\nAC Power:\n sleep 0\n displaysleep 15\n'; }
    defaults() { case "$*" in *idleTime*) echo 900 ;; *askForPassword*) echo 1 ;; *AppleShowAllExtensions*) echo 1 ;; *show-recents*) echo 0 ;; esac; }
    chrome_is_default() { return 1; }
    out=$(tweak_checks) && { echo 'FAIL: Chrome not default must fail'; exit 1; }
    [[ "$out" == *'OK   No sleep on charger'* && "$out" == *'OK   Screen lock 15 min'* && "$out" == *'OK   Mac settings applied'* && "$out" == *'NOT the default browser'* ]] \
        || { echo "FAIL: tweak checks: $out"; exit 1; }
    pmset() { printf 'AC Power:\n sleep 10\n'; }; chrome_is_default() { :; }
    out=$(tweak_checks) && { echo 'FAIL: sleep 10 must fail'; exit 1; }
    [[ "$out" == *'still sleeps on charger'* ]] || { echo "FAIL: $out"; exit 1; }
)
echo 'PASS tweak checks'

# Final popup gets the "Make problem report" button only when something needs attention.
(
    source ./Onboarding_Menu_mac.sh
    LOG_FILE=/dev/null; launch_app() { :; }; request_permissions() { :; }
    SELECTED=(0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 1 0 0 0 0)
    MODE=''; popup() { MODE=${3:-}; }
    run_task() { RESULTS[$1]=Done; }; final_checks() { echo 'OK   all'; }
    run_selected; [[ $MODE == log ]] || { echo "FAIL: success mode '$MODE'"; exit 1; }
    final_checks() { echo '--   N-central agent not running'; }
    run_selected; [[ $MODE == report ]] || { echo "FAIL: attention mode '$MODE'"; exit 1; }
)
echo 'PASS final popup buttons'
