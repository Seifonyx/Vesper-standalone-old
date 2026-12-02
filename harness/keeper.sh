#!/bin/sh
# The keeper: a Mac kept for this repository, so a push is built and tested at once instead of waiting for GitHub to
# give a Mac (most of a run's time, often a quarter of an hour). Copied from TaurusX's keeper. Run by .github/workflows/keeper.yml, from a copy in
# $RUNNER_TEMP (a checkout of another commit must not change the script while sh reads it).
#
# Every 10 s it looks at the heads of main and test/*. The workflow's own run of a push (build.yml) asks
# first whether a keeper is in its loop, and if so leaves its Mac job out ("ci" skipped); such a push is the keeper's:
#   test/<name>  the commit is tested (harness/ci.sh yes): check run "keeper tests"
#   main   built, tested unless [quick] or tested already, packaged and published: check run "keeper release";
#                a run that tested it also leaves "keeper tests"
# A check run is on the commit on GitHub with the checks' lines as its summary and the end of the log as its text.
# The tools and Xcode's build folders stay between pushes, so a run is the build and the checks only.
#
# A job lasts 6 hours at most. At RELAY_AT the keeper starts the next one (workflow_dispatch, relay=yes), and stops
# taking pushes once that one is in its loop, or at STOP_AT; what it is doing then it finishes. GitHub gives this
# repository one Mac at a time, so the next one mostly waits for this one's: once it has waited RELAY_WAIT, this one lets
# go. And a next one whose run ended without a loop (on 2 December a relay waited 15 minutes for a Mac and was
# cancelled, and with no keeper after it every push waited for a Mac again) is started again.
set -u
R=$GITHUB_REPOSITORY
ME=$GITHUB_RUN_ID
URL="$GITHUB_SERVER_URL/$R/actions/runs/$ME"
TOOLS=$(cd "$(dirname "$0")" && pwd)
RELAY_AT=${RELAY_AT:-17400}   # 290 min
STOP_AT=${STOP_AT:-19200}     # 320 min
RELAY_WAIT=${RELAY_WAIT:-240} # how long the next keeper may wait for a Mac before this one lets go of its own
SCRIPTS=${SCRIPTS:-main}  # the branch whose keeper.sh this is, passed on to the next one
BEGAN=$(date +%s)
SEEN="$RUNNER_TEMP/keeper-seen"
: > "$SEEN"
OURS="$RUNNER_TEMP/keeper-ours"
: > "$OURS"
relayed=no
relay_after=0          # the newest keeper run before the relay was started: the relay is a later one
relay_waiting_since=0
last_heads=""
hot_until=0
last_scan=0
last_relay_look=0

say() { echo "[keeper $(date -u +%H:%M:%S)] $*"; }
elapsed() { echo $(( $(date +%s) - BEGAN )); }

# The keepers started since the relay, together: "loop" when one's Mac job is in progress, "waiting" when one is yet to get
# a Mac (or to be asked for one), "gone" when every one has ended without a loop, "none" before any shows up.
successor_state() {
    state=none
    gh api "repos/$R/actions/workflows/keeper.yml/runs?per_page=10" \
        --jq ".workflow_runs[] | select(.id > $relay_after) | \"\\(.id) \\(.status)\"" > "$RUNNER_TEMP/keeper-next" 2>/dev/null || { echo unknown; return; }
    while read -r n_id n_status; do
        job=$(gh api "repos/$R/actions/runs/$n_id/jobs" --jq '[.jobs[] | select(.name=="keeper") | .status] | first // "none"' 2>/dev/null) || { echo unknown; return; }
        case $job in
            in_progress) echo loop; return ;;
            queued|waiting|pending) state=waiting ;;
            none) if [ "$n_status" = completed ]; then [ $state = none ] && state=gone; else state=waiting; fi ;;
            *) [ $state = none ] && state=gone ;;
        esac
    done < "$RUNNER_TEMP/keeper-next"
    echo $state
}

start_relay() {
    relay_after=$(gh api "repos/$R/actions/workflows/keeper.yml/runs?per_page=1" --jq '.workflow_runs[0].id // 0' 2>/dev/null)
    [ -n "$relay_after" ] || return 1
    relay_waiting_since=0
    gh workflow run keeper.yml -R "$R" --ref main -f relay=yes -f scripts="$SCRIPTS" \
        -f relay_at="${TRY_RELAY_AT:-}" -f stop_at="${TRY_STOP_AT:-}" -f relay_wait="${TRY_RELAY_WAIT:-}"
}

check_count() { # sha name [conclusion]
    q=$(printf '%s' "$2" | sed 's/ /%20/g')
    if [ -n "${3:-}" ]; then
        gh api "repos/$R/commits/$1/check-runs?check_name=$q" --jq "[.check_runs[] | select(.conclusion==\"$3\")] | length" 2>/dev/null
    else
        gh api "repos/$R/commits/$1/check-runs?check_name=$q" --jq '.total_count' 2>/dev/null
    fi
}

# Tested and passed already: by a keeper, or by a workflow run that left its tests-passed artifact.
tested() {
    [ "$(check_count "$1" "keeper tests" success)" -gt 0 ] 2>/dev/null && return 0
    for id in $(gh api "repos/$R/actions/workflows/build.yml/runs?head_sha=$1&status=success&per_page=30" --jq '.workflow_runs[].id' 2>/dev/null); do
        gh api "repos/$R/actions/runs/$id/artifacts" --jq '.artifacts[].name' 2>/dev/null | grep -qx tests-passed && return 0
    done
    return 1
}

# Each check run carries the keeper run that made it (external_id).
new_check() { # sha name -> id
    gh api -X POST "repos/$R/check-runs" -f name="$2" -f head_sha="$1" -f status=in_progress -f details_url="$URL" \
        -f external_id="$ME" --jq .id
}

abandon_check() { # id why
    gh api -X PATCH "repos/$R/check-runs/$1" -f status=completed -f conclusion=cancelled -f "output[title]=$2" \
        -f "output[summary]=$2" >/dev/null 2>&1
}

# A push already the keepers': a check run of that name done, or in progress under a keeper still running. One left in
# progress by a keeper that stopped (cancelled, or out of time mid-push) is marked abandoned and the push is taken again:
# left as it was, it kept every later keeper away from the push (1 December, trial 3).
taken() { # sha name
    q=$(printf '%s' "$2" | sed 's/ /%20/g')
    gh api "repos/$R/commits/$1/check-runs?check_name=$q" --jq '.check_runs[] | "\(.id) \(.status) \(.external_id // "-")"' \
        > "$RUNNER_TEMP/keeper-checks" 2>/dev/null || return 0
    while read -r c_id c_status c_owner; do
        [ "$c_status" = completed ] && return 0
        [ "$c_owner" = "$ME" ] && return 0
        owner=$(gh api "repos/$R/actions/runs/$c_owner" --jq .status 2>/dev/null)
        [ "$owner" = in_progress ] && return 0
        say "check run $c_id on $1 left in progress by keeper run $c_owner ($owner), abandoned"
        abandon_check "$c_id" "abandoned: keeper run $c_owner stopped before finishing"
    done < "$RUNNER_TEMP/keeper-checks"
    return 1
}

# Stopped (cancelled, or the job's time is up): the check run being worked on is closed as cancelled, not left open.
current_check=""
on_stop() {
    [ -n "$current_check" ] && abandon_check "$current_check" "cancelled: keeper run $ME was stopped"
    say "stopped"
    exit 1
}
trap on_stop INT TERM

finish_check() { # id conclusion title summary-file text-file
    gh api -X PATCH "repos/$R/check-runs/$1" -f status=completed -f conclusion="$2" -f "output[title]=$3" \
        -F "output[summary]=@$4" -F "output[text]=@$5" >/dev/null
}

# simctl can stall: on 2 December deleting the harness simulators after a failed run hung for 2 h 20 min, with every
# push waiting behind it. Each call gets a minute at most (macOS has no timeout(1); perl's alarm ends the command).
limit() { perl -e 'alarm shift; exec @ARGV or exit 127' "$@"; }
clean_simulators() {
    limit 60 xcrun simctl shutdown all >/dev/null 2>&1
    limit 60 xcrun simctl list devices | sed -n 's/^ *harness (\([0-9A-F-]*\)).*/\1/p' | while read -r u; do limit 60 xcrun simctl delete "$u" >/dev/null 2>&1; done
}

process() { # sha branch
    sha=$1 branch=$2
    case $branch in
        main) kind=release ;;
        test/*) kind=tests ;;
        *) return 1 ;;
    esac
    name="keeper $kind"
    taken "$sha" "$name" && return 1
    cid=$(new_check "$sha" "$name") || { say "could not make the check run for $sha"; return 1; }
    current_check=$cid
    say "$branch $sha: $name (check run $cid)"
    git fetch -q origin "$sha" && git checkout -qf --detach "$sha" || {
        printf 'could not check out %s\n' "$sha" > "$RUNNER_TEMP/s.txt"; cp "$RUNNER_TEMP/s.txt" "$RUNNER_TEMP/t.txt"
        finish_check "$cid" failure "checkout failed" "$RUNNER_TEMP/s.txt" "$RUNNER_TEMP/t.txt"; current_check=""; return 0; }
    tests=yes
    if [ $kind = release ]; then
        case $(git log -1 --format=%B) in *"[quick]"*) tests=no ;; esac
        [ $tests = yes ] && tested "$sha" && tests=no
    fi
    rm -rf harness/build/results
    log="$RUNNER_TEMP/item.log"
    t0=$(date +%s)
    echo "::group::$branch $sha ($kind, tests $tests)"
    # Each line with the time it came (UTC), so a slow part shows in the check run's text.
    { sh harness/ci.sh $tests 2>&1; echo $? > "$RUNNER_TEMP/keeper-status"; } |
        perl -MPOSIX -pe '$| = 1; print strftime("%H:%M:%S ", gmtime)' > "$log"
    st=$(cat "$RUNNER_TEMP/keeper-status" 2>/dev/null || echo 1)
    if [ $st -eq 0 ] && [ $kind = release ]; then
        # The commit's own scripts where it has them (how it is published is the commit's: from 0.60.6.38 a pre-release),
        # the keeper's copies otherwise.
        pack="$TOOLS/package.sh"; pub="$TOOLS/publish.sh"
        [ -f harness/package.sh ] && pack=harness/package.sh
        [ -f harness/publish.sh ] && pub=harness/publish.sh
        { sh "$pack" && sh "$pub" "$sha"; } >> "$log" 2>&1 || st=1
    fi
    cat "$log"
    echo "::endgroup::"
    secs=$(( $(date +%s) - t0 ))
    conclusion=success; [ $st -eq 0 ] || conclusion=failure
    {
        echo "$branch at $sha, tests $tests, $secs s, keeper run $URL"
        echo
        grep -E "checks: [0-9]+ of [0-9]+|harnesses (passed|failed)|::error|error:|published v|already released|did not build|no result" "$log" \
            | sed 's/^.*\[harness\] //' | head -80
    } > "$RUNNER_TEMP/s.txt"
    tail -c 60000 "$log" > "$RUNNER_TEMP/t.txt"
    if [ $kind = release ]; then title="release $(tr -d '\r\n ' < version.txt): $conclusion"; else title="tests: $conclusion"; fi
    finish_check "$cid" $conclusion "$title in $secs s" "$RUNNER_TEMP/s.txt" "$RUNNER_TEMP/t.txt" || say "could not finish check run $cid"
    current_check=""
    if [ $kind = release ] && [ $tests = yes ] && [ $st -eq 0 ] && [ "$(check_count "$sha" "keeper tests")" = 0 ]; then
        t=$(new_check "$sha" "keeper tests") && finish_check "$t" success "tests: success (in the release run)" "$RUNNER_TEMP/s.txt" "$RUNNER_TEMP/t.txt"
    fi
    say "$branch $sha: $conclusion in $secs s"
    clean_simulators
    return 0
}

# Pushes that are the keeper's: the workflow's run of a branch's current head, done, with its Mac job left out.
# Done is read from each run's own status: GitHub's status=completed filter lagged by over half an hour on 2 December,
# and two pushes waited that long, one of them for 2 h 20 min.
scan() {
    heads=$1
    gh api "repos/$R/actions/workflows/build.yml/runs?per_page=15" \
        --jq '.workflow_runs[] | select(.status == "completed" and (now - (.created_at | fromdateiso8601)) < 21600) | "\(.id) \(.head_sha) \(.head_branch)"' 2>/dev/null |
    while read -r id sha branch; do
        grep -qx "$id" "$SEEN" && continue
        printf '%s\n' "$heads" | awk -v s="$sha" -v r="refs/heads/$branch" '$1 == s && $2 == r { f = 1 } END { exit !f }' || continue
        # The keepers' pushes are looked at again on each scan (taken() decides), so one a stopped keeper left is
        # taken again; the workflow's own are not looked at again.
        if grep -qx "$id" "$OURS"; then echo "$sha $branch"; continue; fi
        n=$(gh api "repos/$R/actions/runs/$id/jobs" --jq '[.jobs[] | select(.name=="ci" and .conclusion=="skipped")] | length' 2>/dev/null) || continue
        if [ "${n:-0}" -gt 0 ]; then echo "$id" >> "$OURS"; echo "$sha $branch"; else echo "$id" >> "$SEEN"; fi
    done
}

clean_simulators
say "in the loop, run $URL"
while :; do
    e=$(elapsed)
    if [ $relayed = no ] && [ "$e" -ge "$RELAY_AT" ]; then
        if start_relay; then relayed=yes; last_relay_look=$e; say "started the next keeper (after run $relay_after)"; fi
    fi
    if [ "$e" -ge "$STOP_AT" ]; then say "time is up, handing over"; break; fi
    if [ $relayed = yes ] && [ $((e - last_relay_look)) -ge 60 ]; then
        last_relay_look=$e
        next=$(successor_state)
        case $next in
            loop) say "the next keeper is in its loop, handing over"; break ;;
            waiting)
                [ "$relay_waiting_since" = 0 ] && relay_waiting_since=$e
                if [ $((e - relay_waiting_since)) -ge "$RELAY_WAIT" ]; then
                    say "the next keeper has waited $((e - relay_waiting_since)) s for a Mac: letting go of this one for it"; break
                fi ;;
            gone) say "the next keeper ended without getting a Mac: starting another"; relayed=no ;;
        esac
    fi
    heads=$(git ls-remote origin 'refs/heads/main' 'refs/heads/test/*' 2>/dev/null)
    if [ -n "$heads" ] && [ "$heads" != "$last_heads" ]; then
        last_heads=$heads
        hot_until=$((e + 240))
    fi
    # Just after a push its run takes a moment to finish: looked for every round for 4 minutes, else every 2.
    if [ -n "$last_heads" ] && { [ "$e" -lt "$hot_until" ] || [ $((e - last_scan)) -ge 120 ]; }; then
        last_scan=$e
        work=$(scan "$last_heads")
        if [ -n "$work" ]; then
            # A release before any tests, and one push at a time with a fresh look after each: a [quick] release waited
            # 12 minutes behind a test run taken first (1 December).
            { printf '%s\n' "$work" | awk '$2 == "main"'; printf '%s\n' "$work" | awk '$2 != "main"'; } > "$RUNNER_TEMP/keeper-work"
            did=no
            while read -r w_sha w_branch; do
                if process "$w_sha" "$w_branch" < /dev/null; then did=yes; break; fi
            done < "$RUNNER_TEMP/keeper-work"
            # After work, straight to the next look; with every push taken already, the usual wait.
            [ $did = yes ] && continue
        fi
    fi
    sleep 10
done
