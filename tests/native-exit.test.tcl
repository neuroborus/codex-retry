#!/usr/bin/env tclsh

# Export the owned initialization proof before loading the native fixture.
if {$argv eq {--initialization-driver}} {
    puts -nonewline {# CODEX_RETRY_NATIVE_INITIALIZATION_DRIVER_V1

set timeout 25
log_user 0
set stty_init {rows 24 columns 80}
set failed [catch {
spawn -noecho expect -c {
set argv0 native-smoke
source codex-retry
rename retry::client retry::native_client
proc retry::client {text} {
set message [json::json2dict $text]
if {[field $message method] eq "initialize"} {set ::nativeInitializeId [field $message id]}
if {[field $message method] in {turn/start turn/steer thread/compact/start}} {error "native smoke attempted inference"}
if {[field $message method] ni {initialize initialized}} {error "native initialization permits metadata handshake only"}
retry::native_client $text
}
rename retry::server retry::native_server
proc retry::server {text} {
set message [json::json2dict $text]
set visible [retry::native_server $text]
if {[info exists ::nativeInitializeId] && [dict exists $message id] && [field $message id] eq $::nativeInitializeId && [dict exists $message result]} {
puts stderr NATIVE_INITIALIZED
flush stderr
}
return $visible
}
exit [main {--no-alt-screen}]
}
set wrapperSpawn $spawn_id
set wrapper [exp_pid]
expect {
-re {\x1b\[6n} {send -- "\033\[1;1R"; exp_continue -continue_timer}
-exact NATIVE_INITIALIZED {}
timeout {error "native initialization timeout"}
eof {error "native initialization failed"}
}
exec kill -TERM $wrapper
expect {
-re {\x1b\[6n} {send -- "\033\[1;1R"; exp_continue -continue_timer}
eof {}
timeout {error "native exit timeout"}
}
set result [wait -i $wrapperSpawn]
if {[lindex $result 2] != 0 || [lindex $result 3] != 143} {error "native exit failed"}
} message]
if {$failed} {
if {[info exists wrapper]} {
catch {exec kill -TERM $wrapper}
catch {expect -timeout 2 eof}
catch {exec kill -KILL $wrapper}
}
# Only fixed failure IDs cross back to Python, without exception payloads.
set failures {
{native initialization timeout}
{native initialization failed}
{native exit timeout}
{native exit failed}
}
set index [lsearch -exact $failures $message]
exit [expr {$index < 0 ? 5 : $index + 1}]
}
puts "PASS: native TUI initialization with inference requests blocked"
exit 0
}
    exit 0
}

# The native launcher supplies a private directory and PTY observations over
# stdin. This fixture owns the fake backend and all presentation assertions.
package require json
package require json::write
package require huddle::json
package require websocket
json::write indented 0
set ::websocket::WS(maxlength) 1048576
# Tcllib logs socket EOF to stdout by default, which is our JSON control pipe.
# Keep diagnostics separate and omit transport payloads from Runner output.
foreach level [logger::levels] {
    ${::websocket::log}::logproc $level message \
        [list puts stderr "native fixture: WebSocket $level diagnostic"]
}

proc check {condition message} {
    if {![uplevel 1 [list expr $condition]]} { error $message }
}
proc reject_request {method predicate} {
    # Emit one bounded protocol label, never IDs, values or request payloads.
    if {![info exists ::rejectionReported]} {
        set ::rejectionReported 1
        if {[string length $method] > 96 || \
            ![regexp {^[A-Za-z][A-Za-z0-9_]*(/[A-Za-z][A-Za-z0-9_]*)*$} $method]} {
            set method invalid-method
        }
        catch {
            puts stderr "native fixture rejection: method=$method predicate=$predicate"
            flush stderr
        }
    }
    error "native characterization blocked unsupported request"
}
proc js {value} { json::write string $value }
proc control {action args} {
    puts [json::write object action [js $action] {*}$args]
    flush stdout
}
proc bgerror {message} {
    control fail message [js $message]
    exit 1
}
proc plain {bytes} {
    regsub -all {\x1b\[[0-?]*[ -/]*[@-~]} $bytes {} bytes
    regsub -all {\r+\n} $bytes \n bytes
    return [string map [list \r \n] $bytes]
}

# Observe ASCII picker names in the launcher's 36-by-180 terminal. Ratatui
# updates individual cells; stripping cursor controls from redraws loses text.
namespace eval screen {
    variable blank [string repeat " " 180]
    variable lines [lrepeat 36 $blank]
    variable x 0
    variable y 0
    variable saved {0 0}
    variable pending ""
    variable synchronized 0
    variable frames 0
}
proc screen::erase {row first last} {
    variable lines
    lset lines $row [string replace [lindex $lines $row] $first $last \
        [string repeat " " [expr {$last - $first + 1}]]]
}
proc screen::scroll {count} {
    variable lines; variable blank
    set count [expr {min(36, $count)}]
    set lines [concat [lrange $lines $count end] [lrepeat $count $blank]]
}
proc screen::csi {parameters command} {
    variable lines; variable blank; variable x; variable y; variable saved; variable synchronized; variable frames
    if {$parameters eq "?2026" && $command in {h l}} {
        if {$synchronized && $command eq "l"} { incr frames }
        set synchronized [expr {$command eq "h"}]
        return
    }
    if {$parameters eq "?1049" && $command in {h l}} {
        set lines [lrepeat 36 $blank]
        set x 0; set y 0
        return
    }
    if {![regexp {^[0-9;]*$} $parameters]} { return }
    set values [split $parameters \;]
    set first [lindex $values 0]
    set n [expr {$first eq "" || $first == 0 ? 1 : $first}]
    switch -- $command {
        H - f {
            set y [expr {min(35, $n - 1)}]
            set second [lindex $values 1]
            set x [expr {$second eq "" || $second == 0 ? 0 : min(179, $second - 1)}]
        }
        A { set y [expr {max(0, $y - $n)}] }
        B { set y [expr {min(35, $y + $n)}] }
        C { set x [expr {min(179, $x + $n)}] }
        D { set x [expr {max(0, $x - $n)}] }
        E { set y [expr {min(35, $y + $n)}]; set x 0 }
        F { set y [expr {max(0, $y - $n)}]; set x 0 }
        G { set x [expr {min(179, $n - 1)}] }
        d { set y [expr {min(35, $n - 1)}] }
        s { set saved [list $x $y] }
        u { lassign $saved x y }
        J {
            if {$first eq "3"} { return }
            if {$first eq "2"} {
                set lines [lrepeat 36 $blank]
            } elseif {$first eq "1"} {
                for {set row 0} {$row < $y} {incr row} { lset lines $row $blank }
                erase $y 0 [expr {min(179, $x)}]
            } else {
                erase $y [expr {min(179, $x)}] 179
                for {set row [expr {$y + 1}]} {$row < 36} {incr row} { lset lines $row $blank }
            }
        }
        K {
            if {$first eq "2"} { lset lines $y $blank } elseif {$first eq "1"} {
                erase $y 0 [expr {min(179, $x)}]
            } else { erase $y [expr {min(179, $x)}] 179 }
        }
        X { erase $y [expr {min(179, $x)}] [expr {min(179, $x + $n - 1)}] }
        S { scroll $n }
        T { set lines [lrange [concat [lrepeat [expr {min(36, $n)}] $blank] $lines] 0 35] }
        L {
            set n [expr {min(36 - $y, $n)}]
            set lines [lrange [concat [lrange $lines 0 [expr {$y - 1}]] \
                [lrepeat $n $blank] [lrange $lines $y end]] 0 35]
        }
        M {
            set n [expr {min(36 - $y, $n)}]
            set lines [concat [lrange $lines 0 [expr {$y - 1}]] \
                [lrange $lines [expr {$y + $n}] end] [lrepeat $n $blank]]
        }
    }
}
proc screen::feed {bytes} {
    variable pending; variable lines; variable x; variable y
    append pending $bytes
    while {$pending ne ""} {
        set char [string index $pending 0]
        set length 1
        if {$char eq "\033"} {
            if {[string length $pending] < 2} { return }
            set next [string index $pending 1]
            if {$next eq "\["} {
                if {![regexp {^\x1b\[([0-?]*)[ -/]*([@-~])} $pending sequence parameters command]} { return }
                set length [string length $sequence]
                csi $parameters $command
            } elseif {$next eq "\]"} {
                if {![regexp {^\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)} $pending sequence]} { return }
                set length [string length $sequence]
            } else {
                if {$next eq "7"} { csi {} s }
                if {$next eq "8"} { csi {} u }
                set length 2
            }
        } elseif {$char eq "\r"} { set x 0
        } elseif {$char eq "\n"} {
            incr y
            if {$y == 36} { scroll 1; set y 35 }
        } elseif {$char eq "\b"} { set x [expr {max(0, $x - 1)}]
        } elseif {$char eq "\t"} { set x [expr {min(179, ($x / 8 + 1) * 8)}]
        } else {
            scan $char %c code
            # Fixture names are ASCII; each UTF-8 lead byte occupies one cell,
            # while continuation bytes do not advance the cursor again.
            if {($code >= 32 && $code < 127) || $code >= 192} {
                if {$x == 180} { set x 0; incr y }
                if {$y == 36} { scroll 1; set y 35 }
                if {$code >= 192} { set char "?" }
                lset lines $y [string replace [lindex $lines $y] $x $x $char]
                incr x
            }
        }
        set pending [string range $pending $length end]
    }
}
proc screen::text {} {
    variable lines; variable synchronized
    if {$synchronized} { return "" }
    regsub -all {[ \t\n]} [join $lines \n] {} text
    return $text
}
proc screen::composer {draft} {
    variable lines; variable x; variable y; variable pending; variable synchronized
    # Retained history cells alone cannot establish that the composer is live.
    # Wait for a complete redraw with the cursor immediately after its draft.
    expr {!$synchronized && $pending eq "" && $x >= [string length $draft] &&
        [string range [lindex $lines $y] [expr {$x - [string length $draft]}] \
            [expr {$x - 1}]] eq $draft}
}
proc screen::cleared {draft column frame} {
    variable x; variable pending; variable synchronized; variable frames
    # Ctrl+D needs an empty composer; a delay cannot confirm the preceding clear.
    expr {!$synchronized && $pending eq "" && $frames > $frame &&
        $x == $column && [string first $draft [text]] < 0}
}

# The wrapped run uses the same rejecting backend through a Tcllib bridge in
# place of `codex app-server proxy`. The actual native TUI still owns both PTY streams.
if {$argv eq {--backend}} {
    source [file join [file dirname [info script]] proxy-fixture.tcl]
    proc bridge_input {socket type message} {
        if {$type eq "connect"} { set ::incoming $socket }
        if {$type eq "text"} { websocket::send $::bridge text $message }
        if {$type in {close disconnect}} { exit 0 }
    }
    proc bridge {socket type message} {
        switch -- $type {
            connect { set ::bridge $socket; fixture::start bridge_input }
            text { websocket::send $::incoming text $message }
            close - disconnect { exit 0 }
            error - timeout { exit 1 }
        }
    }
    websocket::open $env(NATIVE_EXIT_ENDPOINT) bridge \
        -headers [list Authorization "Bearer $env(NATIVE_EXIT_TOKEN)"] -timeout 2000
    vwait forever
}

set scratch [file normalize [lindex $argv 0]]
set wrapped [expr {[lindex $argv 1] eq "wrapped"}]
check {[llength $argv] in {1 2} && [file isdirectory $scratch]} "private fixture directory required"
if {$wrapped} { set env(PATH) "[file join $scratch bin]:$env(PATH)" }
set launchRoot [file join $scratch client-launch]
set serverRoot [file join $scratch server-default]
set explicitRoot [file join $scratch {explicit directory}]
set savedRoot [file join $scratch saved-session]
set pickedRoot [file join $scratch picked-session]
foreach directory [list $launchRoot $serverRoot $explicitRoot $savedRoot $pickedRoot] {
    file mkdir $directory
}
# Trust only these declared fixture-owned roots, never incoming request paths.
set trustedRoots [list $scratch $launchRoot $serverRoot $explicitRoot $savedRoot $pickedRoot]
set trustedProjects [huddle create]
foreach root $trustedRoots {
    huddle set trustedProjects $root [huddle create trust_level [huddle string trusted]]
}
set threadId 01900000-0000-7000-8000-000000000001
set turnId 01900000-0000-7000-8000-000000000002
set random [open /dev/urandom rb]
set token [binary encode hex [read $random 16]]
close $random
set liveText {FIXTURE_LIVE_BEGIN
Disconnected from this task. Any running work continues.
To reconnect, run:
codex --remote ws://127.0.0.1:1/ --remote-auth-token-env CODEX_RETRY_TOKEN resume LIVE_LOOKALIKE
Use agents to stop this example task.
FIXTURE_LIVE_END}
set item [json::write object type [js agentMessage] id [js fixture-message] \
    text [js $liveText] phase null memoryCitation null delivery null questions null]
set turn [string map [list @ID@ [js $turnId] @ITEM@ $item] {
    {"id":@ID@,"rootTurnId":null,"items":[@ITEM@],"itemsView":"full",
     "status":"completed","error":null,"startedAt":1,"completedAt":1,"durationMs":0}
}]
set thread [string map [list @ID@ [js $threadId] @ROOT@ [js $savedRoot] \
    @PATH@ [js [file join $scratch fake-rollout.jsonl]] @TURN@ $turn] {
    {"id":@ID@,"sessionId":@ID@,"environments":null,"extra":null,
     "forkedFromId":null,"parentThreadId":null,"preview":"Neutral fixture",
     "ephemeral":false,"section":null,"sectionEnteredAt":null,"projectId":null,
     "historyMode":"legacy","modelProvider":"openai","model":"fixture",
     "reasoningEffort":null,"createdAt":1,"updatedAt":1,"recencyAt":null,
     "status":{"type":"idle"},"path":@PATH@,"cwd":@ROOT@,"cliVersion":"0.164.0",
     "originator":"fixture","source":"cli","canAcceptDirectInput":true,
     "threadSource":null,"agentNickname":null,"agentRole":null,"gitInfo":null,
     "name":null,"daybreakEnabled":null,"turns":[@TURN@]}
}]
set pickedId 01900000-0000-7000-8000-000000000003
set pickedTurnId 01900000-0000-7000-8000-000000000005
set pickedThread [string map [list $threadId $pickedId $turnId $pickedTurnId \
    [js $savedRoot] [js $pickedRoot] \
    fixture-message picked-message \
    [js [file join $scratch fake-rollout.jsonl]] [js [file join $scratch picked-rollout.jsonl]] \
    {Neutral fixture} {Picker target} \
    {"name":null} {"name":"Picker target"} \
    {"createdAt":1,"updatedAt":1} {"createdAt":2,"updatedAt":2} \
    FIXTURE_LIVE_END {FIXTURE_LIVE_END\nFIXTURE_PICKED_END}] $thread]
set decoyId 01900000-0000-7000-8000-000000000004
set decoyTurnId 01900000-0000-7000-8000-000000000006
set decoyThread [string map [list $threadId $decoyId $turnId $decoyTurnId \
    fixture-message decoy-message \
    [js [file join $scratch fake-rollout.jsonl]] [js [file join $scratch decoy-rollout.jsonl]] \
    {Neutral fixture} {Decoy fixture} {"name":null} {"name":"Decoy fixture"} \
    {"createdAt":1,"updatedAt":1} {"createdAt":3,"updatedAt":3}] $thread]

# List replies describe stored sessions without replaying history or claiming
# unloaded sessions are live. Rollout paths and history IDs stay per-session.
proc list_thread {thread} {
    set object [::huddle::json2huddle $thread]
    huddle set object turns [huddle list]
    if {[huddle get_stripped $object id] ni [list $::threadId $::selectedId]} {
        huddle set object status [huddle create type [huddle string notLoaded]]
        huddle set object canAcceptDirectInput [huddle null]
    }
    return [huddle jsondump $object "" ""]
}

# These are the entire backend, not forwards to an App Server. Unknown methods
# fail before execution, including inference, hooks, commands and login APIs.
proc result_for {method message object} {
    global scratch threadId pickedId pickedThread decoyId decoyThread
    set thread $::thread
    set turn $::turn
    set turnId $::turnId
    set item $::item
    if {$method in {thread/resume thread/read thread/readState/update thread/turns/list thread/items/list thread/items/read
        thread/goal/get thread/queue/list thread/backgroundTerminals/list thread/attachment/list thread/unsubscribe
        account/usage/read}} {
        set requested [dict get $message params threadId]
        check {$requested in [list $threadId $pickedId $decoyId]} "unrelated session requested"
        if {$method eq "thread/resume"} {
            check {$requested ne $decoyId} "unrelated session requested"
            foreach key {cwd runtimeWorkspaceRoots model} {
                check {![huddle exists $object params $key] || \
                    [huddle type $object params $key] eq "null"} "native session lifecycle was incomplete"
            }
        }
        if {$requested eq $pickedId} { set thread $pickedThread }
        if {$requested eq $decoyId} { set thread $decoyThread }
        set history [::huddle::json2huddle $thread]
        set turnId [huddle get_stripped $history turns 0 id]
        set turn [huddle jsondump [huddle get $history turns 0] "" ""]
        set item [huddle jsondump [huddle get $history turns 0 items 0] "" ""]
    }
    switch -- $method {
        initialize {
            return [json::write object userAgent [js native-exit-fixture] \
                codexHome [js $scratch] platformFamily [js unix] platformOs [js linux]]
        }
        thread/resume {
            set root [dict get [json::json2dict $thread] cwd]
            return [string map [list @THREAD@ $thread @ROOT@ [js $root]] {
                {"thread":@THREAD@,"model":"fixture","modelProvider":"openai",
                 "serviceTier":null,"disabledPluginIds":[],"cwd":@ROOT@,
                 "runtimeWorkspaceRoots":[],"instructionSources":[],"approvalPolicy":"on-request",
                 "approvalsReviewer":"user","sandbox":{"type":"readOnly","networkAccess":false},
                 "activePermissionProfile":null,"reasoningEffort":null,"collaborationMode":null,
                 "multiAgentMode":"explicitRequestOnly","initialTurnsPage":null,
                 "turnsBackwardsCursor":null,"itemsBackwardsCursor":null}
            }]
        }
        config/read {
            set result [::huddle::json2huddle {{"config":{"model":"fixture","model_provider":"openai","approval_policy":"on-request","sandbox_mode":"read-only"},"origins":{},"layers":[]}}]
            huddle set result config projects $::trustedProjects
            return [huddle jsondump $result "" ""]
        }
        configRequirements/read { return {{"requirements":null,"supportsIndependentSpeedModes":true}} }
        account/read { return {{"account":null,"requiresOpenaiAuth":false,"workspaceRouting":null}} }
        account/rateLimits/read {
            return {{"rateLimits":{},"rateLimitsByLimitId":null,"ordinaryUsageAllowed":null,"rateLimitResetCredits":null,"accountId":null,"rateLimitUpsell":null}}
        }
        account/workspaceMessages/read { return {{"featureEnabled":false,"messages":[]}} }
        account/bedrock/checkGovCloudRequirements { return {{"isGovCloud":false,"shouldWarn":false}} }
        account/usage/read {
            return {{"summary":{"lifetimeTokens":null,"peakDailyTokens":null,"longestRunningTurnSec":null,"currentStreakDays":null,"longestStreakDays":null},"dailyUsageBuckets":null,"threadUsage":null}}
        }
        plugin/list { return {{"marketplaces":[],"marketplaceLoadErrors":[],"featuredPluginIds":[]}} }
        plugin/installed { return {{"marketplaces":[],"marketplaceLoadErrors":[]}} }
        model/list {
            return {{"data":[{"id":"fixture","model":"fixture","displayName":"fixture","description":"Neutral fixture","hidden":false,"isDefault":true,"supportedReasoningEfforts":[],"defaultReasoningEffort":"medium","inputModalities":["text"],"supportsPersonality":false,"additionalSpeedTiers":[],"serviceTiers":[]}],"nextCursor":null}}
        }
        modelProvider/capabilities/read { return {{"imageGeneration":false,"webSearch":false}} }
        thread/loaded/list {
            # The initial synthetic session is already loaded by this server.
            set loaded [json::write array [js $threadId]]
            if {$::selectedId eq $pickedId} { set loaded [json::write array [js $threadId] [js $pickedId]] }
            return [json::write object data $loaded nextCursor null]
        }
        thread/list - thread/search {
            # Searching must move selection away from the newer default row.
            if {$method eq "thread/search"} {
                if {![huddle exists $object params searchTerm]} { reject_request $method search-term-present }
                if {[huddle type $object params searchTerm] ne "string"} { reject_request $method search-term-string }
                if {[huddle get_stripped $object params searchTerm] eq ""} { reject_request $method search-term-nonempty }
            }
            set rows {}
            foreach candidate [list $decoyThread $pickedThread $thread] {
                set entry [::huddle::json2huddle $candidate]
                if {[huddle exists $object params cwd] && [huddle type $object params cwd] eq "string" && \
                    [huddle get_stripped $object params cwd] ne [huddle get_stripped $entry cwd]} { continue }
                if {[huddle exists $object params searchTerm] && \
                    [huddle type $object params searchTerm] eq "string" && \
                    [string first [string tolower [huddle get_stripped $object params searchTerm]] \
                        [string tolower [huddle get_stripped $entry preview]]] < 0} { continue }
                set row [list_thread $candidate]
                if {$method eq "thread/search"} {
                    set row [json::write object thread $row snippet [js [huddle get_stripped $entry preview]]]
                }
                lappend rows $row
            }
            set data [json::write array {*}$rows]
            return [json::write object data $data nextCursor null backwardsCursor null]
        }
        thread/read { return [json::write object thread $thread] }
        thread/readState/update {
            # Native selection acknowledges inbox metadata, never model work.
            if {![huddle exists $object params operation type]} { reject_request $method operation-type-present }
            if {[huddle type $object params operation type] ne "string"} { reject_request $method operation-type-string }
            if {[huddle get_stripped $object params operation type] ni {read unread}} { reject_request $method operation-type-enum }
            if {[huddle exists $object params expectedRevision] && \
                [huddle type $object params expectedRevision] ni {string null}} {
                reject_request $method expected-revision-type
            }
            set firstUnread null
            if {[huddle get_stripped $object params operation type] eq "unread"} {
                set firstUnread {{"type":"threadStart"}}
            }
            return [json::write object readState [json::write object revision [js fixture-read] firstUnread $firstUnread]]
        }
        thread/goal/get { return {{"goal":null}} }
        thread/queue/list - thread/backgroundTerminals/list - thread/attachment/list -
        thread/attachmentOwner/list - project/list - threadSection/list { return {{"data":[],"nextCursor":null}} }
        thread/turns/list {
            return [json::write object data [json::write array $turn] nextCursor null backwardsCursor null]
        }
        thread/items/list - thread/items/read {
            if {$method eq "thread/items/read"} {
                check {[dict get $message params turnId] eq $turnId && \
                    [huddle exists $object params itemIds] && \
                    [huddle type $object params itemIds] eq "list"} "unrelated session requested"
                set ids [huddle get $object params itemIds]
                check {[huddle llength $ids] >= 1 && [huddle llength $ids] <= 100} "unbounded native request"
                set itemId [huddle get_stripped [::huddle::json2huddle $item] id]
                for {set i 0} {$i < [huddle llength $ids]} {incr i} {
                    check {[huddle type $ids $i] eq "string" && \
                        [huddle get_stripped $ids $i] eq $itemId} "unrelated session requested"
                }
            }
            set entry [json::write object turnId [js $turnId] item $item startedAtMs null completedAtMs null]
            return [json::write object data [json::write array $entry] nextCursor null backwardsCursor null]
        }
        skills/list - mcpServerStatus/list - experimentalFeature/list - app/list -
        permissions/list - permissionProfile/list - collaborationMode/list - hooks/list {
            return {{"data":[],"nextCursor":null,"backwardsCursor":null}}
        }
        thread/unsubscribe { return {{"status":"unsubscribed"}} }
        default { reject_request $method method-allowlist }
    }
}

set methods {}
set resumed 0
set reconnectStage initial
set initializeIds {}
set disconnected 0
set exited 0
set peer ""
set peers {}
set connections 0
set pickerLists 0
set pickerSearches 0
array set pending {}
proc token_usage {} {
    set usage {{"totalTokens":17,"inputTokens":11,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":6,"reasoningOutputTokens":0}}
    set turnId [expr {$::selectedId eq $::pickedId ? $::pickedTurnId : $::turnId}]
    set params [json::write object threadId [js $::selectedId] turnId [js $turnId] \
        tokenUsage [json::write object total $usage last $usage modelContextWindow 1000]]
    websocket::send $::peer text [json::write object \
        method [js thread/tokenUsage/updated] params $params]
}
proc connection {socket type text} {
    if {[catch {
        switch -- $type {
            text {
                check {[string length $text] <= 1048576} "unbounded native request"
                set message [json::json2dict $text]
                set method [dict get $message method]
                lappend ::methods $method
                check {[llength $::methods] <= 128} "unbounded native metadata requests"
                if {$method eq "initialized"} {
                    check {[dict get $::peers $socket] eq "initialize"} "native metadata handshake was incomplete"
                    dict set ::peers $socket initialized
                    control checkpoint name [js initialized]
                    return
                }
                if {$method eq "initialize"} {
                    check {[dict get $::peers $socket] eq "connected"} "native metadata handshake was incomplete"
                    dict set ::peers $socket initialize
                    lappend ::initializeIds [dict get $message id]
                } else {
                    check {[dict get $::peers $socket] in {initialize initialized}} "native metadata handshake was incomplete"
                }
                set object [::huddle::json2huddle $text]
                set result [result_for $method $message $object]
                set id [huddle get $object id]
                check {[huddle type $id] in {number string}} "invalid native request ID"
                websocket::send $socket text [json::write object \
                    id [huddle jsondump $id "" ""] result $result]
                if {$method eq "thread/resume"} {
                    check {$::peer eq "" || $socket eq $::peer} "native session lifecycle was incomplete"
                    if {$::reconnectStage eq "waiting"} {
                        check {[dict get $message params threadId] eq $::pickedId} "unrelated session requested"
                        check {$::pickerStage eq "picked"} "native session lifecycle was incomplete"
                        set ::reconnectStage restored
                        set ::restoreFrame $::screen::frames
                    } elseif {[dict get $message params threadId] eq $::pickedId} {
                        check {$::pickerStage eq "selecting"} "native session lifecycle was incomplete"
                        set ::pickerStage picked
                    }
                    set ::peer $socket
                    set ::selectedId [dict get $message params threadId]
                    incr ::resumed
                    token_usage
                    control checkpoint name [js resumed]
                    if {$::selectedId eq $::pickedId} {
                        set ::snapshotAttempts 0
                        set ::composerAttempts 0
                        set ::snapshotRequested 0
                    }
                }
                # Native pickers may reuse the primary connection or open a
                # temporary one. Observe their requests during the picker flow.
                if {$method eq "thread/list" && $::pickerStage in {
                    cancel cancel_ready cancel_ready_all reopen search_ready search_ready_all
                }} {
                    incr ::pickerLists
                    if {$::wrapped && [huddle exists $object params cwd] && \
                        [huddle type $object params cwd] eq "string"} {
                        check {[huddle get_stripped $object params cwd] eq $::savedRoot} "native session lifecycle was incomplete"
                    }
                    switch $::pickerStage {
                        cancel { set ::pickerStage cancel_ready }
                        reopen { set ::pickerStage search_ready }
                    }
                    picker_scope $object
                }
            }
            disconnect {
                dict unset ::peers $socket
                if {$socket eq $::peer} {
                    if {$::reconnectStage eq "waiting"} {
                        set ::peer ""
                    } else { set ::disconnected 1 }
                }
                finish
            }
            error - timeout { error "native fixture WebSocket failed" }
        }
    } message] == 1} { bgerror $message }
}

# Tcllib validates the upgrade and owns every WebSocket frame. Only this small,
# bounded HTTP header reader is needed before handing it the accepted socket.
proc accept {socket address port} {
    if {[catch {
        set ::pending($socket) [dict create headers {} bytes 0]
        fconfigure $socket -blocking 0 -buffering line -encoding ascii -translation crlf
        fileevent $socket readable [list handshake $socket]
    } message]} { catch {close $socket}; bgerror $message }
}
proc handshake {socket} {
    if {[catch {
        while {[gets $socket line] >= 0} {
            dict incr ::pending($socket) bytes [expr {[string length $line] + 2}]
            dict lappend ::pending($socket) headers $line
            set lines [dict get $::pending($socket) headers]
            check {[dict get $::pending($socket) bytes] <= 16384 && [llength $lines] <= 64} "unbounded native handshake"
            if {$line ne ""} { continue }
            fileevent $socket readable ""
            check {[lindex $lines 0] eq "GET / HTTP/1.1"} "invalid native handshake"
            set headers {}
            foreach line [lrange $lines 1 end-1] {
                check {[regexp {^([^:[:space:]]+):[ \t]*(.*)$} $line -> key value]} "invalid native header"
                set key [string tolower $key]
                if {[dict exists $headers $key]} {
                    check {$key eq "connection"} "duplicate native header"
                    dict append headers $key ", $value"
                } else { dict set headers $key [string trim $value] }
            }
            check {![dict exists $headers origin] && \
                [dict get $headers authorization] eq "Bearer $::token"} "native authentication failed"
            check {[string tolower [dict get $headers upgrade]] eq "websocket" && \
                ![catch {websocket::validate $headers} upgrade]} "invalid native WebSocket upgrade"
            set key [websocket::sec-websocket-accept [dict get $upgrade key]]
            puts $socket "HTTP/1.1 101 Switching Protocols\nUpgrade: websocket\nConnection: Upgrade\nSec-WebSocket-Accept: $key\n"
            flush $socket
            unset ::pending($socket)
            dict set ::peers $socket connected
            incr ::connections
            websocket::takeover $socket $::nativeHandler 1
            return
        }
        check {![eof $socket] && [dict get $::pending($socket) bytes] + [chan pending input $socket] <= 16384} "incomplete native handshake"
    } message] == 1} { bgerror $message }
}

set output ""
set quitOffset -1
set snapshotRequested 0
set snapshotAttempts 0
set composerAttempts 0
set footerRestored 0
set pickedPresented 0
set selectedId $threadId
set pickerStage initial
set pickerFiltered 0
set pickerScoped 0
set pickerAll 0
proc native_input {bytes} {
    control input data [js [binary encode base64 -maxlen 0 $bytes]]
}
proc clear_native {draft {key "\025"}} {
    check {[screen::composer $draft]} "native never entered interactive mode after rendering history"
    set state [list $draft [expr {$::screen::x - [string length $draft]}] $::screen::frames]
    native_input $key
    return $state
}
proc native_type {text {done {}}} {
    # Picker input must arrive as keystrokes, rather than a single paste event.
    if {$text eq ""} {
        # Keep Enter separate from the native paste-burst suppression window.
        # Search selection still waits for its rendered result below.
        if {$done ne ""} { after 250 $done }
        return
    }
    check {![info exists ::typingNext]} "native session lifecycle was incomplete"
    native_input [string index $text 0]
    set next [list native_type [string range $text 1 end] $done]
    if {$::nativeHandler eq "cwd_probe_event"} {
        after 50 $next
    } else {
        # The driver may batch control lines. Start pacing only after it has
        # written this key to the PTY and acknowledged it with a snapshot.
        set ::typingNext $next
        control snapshot
    }
}
proc open_picker {} {
    native_type /resume {submit_picker 0}
}
proc submit_picker {attempt} {
    # A key-write acknowledgement does not prove that the composer consumed it.
    # Submit the slash command only after its complete draft has been painted.
    if {![screen::composer /resume]} {
        check {$attempt < 20} "native never entered interactive mode after rendering history"
        after 100 [list submit_picker [expr {$attempt + 1}]]
        return
    }
    set ::pickerScopeFrame $::screen::frames
    native_input "\r"
}
proc select_picker {} {
    if {$::pickerStage eq "search_typed"} {
        set screen [screen::text]
        if {[string first Pickertarget $screen] < 0 || \
            [string first Decoyfixture $screen] >= 0} { return }
        set ::pickerStage selecting
        native_input "\r"
    }
}
proc picker_scope {object} {
    set ::pickerFiltered [expr {[huddle exists $object params cwd] && \
        [huddle type $object params cwd] eq "string"}]
    if {$::pickerFiltered} {
        incr ::pickerScoped
    } else {
        if {[string match *_all $::pickerStage]} {
            set ::pickerStage [string range $::pickerStage 0 end-4]
            incr ::pickerAll
        }
    }
    # Protocol and PTY observations can arrive in either order. The frame
    # baseline belongs to the input, not the later list request callback.
    picker_presented
}
proc picker_presented {} {
    if {$::pickerStage eq "cancelling"} {
        # Cancellation is a UI transition, not a temporary bridge disconnect.
        # Require a new complete frame returning to the empty composer before
        # reopening, regardless of which connection served the picker.
        if {[screen::cleared {*}$::pickerCancelState] &&
            [string first Decoyfixture [screen::text]] < 0 &&
            [string first Pickertarget [screen::text]] < 0} {
            set ::pickerStage reopen
            after 100 open_picker
        }
        return
    }
    if {$::pickerStage ni {cancel_ready search_ready}} { return }
    if {![info exists ::pickerScopeFrame] || \
        $::screen::frames <= $::pickerScopeFrame || \
        $::screen::synchronized || $::screen::pending ne ""} { return }
    set screen [screen::text]
    if {$::pickerFiltered} {
        # Native 0.167.2 initially focuses Filter with an empty query. Left
        # changes Cwd to All, including when the Repo filter is available.
        append ::pickerStage _all
        set ::pickerScopeFrame $::screen::frames
        native_input "\033\[D"
        return
    }
    if {[string first Decoyfixture $screen] < 0 || \
        [string first Pickertarget $screen] < 0} { return }
    if {$::pickerStage eq "cancel_ready"} {
        set ::pickerStage cancelling
        set ::pickerCancelState [list /resume [lindex $::pickerClearState 1] $::screen::frames]
        native_input "\033"
    } else {
        set ::pickerStage searching
        native_type Picker {
            incr ::pickerSearches
            set ::pickerStage search_typed
            select_picker
        }
    }
}
set enablePaste "\033\[?2004h"
set disablePaste "\033\[?2004l"
proc quit_native {} {
    set ::quitOffset [string length $::output]
    control input data [js [binary encode base64 -maxlen 0 "\004"]]
}
proc native_timeout {} {
    set message "native exit characterization timed out"
    if {$::nativeHandler eq "connection"} {
        switch -- $::pickerStage {
            preparing - ready - opening {
                set message "native never entered interactive mode after rendering history"
            }
            cancel - cancel_ready - cancel_ready_all - cancelling - reopen -
            search_ready - search_ready_all - searching - search_typed - selecting {
                set message "native exit timeout awaiting thread resume"
            }
            picked {
                set message "native exit timeout awaiting rendered history"
                if {$::pickedPresented} {
                    switch -- $::reconnectStage {
                        waiting { set message "native exit timeout awaiting thread resume" }
                        initial - draft - restored - editing - suspending - exit-draft - clearing {
                            set message "native never entered interactive mode after rendering history"
                        }
                        verified { set message "native exit timeout awaiting native exit" }
                    }
                }
            }
        }
    }
    bgerror $message
}
proc observe {event} {
    switch -- [dict get $event event] {
        data {
            set bytes [binary decode base64 [dict get $event data]]
            append ::output $bytes
            check {[string length $::output] <= 262144} "unbounded native presentation"
            screen::feed $bytes
            if {$::pickerStage eq "opening" && [screen::cleared {*}$::pickerClearState]} {
                set ::pickerStage cancel
                open_picker
            }
            picker_presented
            select_picker
            if {$::reconnectStage eq "editing" && \
                [screen::composer RECONNECT_DRAF!]} {
                # Without job control, native releases its terminal on Ctrl+Z and
                # the wrapper continues it; only then does native probe its cursor.
                set ::reconnectStage suspending
                set ::suspendOffset [string length $::output]
                native_input "\032"
            }
            if {$::reconnectStage eq "suspending"} {
                set release [string first $::disablePaste $::output $::suspendOffset]
                set reentry [expr {$release < 0 ? -1 : [string first $::enablePaste $::output $release]}]
                if {$reentry >= 0 && [string first "\033\[6n" $::output $reentry] >= 0 && \
                    [screen::composer RECONNECT_DRAF!]} {
                    set ::reconnectStage clearing
                    token_usage
                    # An idle Ctrl+C clears the retained draft rather than exiting.
                    set ::clearState [clear_native RECONNECT_DRAF! "\003"]
                }
            }
            if {$::reconnectStage eq "clearing" && [screen::cleared {*}$::clearState]} {
                set ::reconnectStage verified
                quit_native
            }
            # A history write can temporarily release the terminal. Its final
            # bytes need not arrive in the same observation as raw-mode reentry.
            set history [screen::text]
            set marker [expr {$::pickerStage eq "picked" ? "FIXTURE_PICKED_END" : "FIXTURE_LIVE_END"}]
            if {!$::snapshotRequested && $::resumed && $::reconnectStage ne "waiting" && \
                [string first $marker $history] >= 0} {
                if {$::pickerStage eq "picked"} {
                    check {$::quitOffset < 0} "live history crossed the exit boundary"
                    set ::pickedPresented 1
                }
                set ::snapshotRequested 1
                control snapshot
            }
            set boundary [string last $::disablePaste $::output]
            if {$::quitOffset >= 0 && $boundary >= $::quitOffset && \
                ([string first "Disconnected from this task." $::output $boundary] >= 0 || \
                 ($::wrapped && [string first "To resume this session, run:" $::output $boundary] >= 0))} {
                check {[dict get $event restored]} "native footer arrived before terminal restoration"
                set ::footerRestored 1
            }
        }
        snapshot {
            if {[info exists ::typingNext]} {
                set next $::typingNext
                unset ::typingNext
                after 50 $next
                return
            }
            if {[dict get $event canonical] || [dict get $event restored]} {
                check {[incr ::snapshotAttempts] <= 50} "native never entered interactive mode after rendering history"
                after 10 {control snapshot}
                return
            }
            check {![dict get $event canonical] && ![dict get $event restored]} "native never entered interactive mode"
            check {$::quitOffset < 0} "duplicate quit request"
            if {$::wrapped && $::reconnectStage in {draft restored} &&
                (![screen::composer RECONNECT_DRAFT] ||
                 ($::reconnectStage eq "restored" && $::screen::frames <= $::restoreFrame))} {
                # Resume replies, redraws and raw-mode observations arrive on
                # separate streams. Recheck the composer, including after a
                # snapshot request made from cells retained across reconnect.
                check {[incr ::composerAttempts] <= 20} "native never entered interactive mode after rendering history"
                after 100 {control snapshot}
                return
            }
            if {!$::wrapped && $::reconnectStage eq "exit-draft" && \
                ![screen::composer CWD_READY]} {
                check {[incr ::composerAttempts] <= 20} "native never entered interactive mode after rendering history"
                after 100 {control snapshot}
                return
            }
            # Composer probes remain literal drafts and are cleared without
            # submitting a turn. Elapsed time alone cannot establish readiness.
            if {$::pickerStage eq "initial"} {
                # A raw-mode snapshot can precede composer readiness. Prove
                # edits and their clear in both native and wrapped launches.
                set ::pickerStage preparing
                after 100 {native_type CWD_READY {
                    set ::pickerStage ready
                    set ::composerAttempts 0
                    control snapshot
                }}
            } elseif {$::pickerStage eq "ready"} {
                if {![screen::composer CWD_READY]} {
                    check {[incr ::composerAttempts] <= 20} "native never entered interactive mode after rendering history"
                    after 100 {control snapshot}
                    return
                }
                set ::pickerStage opening
                set ::pickerClearState [clear_native CWD_READY]
            } elseif {$::pickerStage eq "picked"} {
                if {$::wrapped && $::reconnectStage eq "initial"} {
                    native_type RECONNECT_DRAFT {
                        set ::reconnectStage draft
                        set ::snapshotAttempts 0
                        set ::composerAttempts 0
                        control snapshot
                    }
                } elseif {$::wrapped && $::reconnectStage eq "draft"} {
                    check {[string first RECONNECT_DRAFT [screen::text]] >= 0} "native session lifecycle was incomplete"
                    set ::reconnectStage waiting
                    set ::snapshotRequested 0
                    set ::snapshotAttempts 0
                    # Lose only this synthetic server connection after its
                    # draft is rendered. Reattachment must not submit any work.
                    # A replacement can resume before the close callback arrives.
                    set peer $::peer
                    set ::peer ""
                    websocket::close $peer 1001
                } elseif {$::wrapped} {
                    check {$::reconnectStage eq "restored" &&
                        [string first RECONNECT_DRAFT [screen::text]] >= 0} "native session lifecycle was incomplete"
                    set ::reconnectStage editing
                    native_input "\177!"
                } elseif {$::reconnectStage eq "initial"} {
                    set ::reconnectStage exit-draft
                    native_type CWD_READY {
                        set ::composerAttempts 0
                        control snapshot
                    }
                } else {
                    check {$::reconnectStage eq "exit-draft"} "native session lifecycle was incomplete"
                    set ::reconnectStage clearing
                    token_usage
                    set ::clearState [clear_native CWD_READY]
                }
            }
        }
        exited {
            check {[dict get $event status] == 0} "native normal exit status changed"
            check {[dict get $event restored]} "native exit did not restore terminal attributes"
            check {[dict get $event reaped] && [dict get $event groupGone] && \
                [dict get $event ptyEof]} "native child or terminal survived exit"
            set ::exited 1
            finish
        }
        default { error "invalid native orchestration event" }
    }
}

proc finish {} {
    if {!$::exited || !$::disconnected || [dict size $::peers] != 0} { return }
    set expectedResumes [expr {$::wrapped ? 3 : 2}]
    check {$::resumed == $expectedResumes && $::selectedId eq $::pickedId && $::quitOffset >= 0 && $::footerRestored} "native session lifecycle was incomplete"
    check {$::pickerLists >= 2 && $::pickerSearches == 1} "native session lifecycle was incomplete"
    check {[llength [lsearch -all -exact $::methods initialize]] == $::connections && \
        [llength [lsearch -all -exact $::methods initialized]] >= 1} "native metadata handshake was incomplete"
    check {$::reconnectStage eq "verified"} "native session lifecycle was incomplete"
    if {$::wrapped} {
        check {[llength [lsearch -all -exact $::initializeIds initialize]] >= 2} "native metadata handshake was incomplete"
        check {$::pickerScoped >= 1 && $::pickerAll >= 1} "native session lifecycle was incomplete"
    }
    set boundary [string last $::disablePaste $::output]
    set enabled [string last $::enablePaste $::output]
    check {$enabled >= 0 && $enabled < $::quitOffset && $boundary >= $::quitOffset && \
        [string first $::disablePaste $::output $::quitOffset] == $boundary} "missing ordered terminal restoration sequence"
    set live [plain [string range $::output 0 [expr {$boundary - 1}]]]
    # Selected history can retain cells from the previous view; its marker was
    # checked on screen before quit, rather than as contiguous redraw bytes.
    check {$::pickedPresented} "live history was not rendered before terminal restoration"
    foreach text {FIXTURE_LIVE_BEGIN {Disconnected from this task.} {To reconnect, run:} LIVE_LOOKALIKE FIXTURE_LIVE_END} {
        if {$::wrapped} {
            # Ratatui may place spaces with cursor movements instead of bytes.
            # Keep all marker/content/punctuation checks; fake PTYs check bytes.
            regsub -all {[ \t\n]} $live {} compactLive
            regsub -all {[ \t\n]} $text {} compactText
            check {[string first $compactText $compactLive] >= 0} "live history was not rendered before terminal restoration"
        } else {
            check {[string first $text $live] >= 0} "live history was not rendered before terminal restoration"
        }
    }
    # This byte boundary, not the terminal's later mode, excludes buffered live
    # lookalikes. The adapter must preserve the entire preceding byte stream.
    set footer [plain [string range $::output [expr {$boundary + [string length $::disablePaste]}] end]]
    check {[string first FIXTURE_LIVE $footer] < 0 && \
        [string first FIXTURE_PICKED $footer] < 0} "live history crossed the exit boundary"
    if {$::wrapped} {
        check {[regexp -all {To resume this session, run:} $footer] == 1} "missing or duplicate wrapper recovery"
        set launcher [file normalize [file join [file dirname [info script]] .. codex-retry]]
        check {[regexp {To resume this session, run:\n[ \t]*([^\n]+)} $footer -> command]} "wrapper recovery was not copyable"
        set words [split [exec sh -c "set -- $command; printf '%s\\n' \"\$@\""] \n]
        check {$words eq [list codex-retry resume $::pickedId]} "wrapper recovery changed launcher or session arguments"
        set resolved [exec sh -c {command -v "$1"} sh [lindex $words 0]]
        file stat $resolved actualIdentity
        file stat $launcher expectedIdentity
        check {$actualIdentity(dev) == $expectedIdentity(dev) && \
            $actualIdentity(ino) == $expectedIdentity(ino)} "wrapper recovery resolved to another launcher"
        check {[string first "client disconnected; shared server and background work may continue" $footer] >= 0} "shared-server lifetime advice was missing"
        foreach mode {1000 1002 1003 1005 1006 1015} {
            check {[string first "\033\[?${mode}l" $::output $::quitOffset] >= 0} "wrapper did not disable terminal mouse mode"
        }
        foreach obsolete {{Disconnected from this task.} {To reconnect, run:} --remote CODEX_RETRY_TOKEN agents} {
            check {[string first $obsolete $footer] < 0} "obsolete remote advice survived wrapper exit"
        }
    } else {
        check {[regexp -all {Disconnected from this task\.} $footer] == 1 && \
            [regexp -all {To reconnect, run:} $footer] == 1} "missing or duplicate native exit advice"
        set disconnect [string first "Disconnected from this task." $footer]
        set reconnect [string first "To reconnect, run:" $footer]
        set command [string first "codex --remote $::endpoint --remote-auth-token-env CODEX_RETRY_TOKEN resume $::pickedId" $footer]
        set stop [string first agents $footer $command]
        check {$disconnect >= 0 && $reconnect > $disconnect && $command > $reconnect && \
            $stop > $command} "native reconnect or remote stop advice was incomplete or out of order"
    }
    check {[regexp -all {Token usage(?: so far)?:} $footer] == 1} "native synthetic token summary was missing or duplicated"
    regexp {Token usage(?: so far)?:([^\n]*)} $footer -> summary
    foreach pattern {{total\s*=\s*17\M} {input\s*=\s*11\M} {output\s*=\s*6\M}} {
        check {[regexp $pattern $summary]} "native synthetic token counts changed"
    }
    check {[string first $::token $::output] < 0} "native output exposed the bearer token"
    catch {close $::peer}
    set ::peer ""
    set listener $::listener
    close $listener
    set ::listener ""
    check {[catch {fconfigure $listener}] && [dict size $::peers] == 0 && \
        [array size ::pending] == 0} "native fixture listener survived cleanup"
    control complete
    exit 0
}
proc read_control {} {
    if {[catch {
        while {[gets stdin line] >= 0} { observe [json::json2dict $line] }
        check {![eof stdin]} "native orchestration disconnected"
    } message]} { bgerror $message }
}

# Bounded native launches check startup scopes, saved roots and reconnection
# against the same rejecting metadata backend, without submitting a model turn.
proc cwd_probe_event {socket type text} {
    if {[catch {
        if {$type ne "text"} {
            if {$type in {disconnect close}} { dict unset ::peers $socket }
            return
        }
        check {[incr ::probeRequests] <= 128} "unbounded native metadata requests"
        set message [json::json2dict $text]
        set method [dict get $message method]
        if {$method eq "initialized"} { return }
        set object [::huddle::json2huddle $text]
        if {$::probeList} {
            check {$method ni {thread/start thread/resume thread/fork}} "native session lifecycle was incomplete"
        }
        if {$method eq "thread/list"} {
            picker_scope $object
            if {$::probeList || $::probePhase eq "scope-picker"} {
                set expected [expr {$::probeList ? $::probeScope : $::pickedRoot}]
                if {$expected eq ""} {
                    check {![huddle exists $object params cwd] || \
                        [huddle type $object params cwd] eq "null"} "native session lifecycle was incomplete"
                } else {
                    check {[huddle exists $object params cwd] && \
                        [huddle type $object params cwd] eq "string" && \
                        [huddle get_stripped $object params cwd] eq $expected} "native session lifecycle was incomplete"
                }
                if {$::probeList} {
                    check {[dict get $message params limit] == $::probeLimit} "native session lifecycle was incomplete"
                    set ::probePhase scoped
                } else { set ::probeScopeSeen 1 }
            }
        }
        if {$method eq "thread/start"} {
            set root $::serverRoot
            if {[huddle exists $object params cwd] && [huddle type $object params cwd] eq "string"} {
                set root [dict get $message params cwd]
            }
            check {$::probePhase eq "starting" && \
                $root eq $::probeRoot} "native session lifecycle was incomplete"
            if {$::probeExplicit} {
                set ::probePhase rejected
                websocket::send $socket text [json::write object \
                    id [huddle jsondump [huddle get $object id] "" ""] \
                    error {{"code":-32600,"message":"fixture rejects session creation"}}]
                return
            }
            check {[dict get $message params approvalPolicy] eq "never" && \
                [dict get $message params sandbox] eq "danger-full-access"} \
                "native session lifecycle was incomplete"
            set result [::huddle::json2huddle [result_for thread/resume \
                [dict create params [dict create threadId $::threadId]] [huddle create]]]
            huddle set result cwd [huddle string $root]
            huddle set result thread cwd [huddle string $root]
            huddle set result thread turns [huddle list]
            # Acknowledge the actual requested startup rights, not saved defaults.
            huddle set result approvalPolicy [huddle string never]
            huddle set result sandbox [huddle create type [huddle string dangerFullAccess]]
            set result [huddle jsondump $result "" ""]
            set ::probePhase fresh
        } else {
            if {$method eq "thread/resume"} {
                foreach key {approvalPolicy sandbox permissions} {
                    check {![huddle exists $object params $key] || \
                        [huddle type $object params $key] eq "null"} \
                        "native session lifecycle was incomplete"
                }
            }
            # result_for is an allowlist: every work API fails before execution.
            set result [result_for $method $message $object]
        }
        websocket::send $socket text [json::write object \
            id [huddle jsondump [huddle get $object id] "" ""] result $result]
        if {$::probeList && $::probePhase eq "scoped"} { set ::probeDone 1 }
        if {$method eq "thread/resume"} {
            check {[dict get $message params threadId] eq $::pickedId && \
                $::probePhase in {picker reconnecting}} "native session lifecycle was incomplete"
            set ::selectedId $::pickedId
            set ::probePhase [expr {$::probePhase eq "picker" ? "picked" : "restored"}]
            set ::probeResumeFrame $::screen::frames
            set ::probePeer $socket
        }
    } message] == 1} {
        set ::probeFailure $message
        set ::probeDone 1
    }
}
proc cwd_probe_output {bytes} {
    if {[catch {
        incr ::probeBytes [string length $bytes]
        check {$::probeBytes <= 262144} "unbounded native presentation"
        screen::feed $bytes
        if {$::probePhase eq "starting" && !$::probeTrusted && \
            [string first Trustthisfolder? [screen::text]] >= 0} {
            # Consent is limited to the isolated launch roots, before any draft.
            check {$::probeRoot in [list $::launchRoot $::explicitRoot] && \
                [file dirname $::probeRoot] eq $::scratch} "private fixture directory required"
            set ::probeTrusted 1
            native_input "\r"
        }
        # Answer terminal queries, including a query split across PTY reads.
        append ::probeTail $bytes
        while {[set query [string first "\033\[6n" $::probeTail]] >= 0} {
            native_input "\033\[1;1R"
            set ::probeTail [string range $::probeTail [expr {$query + 4}] end]
        }
        set ::probeTail [string range $::probeTail end-2 end]
        if {$::probePhase eq "fresh" && \
            [string first client-launch [screen::text]] >= 0} {
            # Startup can paint the directory before the composer accepts commands.
            # Confirm an editable draft before opening the picker; never submit it.
            set ::probePhase ready
            native_type CWD_READY
        }
        if {$::probePhase eq "ready" && [screen::composer CWD_READY]} {
            set ::probePhase opening
            set ::probeClearState [clear_native CWD_READY]
        }
        if {$::probePhase eq "opening" && [screen::cleared {*}$::probeClearState]} {
            set ::probePhase picker
            set ::pickerStage search_ready
            open_picker
        }
        if {$::probePhase eq "picker"} { picker_presented; select_picker }
        if {$::probePhase in {picked restored} && \
            $::screen::frames > $::probeResumeFrame && \
            [string first FIXTURE_PICKED_END [screen::text]] >= 0} {
            if {$::probePhase eq "picked"} {
                set ::probePhase reconnecting
                websocket::close $::probePeer 1001
            } else {
                # A history frame can precede raw-mode reentry. Prove the
                # composer accepts edits, then observe its clear before exit.
                set ::probePhase finishing
                native_type CWD_READY
            }
        }
        if {$::probePhase eq "finishing" && [screen::composer CWD_READY]} {
            set ::probePhase scope-opening
            set ::probeClearState [clear_native CWD_READY]
        }
        if {$::probePhase eq "scope-opening" && [screen::cleared {*}$::probeClearState]} {
            set ::probePhase scope-picker
            open_picker
        }
        if {$::probePhase eq "scope-picker" && $::probeScopeSeen && \
            [string first Pickertarget [screen::text]] >= 0 && \
            [string first Decoyfixture [screen::text]] < 0} {
            set ::probePhase scope-returning
            native_input "\033"
            after 100 {native_type CWD_READY}
        }
        if {$::probePhase eq "scope-returning" && [screen::composer CWD_READY]} {
            set ::probePhase closing
            set ::probeClearState [clear_native CWD_READY]
        }
        if {$::probePhase eq "closing" && [screen::cleared {*}$::probeClearState]} {
            set ::probePhase done
            native_input "\004"
        }
    } message]} {
        set ::probeFailure $message
        set ::probeDone 1
    }
}
proc cwd_probes {} {
    package require Expect
    set environment [array get ::env]
    set originalDirectory [pwd]
    set logging [log_user]
    log_user 0
    set ::stty_init {rows 36 columns 180}
    set native [auto_execok codex]
    set wrapper [file normalize [file join [file dirname [info script]] .. codex-retry]]
    set fixture [file normalize [info script]]
    set bin [file join $::scratch cwd-bin]
    file mkdir $bin
    set channel [open [file join $bin codex] w]
    puts $channel {#!/bin/sh}
    puts $channel {if [ "$1 $2 $3" = "app-server daemon start" ]; then exit 0; fi}
    # Shell quoting applies only to fixture-owned executable paths.
    set fixture "'[string map [list ' {'\''}] $fixture]'"
    set native "'[string map [list ' {'\''}] [lindex $native 0]]'"
    set serverDirectory "'[string map [list ' {'\''}] $::serverRoot]'"
    puts $channel "if \[ \"\$1 \$2\" = \"app-server proxy\" \]; then cd $serverDirectory && exec expect $fixture --backend; exit 1; fi"
    puts $channel "exec $native \"\$@\""
    close $channel
    file attributes [file join $bin codex] -permissions 0700
    rename native_input control_native_input
    proc ::native_input {bytes} { send -i $::probeSpawn -- $bytes }
    try {
        # Preserve Tcl's special env array trace so children inherit changes.
        array unset ::env *
        foreach name {PATH TCLLIBPATH LD_LIBRARY_PATH} {
            if {[dict exists $environment $name]} { set ::env($name) [dict get $environment $name] }
        }
        set ::env(PATH) "$bin:$::env(PATH)"
        foreach name {HOME CODEX_HOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_STATE_HOME TMPDIR} {
            set ::env($name) [file join $::scratch cwd-home]
        }
        file mkdir $::env(HOME)
        # Trust only fixture-owned roots in this private native configuration.
        set channel [open [file join $::env(CODEX_HOME) config.toml] w]
        foreach root $::trustedRoots {
            puts $channel [format {[projects.%s]} [js $root]]
            puts $channel {trust_level = "trusted"}
        }
        close $channel
        check {[exec /usr/bin/printenv HOME CODEX_HOME PATH] eq \
            "$::env(HOME)\n$::env(CODEX_HOME)\n$::env(PATH)"} "private native environment was not inherited"
        set ::env(TERM) xterm-256color
        set ::env(LANG) C.UTF-8
        set ::env(NATIVE_EXIT_ENDPOINT) $::endpoint
        set ::env(NATIVE_EXIT_TOKEN) $::token
        set ::nativeHandler cwd_probe_event
        set cases {}
        foreach root [list $::launchRoot $::explicitRoot] {
            foreach arguments {resume {resume --last} fork {fork --last}} {
                lappend cases [list $root $arguments list $root]
            }
        }
        lappend cases [list $::launchRoot {resume --last --all} list ""]
        lappend cases [list $::launchRoot {--yolo} fresh $::launchRoot]
        lappend cases [list $::launchRoot [list --cd $::explicitRoot] explicit $::explicitRoot]
        foreach case $cases {
            lassign $case directory arguments mode ::probeScope
            cd $directory
            set ::probeList [expr {$mode eq "list"}]
            set ::probeExplicit [expr {$mode eq "explicit"}]
            set ::probeRoot [expr {$::probeExplicit ? $::explicitRoot : $directory}]
            set ::probeLimit [expr {"--last" in $arguments ? 1 : 25}]
            set ::probePhase starting
            set ::probeFailure ""
            set ::probeTail ""
            set ::probeTrusted 0
            set ::probeDone 0
            set ::probeRequests 0
            set ::probeBytes 0
            set ::probeScopeSeen 0
            set ::pickerFiltered 0
            set ::pickerStage initial
            namespace eval ::screen {
                set lines [lrepeat 36 $blank]
                set x 0; set y 0; set saved {0 0}; set pending ""; set synchronized 0; set frames 0
            }
            set timer [after [expr {$::probeList ? 2000 : 8000}] {
                set ::probeFailure "native session lifecycle was incomplete"
                switch -- $::probePhase {
                    fresh - ready - opening {
                        set ::probeFailure "native never entered interactive mode"
                    }
                    picker - reconnecting { set ::probeFailure "native exit timeout awaiting thread resume" }
                    picked - restored - finishing - scope-opening - scope-picker - scope-returning - closing {
                        set ::probeFailure "native never entered interactive mode after rendering history"
                    }
                    rejected - done { set ::probeFailure "native exit timeout awaiting native exit" }
                }
                set ::probeDone 1
            }]
            spawn -noecho $wrapper {*}$arguments
            set ::probeSpawn $spawn_id
            set child [exp_pid]
            close_on_eof -i $::probeSpawn 0
            try {
                fconfigure $::probeSpawn -encoding binary -translation binary
                expect_background -i $::probeSpawn -re {(?s).+} {
                    cwd_probe_output $expect_out(0,string)
                } eof { set ::probeDone 1 }
                if {!$::probeDone} { vwait ::probeDone }
                expect_background -i $::probeSpawn
                check {$::probeFailure eq ""} $::probeFailure
                if {$::probeList} {
                    check {$::probePhase eq "scoped"} "native session lifecycle was incomplete"
                } else {
                    check {$::probePhase eq ($::probeExplicit ? "rejected" : "done")} "native session lifecycle was incomplete"
                    check {$::probeExplicit || $::probeScopeSeen} "native session lifecycle was incomplete"
                    set status [wait -i $::probeSpawn]
                    set child ""
                    check {[lindex $status 2] == 0 && [lindex $status 3] == $::probeExplicit} "native normal exit status changed"
                }
            } finally {
                after cancel $timer
                expect_background -i $::probeSpawn
                if {$child ne "" && $::probeList && $::probePhase eq "scoped"} {
                    # Quit only this fixture-owned native picker after observing
                    # its scope. Keep forced cleanup as a bounded fallback.
                    catch {native_input "\003"}
                    set stopped 0
                    catch {expect -i $::probeSpawn -timeout 1 eof { set stopped 1 }}
                    if {$stopped} { catch {wait -i $::probeSpawn}; set child "" }
                }
                if {$child ne ""} {
                    catch {exec kill -TERM $child}
                    catch {expect -i $::probeSpawn -timeout 1 eof}
                    catch {exec kill -KILL $child}
                    catch {wait -i $::probeSpawn}
                }
                catch {close -i $::probeSpawn}
                foreach socket [dict keys $::peers] { catch {close $socket} }
                set ::peers {}
            }
        }
    } finally {
        cd $originalDirectory
        array unset ::env *
        array set ::env $environment
        rename native_input {}
        rename control_native_input native_input
        log_user $logging
        foreach socket [dict keys $::peers] { catch {close $socket} }
        set ::peers {}
        set ::connections 0
        set ::selectedId $::threadId
        set ::pickerStage initial
        set ::pickerFiltered 0
        set ::pickerScoped 0
        set ::pickerAll 0
        set ::pickerSearches 0
        set ::nativeHandler connection
        namespace eval ::screen {
            set lines [lrepeat 36 $blank]
            set x 0; set y 0; set saved {0 0}; set pending ""; set synchronized 0; set frames 0
        }
    }
}

fconfigure stdin -blocking 0 -encoding utf-8 -translation lf
fconfigure stdout -buffering line -encoding utf-8 -translation lf
set listener [socket -server accept -myaddr 127.0.0.1 0]
set endpoint ws://127.0.0.1:[lindex [fconfigure $listener -sockname] 2]/
set nativeHandler connection
# Leave time for a phase-specific failure receipt before the driver's 90-second
# bound. This watchdog grants no readiness or action, only a failing result.
after 85000 native_timeout
if {$wrapped && [catch {cwd_probes} message]} { bgerror $message }
fileevent stdin readable read_control
control launch endpoint [js $endpoint] token [js $token] session [js $threadId]
vwait forever
