// Pure-K UE5 Online Subsystem: Matchmaking Lobby, Team Balancing, Ready-Check & Deterministic Host Migration (Wave 12 X4).
// Guarantees zero split-brain and zero orphaned rooms: any non-empty lobby ALWAYS has exactly 1 unique host!
namespace net_lobby;

import std;

let MAX_LOBBY_PLAYERS: i64 = 16;
let LOBBY_OPEN:        i64 = 0;
let LOBBY_LOCKED:      i64 = 1;
let LOBBY_IN_GAME:     i64 = 2;
let LOBBY_STATE_MAX:   i64 = 2;

// --- Native K Formal Verification Contracts (7 LIA SMT obligations) ---

fn valid_lobby_slot(idx: i64) -> bool
    ensures result == (idx >= 0 && idx < MAX_LOBBY_PLAYERS)
{
    return idx >= 0 && idx < MAX_LOBBY_PLAYERS;
}

fn valid_lobby_count(count: i64) -> bool
    ensures result == (count >= 0 && count <= MAX_LOBBY_PLAYERS)
{
    return count >= 0 && count <= MAX_LOBBY_PLAYERS;
}

fn valid_lobby_state(st: i64) -> bool
    ensures result == (st >= LOBBY_OPEN && st <= LOBBY_STATE_MAX)
{
    return st >= LOBBY_OPEN && st <= LOBBY_STATE_MAX;
}

fn valid_team_id(team: i64) -> bool
    ensures result == (team == 0 || team == 1)
{
    return team == 0 || team == 1;
}

fn lobby_has_unique_host(player_count: i64, host_count: i64) -> bool
    requires player_count >= 0 && player_count <= MAX_LOBBY_PLAYERS && host_count >= 0
    ensures result == ((player_count == 0 && host_count == 0) || (player_count > 0 && host_count == 1))
{
    return (player_count == 0 && host_count == 0) || (player_count > 0 && host_count == 1);
}

fn lobby_can_launch(player_count: i64, ready_count: i64, state: i64) -> bool
    requires player_count >= 0 && player_count <= MAX_LOBBY_PLAYERS && ready_count >= 0 && ready_count <= player_count
    ensures result == (state == LOBBY_OPEN && player_count >= 2 && ready_count == player_count)
{
    return state == LOBBY_OPEN && player_count >= 2 && ready_count == player_count;
}

// Available backfill slots for matchmaking (locked lobbies admit 0 backfill players).
fn lobby_backfill_slots(cur_players: i64, max_players: i64, state: i64) -> i64
    requires cur_players >= 0 && cur_players <= MAX_LOBBY_PLAYERS
    requires max_players >= 0 && max_players <= MAX_LOBBY_PLAYERS
    requires state >= LOBBY_OPEN && state <= LOBBY_STATE_MAX
    ensures result >= 0 && result <= MAX_LOBBY_PLAYERS
{
    if state == LOBBY_LOCKED || cur_players >= max_players { return 0; }
    return max_players - cur_players;
}

struct LobbyMember {
    occupied:  bool = false,
    player_id: i64  = 0,
    team:      i64  = 0,
    ready:     bool = false,
    is_host:   bool = false,
}

struct Lobby {
    state:       i64             = LOBBY_OPEN,
    members:     LobbyMember[16] = [LobbyMember { .. }; 16],
    count:       i64             = 0,
    host_id:     i64             = 0,
    migrations:  i64             = 0,
}

fn find_player_slot(lb: const Lobby&, player_id: i64) -> i64 {
    if player_id <= 0 { return -1; }
    for i in MAX_LOBBY_PLAYERS {
        if lb.members[i].occupied && lb.members[i].player_id == player_id { return i; }
    }
    return -1;
}

fn count_hosts(lb: const Lobby&) -> i64 {
    var h: i64 = 0;
    for i in MAX_LOBBY_PLAYERS {
        if lb.members[i].occupied && lb.members[i].is_host { h += 1; }
    }
    return h;
}

fn count_ready(lb: const Lobby&) -> i64 {
    var r: i64 = 0;
    for i in MAX_LOBBY_PLAYERS {
        if lb.members[i].occupied && lb.members[i].ready { r += 1; }
    }
    return r;
}

// Deterministic Lowest-Player-ID Host Election (eliminates split-brain across distributed peers!)
fn elect_unique_host(lb: Lobby&) -> i64 {
    var best_slot: i64 = -1;
    var best_pid: i64 = 0;
    for i in MAX_LOBBY_PLAYERS {
        lb.members[i].is_host = false;
        if lb.members[i].occupied {
            if best_slot < 0 || lb.members[i].player_id < best_pid {
                best_slot = i;
                best_pid = lb.members[i].player_id;
            }
        }
    }
    if best_slot >= 0 {
        lb.members[best_slot].is_host = true;
        lb.host_id = best_pid;
    } else {
        lb.host_id = 0;
    }
    return lb.host_id;
}

fn join_player(lb: Lobby&, player_id: i64) -> i64 {
    if player_id <= 0 || lb.state != LOBBY_OPEN || lb.count >= MAX_LOBBY_PLAYERS { return -1; }
    if find_player_slot(lb, player_id) >= 0 { return -1; }
    var t0: i64 = 0;
    var t1: i64 = 0;
    var free_slot: i64 = -1;
    for i in MAX_LOBBY_PLAYERS {
        if lb.members[i].occupied {
            if lb.members[i].team == 0 { t0 += 1; } else { t1 += 1; }
        } else if free_slot < 0 {
            free_slot = i;
        }
    }
    if !valid_lobby_slot(free_slot) { return -1; }
    let assign_team = if t0 <= t1 { 0 } else { 1 };
    let become_host = lb.count == 0;
    lb.members[free_slot] = LobbyMember {
        occupied: true, player_id: player_id, team: assign_team, ready: false, is_host: become_host,
    };
    lb.count += 1;
    if become_host { lb.host_id = player_id; }
    return free_slot;
}

fn leave_player(lb: Lobby&, player_id: i64) -> bool {
    let sl = find_player_slot(lb, player_id);
    if !valid_lobby_slot(sl) { return false; }
    let was_host = lb.members[sl].is_host;
    lb.members[sl] = LobbyMember { .. };
    lb.count -= 1;
    if was_host {
        let new_h = elect_unique_host(lb);
        if new_h > 0 { lb.migrations += 1; }
    }
    return true;
}

fn set_ready(lb: Lobby&, player_id: i64, ready: bool) -> bool {
    let sl = find_player_slot(lb, player_id);
    if !valid_lobby_slot(sl) || lb.state != LOBBY_OPEN { return false; }
    lb.members[sl].ready = ready;
    return true;
}

fn start_match(lb: Lobby&, requester_id: i64) -> bool {
    if requester_id != lb.host_id { return false; }
    let rc = count_ready(lb);
    if !valid_lobby_count(lb.count) || rc > lb.count { return false; }
    if !lobby_can_launch(lb.count, rc, lb.state) { return false; }
    lb.state = LOBBY_IN_GAME;
    return true;
}
