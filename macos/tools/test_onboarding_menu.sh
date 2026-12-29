#!/bin/bash
# Safe checks: source menu functions; never install or remove anything, no sudo.
set -eu
cd "$(dirname "$0")"
[[ -f Onboarding_Menu_mac.sh ]] || { echo 'FAIL: onboarding menu missing'; exit 1; }
export HELFY_NO_PERMS=1 HELFY_QUIET=1 HELFY_RETRY_WAIT=0 HELFY_NC_WAIT=0   # no dialogs, banners, sounds or waits in tests
source ./Onboarding_Menu_mac.sh
n=${#NAMES[@]}
[[ $n == 25 && ${#PATHS[@]} == $n && ${#SELECTED[@]} == $n && ${#TIMEOUTS[@]} == $n && ${#APPS[@]} == $n && ${#RESULTS[@]} == $n ]] \
    || { echo 'FAIL: item arrays out of sync'; exit 1; }
[[ "${NAMES[$I_NAME]}" == 'Computer name (IA-xxx)' && "${NAMES[$I_AGENT]}" == 'N-central agent' && "${NAMES[$I_REMOVE]}" == 'Remove old N-sight agent' ]]
[[ $I_NAME -lt $I_AGENT && $I_AGENT -lt 3 && "${NAMES[3]}" == Bitdefender ]] || { echo 'FAIL: name -> agent -> Bitdefender order'; exit 1; }
[[ "${SELECTED[*]}" == '1 1 1 1 1 1 1 1 1 1 1 1 1 1 0 0 0 1 1 1 1 0 0 0 1' ]] || { echo 'FAIL: default selections'; exit 1; }
for p in "${PATHS[@]}"; do [[ -z "$p" || -f "../$p" ]] || { echo "FAIL: missing $p"; exit 1; }; done
toggle 22; [[ ${SELECTED[22]} == 1 ]]; toggle 22
final_checks() { echo 'OK   stub'; }
LOG_FILE=/dev/null

# The IT SSH key in the onboarding must be a valid PUBLIC key.
sed -n "s/^readonly IT_SSH_PUBKEY='\(.*\)'$/\1/p" ../tasks/Enable_IT_SSH_mac.sh | ssh-keygen -lf - | grep -q ' helfy-mac-admin (ED25519)$' \
    || { echo 'FAIL: IT SSH public key'; exit 1; }

# A finished task must never be reported as timed out (watcher race); a hung one must.
( WORK=$(mktemp -d); trap 'rm -rf "$WORK"' EXIT
  for _n in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do run_timed 30 true || exit 1; done
  run_timed 1 sleep 5; [[ $? == 124 ]] ) >/dev/null 2>&1 || { echo 'FAIL: run_timed timeout race'; exit 1; }

# Sequential order, failure continuation, one popup after the queue.
SELECTED=(0 1 0 1 0 0 1 0 1 0 1 1 1 1 1 1 1 1 0 0 0 0 0)
CALLS=''
launch_app() { :; }
run_task() { CALLS="$CALLS $1"; [[ $1 != 3 ]]; }
POPUPS=0
popup() {
    POPUPS=$((POPUPS + 1))
    [[ "$CALLS" == ' 1 3 6 8 10 11 12 13 14 15 16 17 3' ]] || { echo 'FAIL: popup before queue finished'; exit 1; }
    [[ "$2" == *'Bitdefender:'* && "$2" == *'1Password:'* && "$2" == *'Final checks'* ]] || { echo 'FAIL: missing final summary'; exit 1; }
}
run_selected && { echo 'FAIL: failure not propagated'; exit 1; }
[[ "$CALLS" == ' 1 3 6 8 10 11 12 13 14 15 16 17 3' ]] || { echo "FAIL: order: $CALLS"; exit 1; }
[[ $POPUPS == 1 ]] || { echo 'FAIL: expected one final popup'; exit 1; }
echo 'PASS failed step retried once, then reported'

# Up-front questions: removal guard, no question for SSH access, invalid asset key, agent skip.
(
    source ./Onboarding_Menu_mac.sh
    SELECTED=(1 1 1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 1)
    HOME=$(mktemp -d); mkdir -p "$HOME/Downloads"
    confirm_remove() { return 1; }
    lookup_asset_key() { :; }            # serial not in the map -> prompt path
    scutil() { echo OLD-NAME; }
    serial_number() { echo C02TEST; }
    printf 'ia 12\nno\ns\n' | {
        NEW_NAME='' ; collect_inputs
        [[ ${SELECTED[1]} == 0 && ${RESULTS[1]} == 'Skipped - invalid asset key' ]] || { echo "FAIL: invalid key ${RESULTS[1]}"; exit 1; }
        [[ ${SELECTED[2]} == 1 ]] || { echo 'FAIL: N-central agent needs no question'; exit 1; }
        [[ ${SELECTED[0]} == 1 && ${SELECTED[22]} == 0 && ${RESULTS[22]} == Cancelled ]] || { echo 'FAIL: guards'; exit 1; }
    }
    SELECTED[1]=1; NEW_NAME=''
    printf 'ia-123\n' | { collect_inputs; [[ $NEW_NAME == IA-123 && ${SELECTED[1]} == 1 ]] || { echo 'FAIL: valid key'; exit 1; }; }
    scutil() { echo IA-77; }
    printf '\n' | { NEW_NAME=''; collect_inputs; [[ $NEW_NAME == IA-77 ]] || { echo 'FAIL: keep IA name'; exit 1; }; }
    rm -rf "$HOME"
)

# Exit-code decoding through the real runner (sudo stubbed, nothing privileged runs).
(
    source ./Onboarding_Menu_mac.sh
    WORK=$(mktemp -d); LOG_FILE=/dev/null
    sudo() { return 233; };  run_task 3 && exit 1; [[ ${RESULTS[3]} == 'Warning - check output' ]]
    sudo() { return 234; };  run_task 3 && exit 1; [[ ${RESULTS[3]} == 'Failed (exit 234)' ]]
    sudo() { return 0; };    run_task 3;           [[ ${RESULTS[3]} == Done ]]
    sudo() { [[ "$*" == "/bin/bash $WORK/task-22.sh --no-popup" ]]; }; run_task 22; [[ ${RESULTS[22]} == Done ]]
    NEW_NAME=IA-9; sudo() { [[ "$*" == "/bin/bash $WORK/task-1.sh IA-9" ]]; }; run_task 1; [[ ${RESULTS[1]} == Done ]]
    sudo() { [[ "$*" == "/bin/bash $WORK/task-2.sh" ]]; }; run_task 2; [[ ${RESULTS[2]} == Done ]]
    sudo() { [[ "$*" == "/bin/bash $WORK/task-23.sh" ]]; }; TC_CLEAN=0; run_task 23; [[ ${RESULTS[23]} == Done ]]
    sudo() { [[ "$*" == "/bin/bash $WORK/task-23.sh --clean-take-control" ]]; }; TC_CLEAN=1; run_task 23; [[ ${RESULTS[23]} == Done ]]
    # A hung task is killed after its timeout and the result says so.
    TIMEOUTS[3]=1; sudo() { sleep 30; }
    start=$(date +%s); run_task 3 && exit 1; [[ $(( $(date +%s) - start )) -lt 10 && ${RESULTS[3]} == 'Timed out after 1s' ]] || { echo 'FAIL: timeout'; exit 1; }
    SELECTED=(0 0 0 1 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0 0)
    fetch() { return 1; }
    unset ONBOARD_SRC
    prepare_tasks >/dev/null && exit 1
    # Snapshot staging (onboard.sh): copies from ONBOARD_SRC, never downloads.
    ONBOARD_SRC=$(cd ../.. && pwd)
    prepare_tasks; [[ -s "$WORK/task-3.sh" ]]
    rm -rf "$WORK"; exit 0
)
# Asset map: the Mac's own serial resolves to its IA key; unknown serial -> empty (prompt).
(
    source ./Onboarding_Menu_mac.sh
    WORK=$(mktemp -d); ONBOARD_SRC=$(cd ../.. && pwd)
    fetch() { return 1; }   # offline: use the snapshot copy
    serial_number() { echo L6741JHG6W; }
    [[ "$(lookup_asset_key)" == IA-3771 ]] || { echo 'FAIL: asset lookup'; exit 1; }
    serial_number() { echo NOTAREALSERIAL; }
    [[ -z "$(lookup_asset_key)" ]] || { echo 'FAIL: unknown serial'; exit 1; }
    grep -q L6741JHG6W ../assets/mac-asset-map.tsv && { echo 'FAIL: plain serial in public map'; exit 1; }
    rm -rf "$WORK"; exit 0
)
# Chrome default-browser detection parses LaunchServices output.
(
    source ./Onboarding_Menu_mac.sh
    ls_handlers() { printf '(\n {\n LSHandlerPreferredVersions = { LSHandlerRoleAll = "-"; };\n LSHandlerRoleAll = "com.google.chrome";\n LSHandlerURLScheme = https;\n }\n)\n'; }
    chrome_is_default
    ls_handlers() { printf '( { LSHandlerRoleAll = "com.apple.safari"; LSHandlerURLScheme = https; } )\n'; }
    chrome_is_default && exit 1
    exit 0
)
# Employee: email -> username, bad/own names re-asked, Enter skips, created standard with prompts only.
(
    source ./Onboarding_Menu_mac.sh
    WORK=$(mktemp -d); LOG_FILE=/dev/null
    trap 'rm -rf "$WORK"' EXIT
    id() { if [[ $1 == -un ]]; then echo tech; else [[ -f "$WORK/made" ]]; fi; }
    SELECTED=(); SELECTED[1]=0; SELECTED[22]=0; SELECTED[24]=1
    collect_inputs < <(printf 'bad name\ntech\nZz.Test-Emp@helfy.co\nZz Test\n') >/dev/null
    [[ $EMP_USER == zz.test-emp && $EMP_NAME == 'Zz Test' ]] || { echo "FAIL: employee '$EMP_USER' '$EMP_NAME'"; exit 1; }
    sudo() { echo "$*" >>"$WORK/calls"; [[ $1 != sysadminctl ]] || : >"$WORK/made"; }
    dscl() { :; }
    create_employee >/dev/null
    grep -qx 'sysadminctl -addUser zz.test-emp -fullName Zz Test -shell /bin/zsh -home /Users/zz.test-emp -password - -adminUser tech -adminPassword -' "$WORK/calls" \
        || { echo 'FAIL: create command'; cat "$WORK/calls"; exit 1; }
    grep -q -- '-admin ' "$WORK/calls" && { echo 'FAIL: employee created as admin'; exit 1; }
    : >"$WORK/calls"; create_employee >/dev/null; [[ ! -s "$WORK/calls" ]] || { echo 'FAIL: existing user touched'; exit 1; }
    EMP_USER=Shared; has_token() { :; }; is_admin() { return 1; }     # /Users/Shared always exists
    run_task 24 >/dev/null; [[ ${RESULTS[24]} == Done ]] || { echo "FAIL: check ${RESULTS[24]}"; exit 1; }
    has_token() { return 1; }; run_task 24 >/dev/null && exit 1; [[ ${RESULTS[24]} == Warning* ]] || { echo 'FAIL: no token'; exit 1; }
    has_token() { :; }; is_admin() { :; }; run_task 24 >/dev/null && exit 1; [[ ${RESULTS[24]} == Warning* ]] || { echo 'FAIL: admin'; exit 1; }
    rm "$WORK/made"; run_task 24 >/dev/null && exit 1; [[ ${RESULTS[24]} == Failed* ]] || { echo 'FAIL: missing user'; exit 1; }
    EMP_USER=''; printf '\n' >"$WORK/in"; collect_inputs <"$WORK/in" >/dev/null
    [[ ${SELECTED[24]} == 0 && ${RESULTS[24]} == Skipped* ]] || { echo 'FAIL: skip'; exit 1; }
    exit 0
) || exit 1
echo 'PASS employee user'
# Extra admins are reported; root and the technician are not. Bitdefender counts as allowed via EndpointSecurity.
(
    source ./Onboarding_Menu_mac.sh
    id() { echo user; }
    dscl() { echo 'GroupMembership: root user'; };           [[ -z "$(extra_admins)" ]] || { echo 'FAIL: false extra admin'; exit 1; }
    dscl() { echo 'GroupMembership: root user ella bob'; };  [[ "$(extra_admins)" == 'ella bob' ]] || { echo 'FAIL: extra admin missed'; exit 1; }
    tcc_allowed() { [[ $1 == kTCCServiceEndpointSecurityClient ]]; }; bd_fda || { echo 'FAIL: Bitdefender allowed'; exit 1; }
    tcc_allowed() { return 1; }; bd_fda && { echo 'FAIL: Bitdefender denied'; exit 1; }
    exit 0
)
echo 'PASS: layout, defaults, order, failure continuation, up-front questions, exit codes, timeout kill, staging and Chrome default detection'
