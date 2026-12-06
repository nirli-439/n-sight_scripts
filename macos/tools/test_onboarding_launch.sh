#!/bin/bash
# Safe regression: no app launches, installs or user preference changes.
set -euo pipefail
cd "$(dirname "$0")"
export HELFY_NO_PERMS=1 HELFY_QUIET=1 HELFY_RETRY_WAIT=0 HELFY_NC_WAIT=0   # no dialogs, banners, sounds or waits in tests
source ./Onboarding_Menu_mac.sh
SELECTED=(0 0 0 1 1 0 1 1 1 0 1 1 1 1 0 0 1 1 0 0 0 0 0)
LOG_FILE=/dev/null
final_checks() { :; }
EVENTS=''
run_task() {
    EVENTS="$EVENTS task-$1"
    RESULTS[$1]=Done
    [[ $1 != 6 ]] || { RESULTS[$1]=Failed; return 1; }
}
launch_app() {
    [[ "$EVENTS" == *' task-17'* ]] || { echo 'FAIL: launched before installs finished'; exit 1; }
    EVENTS="$EVENTS launch-$1"
    [[ "$1" != /Applications/Slack.app ]]
}
popup() {
    EVENTS="$EVENTS popup"
    [[ "$2" == *'launch requested'* && "$2" == *'launch failed'* ]] || exit 1
}
run_selected && { echo 'FAIL: failure lost'; exit 1; }
[[ "$EVENTS" == *'launch-/Applications/Google Chrome.app'* ]]
[[ "$EVENTS" == *'launch-/Applications/NirTab.app'* ]]
[[ "$EVENTS" != *'launch-/Applications/Google Drive.app'* ]]
[[ "$EVENTS" == *'launch-/Applications/1Password.app'*'launch-/Applications/NirTab.app popup' ]]
[[ ${RESULTS[7]} == *'launch failed'* ]]
[[ "$EVENTS" == *'task-17 task-6 '* ]] || { echo 'FAIL: failed task 6 not retried after the queue'; exit 1; }
(
    source ./Onboarding_Menu_mac.sh
    open() { echo 'FAIL: open called for missing app'; exit 1; }
    launch_app /nonexistent/NotInstalled.app && exit 1
    exit 0
)
echo 'PASS: GUI launches only after queue, successful selections only, failures visible, one final summary'
