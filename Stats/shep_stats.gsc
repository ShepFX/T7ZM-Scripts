// [Shep] BO3 zombies stats - port of T4RoundSaverNew + T4Speedrun + T4LiveRound for EZZ BOIII.
//
// All three BO3 servers share one install, so every file is kept per server port under
// boiii/scriptdata/cuk/<port>/ (writefile & co. are relative to boiii/scriptdata):
//   highrounds.txt    map|playercount|id:name;id:name|round        (same format as T4)
//   speedrun.txt      runId|map|kind|target|ms|players|id:name,...|port   (same format as T4)
//   currentround.txt  live round for the website
//   gamestats.txt     runId|map|round|reason|port|id|name|kills|headshots|downs|revives|bleedouts|points|joinRound|ms
//                     |box|perks|pap|powerups|powerupTypes
//                     (same format as T6GameStats.gsc; feeds the site's kills / revives / downs boards)
//   gameevents.txt    runId|map|round|port|id|name|box|<weapon or "teddy">  one line per box spin (offered weapon)
//                     runId|map|round|port|id|name|down|<x>,<y>,<z>       one line per down (31 Oct 2026)
//                     runId|map|round|port|0|-|grid|<cx>,<cy>,<cz>,<n>;...  time per 64x64x128 cell (offset 65536), every 5 min
//                     runId|map|round|port|0|-|mark|<type>:<name>:<x>,<y>,<z>  perks, box spots, wall buys (1 Nov 2026)
//                     runId|map|round|port|id|name|gum|<gum name>         one line per GobbleGum chewed (28 Dec 2026)
//                     box = paid box spins, perks = machine purchases, pap = Pack-a-Punch uses,
//                     powerupTypes = "nuke=2/full_ammo=1" (empty when none)
// Live radar (1 Nov 2026), stock maps only: every second, one line per player into the game log
// (logprint, like BO3's own J;/K; lines) in the format IW4MAdmin's Live Radar reads, keyed by XUID in hex:
//   LiveRadar;<xuid hex>;<origin>;<angles>;<up|down|dead>;0;0;0;none;<health>;<alive>;0
// Player id is the player's XUID (BO3 has no IW4MAdmin persistentClientId yet).
// Easter egg ("ee") timing is not wired up yet - rounds only.

autoexec function cuk_stats_init()
{
    level thread cuk_stats_main();
}

function cuk_stats_main()
{
    level.cuk_port = getdvarstring("net_port");
    level.cuk_dir = "cuk/" + level.cuk_port;
    level.cuk_map = getdvarstring("mapname");
    level.cuk_hr_file = level.cuk_dir + "/highrounds.txt";
    level.cuk_sr_file = level.cuk_dir + "/speedrun.txt";
    level.cuk_live_file = level.cuk_dir + "/currentround.txt";
    if (!directoryexists("cuk"))
        mkdir("cuk");
    if (!directoryexists(level.cuk_dir))
        mkdir(level.cuk_dir);

    cuk_hr_load();
    if (fileexists(level.cuk_hr_file))
        cuk_hr_save();   // writes back any ids converted from hex on load
    cuk_sr_init();

    level thread cuk_round_watch();
    level thread cuk_sr_watch_machines();
    level thread cuk_join_watch();
    cuk_ee_setup();
    level thread cuk_live_round();
    level thread cuk_live_clear("end_game");
    cuk_gs_main();
}

// ---------------------------------------------------------------- live round (same as T4LiveRound)
// currentround.txt: <round>|<players>|<port>|<hostname>|<mapname>, rewritten on every round change and
// at least once a minute (the site ignores files older than 150 s). Also mirrored to the cuk_round dvar.

function cuk_live_round()
{
    level endon("end_game");
    setdvar("cuk_round", "0");
    writefile(level.cuk_live_file, "");
    last = -1;
    since = 0;
    for (;;)
    {
        wait 1;
        since++;
        if (!isdefined(level.round_number))
            continue;
        if (level.round_number != last || since >= 60)
        {
            last = level.round_number;
            since = 0;
            writefile(level.cuk_live_file, level.round_number + "|" + getplayers().size + "|" + level.cuk_port + "|"
                + cuk_no_pipes(getdvarstring("live_steam_server_name")) + "|" + level.cuk_map + "\n");
            setdvar("cuk_round", "" + level.round_number);
        }
    }
}

// The server names contain "|" (e.g. "^3| Originals A"), which is the file's field separator.
function cuk_no_pipes(s)
{
    out = "";
    for (i = 0; i < s.size && i < 128; i++)
    {
        if (s[i] == "|")
            out += "-";
        else
            out += s[i];
    }
    return out;
}

function cuk_live_clear(note)
{
    level waittill(note);
    writefile(level.cuk_live_file, "");
    setdvar("cuk_round", "0");
}

// ---------------------------------------------------------------- shared helpers

function cuk_name(p)
{
    name = "Player";
    if (isdefined(p.name))
        name = p.name;
    out = "";
    for (i = 0; i < 64 && i < name.size; i++)
    {
        c = name[i];
        if (c != "|" && c != ":" && c != "," && c != ";")
            out += c;
    }
    if (out == "")
        out = "Player";
    return out;
}

// Player identity = XUID, the same id IW4MAdmin's BOIII parser uses as the client's NetworkId
// (status column "xuid"). Names can be changed freely in game, so they're only kept as a label;
// matching is always by this id. The sync to the stats site swaps it for the IW4MAdmin ClientId.
// No XUID -> "" and the caller leaves that player out rather than guess.
function cuk_id(p)
{
    id = p getxuid();
    if (!isdefined(id))
        return "";
    id = cuk_xuid_dec("" + id);
    if (id == "0")
        return "";
    return id;
}

// BO3 reports the XUID in hex (e.g. 0011000010abcdef). IW4MAdmin stores it as a 64-bit number, and
// the stats site only links numeric ids, so convert hex -> decimal with EZZ's int64 helpers.
// Already-decimal ids pass through unchanged.
function cuk_xuid_dec(x)
{
    x = tolower(x);
    // Already converted and >= 2^63: IW4MAdmin keeps NetworkIds as signed 64-bit, so these are
    // negative ("-1234567890123456789"). Keep them exactly as they are.
    if (getsubstr(x, 0, 1) == "-" && x.size > 1)
    {
        rest = getsubstr(x, 1, x.size);
        for (i = 0; i < rest.size; i++)
            if (!issubstr("0123456789", rest[i]))
                return "";
        return x;
    }
    if (getsubstr(x, 0, 2) == "0x")
        x = getsubstr(x, 2, x.size);
    hexdigits = "0123456789abcdef";
    vals = [];
    is_hex = false;
    for (i = 0; i < x.size && i < 32; i++)
    {
        v = -1;
        for (d = 0; d < 16; d++)
            if (hexdigits[d] == x[i])
                v = d;
        if (v < 0)
            return "";
        if (v > 9)
            is_hex = true;
        vals[vals.size] = v;
    }
    // BO3 XUIDs are 16 hex chars; a converted (decimal) id is longer and digits-only.
    if (!is_hex && x.size != 16)
        return x;
    acc = "0";
    for (i = 0; i < vals.size; i++)
    {
        acc = int64_op(acc, "*", "16");
        acc = int64_op(acc, "+", "" + vals[i]);
    }
    return "" + acc;
}

// Rewrites "id:name;id:name" blocks so any hex ids become decimal.
function cuk_fix_blocks(blocks, sep)
{
    if (blocks == "None")
        return blocks;
    parts = strtok(blocks, sep);
    out = "";
    for (i = 0; i < parts.size; i++)
    {
        b = strtok(parts[i], ":");
        if (b.size < 2)
            continue;
        if (out != "")
            out += sep;
        out += cuk_xuid_dec(b[0]) + ":" + b[1];
    }
    if (out == "")
        return "None";
    return out;
}

function cuk_say_all(msg)
{
    players = getplayers();
    for (i = 0; i < players.size; i++)
        players[i] iprintln(msg);
}

function cuk_fmt_time(ms)
{
    total = int(ms / 1000);
    h = int(total / 3600);
    m = int((total % 3600) / 60);
    s = total % 60;
    if (h > 0)
        return h + ":" + cuk_pad(m) + ":" + cuk_pad(s);
    return m + ":" + cuk_pad(s);
}

function cuk_pad(n)
{
    if (n < 10)
        return "0" + n;
    return "" + n;
}

// ---------------------------------------------------------------- round watcher

function cuk_round_watch()
{
    level endon("end_game");
    last = -1;
    last_at = 0;
    tick = 0;
    for (;;)
    {
        wait 0.05;
        tick++;
        if (isdefined(level.cuk_sr_start) && !isdefined(level.cuk_sr_invalid) && tick % 20 == 0)
            cuk_sr_roster();

        // An empty server sits on round 1 waiting for players. Don't take note of the round until someone
        // is on, or round 1 would be "seen" while empty and the speedrun clock would never start.
        if (!isdefined(level.round_number) || level.round_number == last || getplayers().size == 0)
            continue;
        // [Shep 10 Nov 2026] a round skip (Shadows of Evil's Shadowman egg gave round 10 in 27 s): a jump of
        // more than one round, or a new round under 5 s after the last, ends records and speedruns for this game
        if (last >= 1 && !isdefined(level.cuk_round_skipped) && (level.round_number > last + 1 || gettime() - last_at < 5000))
            cuk_round_skip(last, level.round_number);
        last = level.round_number;
        last_at = gettime();

        if (last == 1 && !isdefined(level.cuk_sr_starting) && getplayers().size > 0)
        {
            level.cuk_sr_starting = true;
            level.cuk_sr_roster = [];
            level.cuk_sr_locked = false;
            level.cuk_sr_egg_stay = 60000;   // ms a round-1 leaver must have stayed to count on an egg
            level thread cuk_sr_first_control();
        }

        if (isdefined(level.cuk_sr_start) && !isdefined(level.cuk_sr_invalid))
        {
            cuk_sr_roster();
            // round 2 fixes the squad: whoever left during round 1 is off the round boards (eggs keep them)
            if (last >= 2 && !level.cuk_sr_locked)
            {
                cuk_sr_prune();
                level.cuk_sr_locked = true;
            }
            if (cuk_sr_is_milestone(last))
                cuk_sr_log("round", "" + last);
        }

        // a new round has started: the record is the round reached (same as T4RoundSaverNew)
        if (last >= 2)
            cuk_hr_check(last);
    }
}

function cuk_round_skip(from, to)
{
    level.cuk_round_skipped = true;
    level.cuk_sr_invalid = true;
    cuk_say_all("^3Round skip (round " + from + " to " + to + ") - no records or speedruns this game");
}

// ---------------------------------------------------------------- high rounds

function cuk_hr_load()
{
    level.cuk_hr = [];
    for (i = 1; i <= 4; i++)
    {
        level.cuk_hr[i] = spawnstruct();
        level.cuk_hr[i].round = 0;
        level.cuk_hr[i].players = "None";
    }
    level.cuk_hr_other = [];   // lines for the other maps in the rotation, kept as-is
    if (!fileexists(level.cuk_hr_file))
        return;
    lines = strtok(readfile(level.cuk_hr_file), "\n");
    for (i = 0; i < lines.size; i++)
    {
        line = lines[i];
        parts = strtok(line, "|");
        if (parts.size != 4)
            continue;
        if (parts[0] != level.cuk_map)
        {
            level.cuk_hr_other[level.cuk_hr_other.size] = line;
            continue;
        }
        n = int(parts[1]);
        if (n < 1 || n > 4)
            continue;
        level.cuk_hr[n].players = cuk_fix_blocks(parts[2], ";");
        level.cuk_hr[n].round = int(parts[3]);
        if (level.cuk_hr[n].players == "None")
            level.cuk_hr[n].round = 0;   // a round with nobody on it isn't a record
    }
}

function cuk_hr_save()
{
    out = "";
    for (i = 0; i < level.cuk_hr_other.size; i++)
        out += level.cuk_hr_other[i] + "\n";
    for (n = 1; n <= 4; n++)
    {
        r = level.cuk_hr[n].round;
        if (level.cuk_hr[n].players == "None")
            r = 0;
        out += level.cuk_map + "|" + n + "|" + level.cuk_hr[n].players + "|" + r + "\n";
    }
    writefile(level.cuk_hr_file, out);
}

function cuk_hr_names(blocks)
{
    if (blocks == "None")
        return "None";
    out = "";
    parts = strtok(blocks, ";");
    for (i = 0; i < parts.size; i++)
    {
        b = strtok(parts[i], ":");
        if (b.size < 2)
            continue;
        if (out != "")
            out += "^7, ^5";
        out += b[1];
    }
    return out;
}

function cuk_hr_check(rnd)
{
    if (isdefined(level.cuk_round_skipped))
        return;
    players = getplayers();
    n = players.size;
    if (n < 1 || n > 4)
        return;
    if (rnd <= level.cuk_hr[n].round)
        return;
    blocks = "";
    for (i = 0; i < n; i++)
    {
        // A record lists everyone it counts for: if someone has no id yet, skip this round
        // rather than save an n-player record with a name missing.
        id = cuk_id(players[i]);
        if (id == "")
            return;
        if (blocks != "")
            blocks += ";";
        blocks += id + ":" + cuk_name(players[i]);
    }
    if (blocks == "")
        return;
    level.cuk_hr[n].round = rnd;
    level.cuk_hr[n].players = blocks;
    cuk_hr_save();
    cuk_say_all("Record Broken! ^5" + n + "-Player^7: ^5" + cuk_hr_names(blocks) + "^7 just hit round ^5" + rnd + "^7!");
}

function cuk_join_watch()
{
    level thread cuk_stats_sweep();
    for (;;)
    {
        level waittill("connected", player);
        player cuk_stats_hook();
    }
}

// EZZ BOIII can miss the "connected" notify for players who carry over a map change, so this
// safety net hooks anyone on the server who has no listener yet (once per player, via the flag).
function cuk_stats_sweep()
{
    for (;;)
    {
        wait 2;
        players = getplayers();
        for (i = 0; i < players.size; i++)
            if (isdefined(players[i]))
                players[i] cuk_stats_hook();
    }
}

function cuk_stats_hook()
{
    if (isdefined(self.cuk_stats_hooked))
        return;
    self.cuk_stats_hooked = true;
    self thread cuk_show_records();
    self thread cuk_records_chat();
}

// .record / .records in chat shows this map's high rounds (EZZ BOIII: self waittill("chat", text)).
function cuk_records_chat()
{
    self endon("disconnect");
    for (;;)
    {
        self waittill("chat", text);
        t = tolower("" + text);
        while (t != "" && getsubstr(t, 0, 1) == " ")
            t = getsubstr(t, 1, t.size);
        if (t == ".record" || t == ".records")
            self thread cuk_show_records_now();
    }
}

function cuk_show_records_now()
{
    self endon("disconnect");
    self iprintln("--- High Rounds for this Map ---");
    for (n = 1; n <= 4; n++)
    {
        wait 1;
        if (level.cuk_hr[n].round > 0)
            self iprintln("^5" + n + "-Player^7: Round ^5" + level.cuk_hr[n].round + "^7 by ^5" + cuk_hr_names(level.cuk_hr[n].players));
        else
            self iprintln("^5" + n + "-Player^7: No record set.");
    }
}

// 15 Nov (owner): only for players the records card skips (carried over a map change: their HUD text
// would show the last map's words). Fresh joiners get the card instead (shep_card.gsc sets cuk_card_shown).
function cuk_show_records()
{
    self endon("disconnect");
    wait 10;
    if (isdefined(self.cuk_card_shown))
        return;
    self iprintln("--- High Rounds for this Map ---");
    for (n = 1; n <= 4; n++)
    {
        wait 1;
        if (level.cuk_hr[n].round > 0)
            self iprintln("^5" + n + "-Player^7: Round ^5" + level.cuk_hr[n].round + "^7 by ^5" + cuk_hr_names(level.cuk_hr[n].players));
        else
            self iprintln("^5" + n + "-Player^7: No record set.");
    }
}

// ---------------------------------------------------------------- easter eggs
// Logged as speedrun lines with kind "ee" and a token the stats site has a label for. Signals come from
// the maps' own scripts (decompiled BO3 source, see site-work\ee_research.md); all are plain flags or
// notifies, so nothing is hooked or replaced. Each egg logs once per game, only for a valid timed run.

function cuk_ee_setup()
{
    m = level.cuk_map;
    // main quests: ("flag", name) = poll level.flag[name]; ("notify", name) = level waittill(name)
    if (m == "zm_zod")        level thread cuk_ee_flag("shadows_main_quest", "ee_complete");
    if (m == "zm_castle")     level thread cuk_ee_flag("eisendrache_main_quest", "boss_fight_completed");
    if (m == "zm_island")     level thread cuk_ee_flag("zetsubou_main_quest", "flag_play_outro_cutscene");
    if (m == "zm_stalingrad") level thread cuk_ee_flag("gorod_main_quest", "nikolai_complete");
    if (m == "zm_genesis")    level thread cuk_ee_flag("revelations_main_quest", "final_boss_defeated");
    if (m == "zm_cosmodrome") level thread cuk_ee_flag("casimir_mechanism", "weapons_combined");
    if (m == "zm_tomb")       level thread cuk_ee_notify("little_lost_girl", "tomb_sidequest_complete");
    if (m == "zm_moon")       level thread cuk_ee_notify("big_bang_theory", "moon_sidequest_big_bang_achieved");
    if (m == "zm_temple")     level thread cuk_ee_notify("time_travel_will_tell", "temple_sidequest_achieved");
    if (m == "zm_factory")    level thread cuk_ee_flytrap();
    if (m == "zm_daybreak")   level thread cuk_ee_notify("daybreak_main_quest", "ee_step_6");   // flag::set notifies the flag name

    // songs: level.musicsystem.currentstate holds the song's music state while it plays
    level.cuk_songs = [];
    if (m == "zm_zod")        cuk_song("snakeskinboots", "song_snakeskin_boots");
    if (m == "zm_factory")    cuk_song("musicEasterEgg", "song_beauty_of_annihilation");
    if (m == "zm_castle")   { cuk_song("dead_again", "song_dead_again"); cuk_song("requiem", "song_requiem"); }
    if (m == "zm_island")     cuk_song("dead_flowers", "song_dead_flowers");
    if (m == "zm_stalingrad") { cuk_song("dead_ended", "song_dead_ended"); cuk_song("ace_of_spades", "song_ace_of_spades"); }
    if (m == "zm_genesis")    cuk_song("the_gift", "song_the_gift");
    if (m == "zm_tomb")     { cuk_song("archangel", "song_archangel"); cuk_song("aether", "song_aether"); cuk_song("shepherd_of_fire", "song_shepherd_of_fire"); }
    if (m == "zm_moon")       cuk_song("cominghome", "song_coming_home");
    if (m == "zm_temple")     cuk_song("pareidolia", "song_pareidolia");
    if (m == "zm_cosmodrome") { cuk_song("abracadavre", "song_abracadavre"); cuk_song("not_ready_to_die", "song_not_ready_to_die"); }
    if (m == "zm_theater")    cuk_song("115", "song_115");
    if (m == "zm_sumpf")      cuk_song("the_one", "song_the_one");
    if (m == "zm_asylum")     cuk_song("lullaby_for_a_dead_man", "song_lullaby_of_a_dead_man");
    if (m == "zm_prototype")  cuk_song("undone", "song_undone");
    if (level.cuk_songs.size > 0)
        level thread cuk_ee_songs();
}

function cuk_song(state, token)
{
    s = spawnstruct();
    s.state = state;
    s.token = token;
    s.done = false;
    level.cuk_songs[level.cuk_songs.size] = s;
}

function cuk_flag_set(name)
{
    return isdefined(level.flag) && isdefined(level.flag[name]) && level.flag[name];
}

function cuk_ee_flag(token, flagname)
{
    level endon("end_game");
    while (!cuk_flag_set(flagname))
        wait 0.25;
    cuk_ee_done(token);
}

function cuk_ee_notify(token, note)
{
    level endon("end_game");
    level waittill(note);
    cuk_ee_done(token);
}

// The Giant's Fly Trap: all three targets shot -> the prize spawns.
function cuk_ee_flytrap()
{
    level endon("end_game");
    while (!(cuk_flag_set("ee_exp_monkey") && cuk_flag_set("ee_bowie_bear") && cuk_flag_set("ee_perk_bear")))
        wait 0.25;
    cuk_ee_done("fly_trap");
}

function cuk_ee_songs()
{
    level endon("end_game");
    for (;;)
    {
        wait 0.25;
        if (!isdefined(level.musicsystem) || !isdefined(level.musicsystem.currentstate))
            continue;
        cur = level.musicsystem.currentstate;
        for (i = 0; i < level.cuk_songs.size; i++)
        {
            s = level.cuk_songs[i];
            if (!s.done && cur == s.state)
            {
                s.done = true;
                cuk_ee_done(s.token);
            }
        }
    }
}

function cuk_ee_done(token)
{
    if (!isdefined(level.cuk_ee_logged))
        level.cuk_ee_logged = [];
    if (isdefined(level.cuk_ee_logged[token]))
        return;
    level.cuk_ee_logged[token] = true;
    if (isdefined(level.cuk_sr_start) && !isdefined(level.cuk_sr_invalid))
    {
        cuk_sr_roster();
        cuk_sr_log("ee", token);
    }
}

// ---------------------------------------------------------------- speedruns

function cuk_sr_init()
{
    level.cuk_sr_run = randomint(1000000) + "-" + gettime();
    level.cuk_sr_milestones = array(10, 20, 30, 40, 50, 70, 100);
    if (!fileexists(level.cuk_sr_file))
        appendfile(level.cuk_sr_file, level.cuk_sr_run + "|" + level.cuk_map + "|boot|0|0|0||" + level.cuk_port + "\n");
}

// The run starts when the first player can actually play: their first move or button press after
// spawning, so time spent loading in or in the fade from black costs nothing. Standing still does not
// hold the clock for long: it starts 3 s after the first spawn at the latest, never before round 1.
// shep_hud reads level.cuk_sr_start, so its clock always matches.
function cuk_sr_first_control()
{
    level endon("end_game");
    spawned = 0;
    for (;;)
    {
        players = getplayers();
        for (i = 0; i < players.size; i++)
        {
            p = players[i];
            if (!isdefined(p) || !isdefined(p.sessionstate) || p.sessionstate != "playing")
                continue;
            if (spawned == 0)
                spawned = gettime();
            if (cuk_sr_acting(p))
            {
                level.cuk_sr_start = gettime();
                return;
            }
        }
        if (spawned > 0 && gettime() - spawned >= 3000)
        {
            level.cuk_sr_start = spawned + 3000;
            return;
        }
        wait 0.05;
    }
}

// moving along the ground (not just landing from the spawn drop) or pressing fire, aim, use, grenade or melee
function cuk_sr_acting(p)
{
    v = p getvelocity();
    if (v[0] * v[0] + v[1] * v[1] > 4)
        return true;
    return p attackbuttonpressed() || p adsbuttonpressed() || p usebuttonpressed()
        || p fragbuttonpressed() || p meleebuttonpressed();
}

// Box and Pack-a-Punch speedruns: the first paid box spin, the first Pack-a-Punch, and the moment every
// player in the squad has Pack-a-Punched (2P+), from the game's own use_magicbox / use_pap counts.
function cuk_sr_watch_machines()
{
    level endon("end_game");
    papDone = [];
    boxDone = false;
    papFirst = false;
    papSquad = false;
    for (;;)
    {
        wait 0.1;
        if (!isdefined(level.cuk_sr_start) || isdefined(level.cuk_sr_invalid))
            continue;
        players = getplayers();
        newly = false;
        for (i = 0; i < players.size; i++)
        {
            p = players[i];
            if (!isdefined(p))
                continue;
            if (!boxDone && cuk_gs_stat(p, "use_magicbox", undefined) > 0)
            {
                boxDone = true;
                cuk_sr_roster();
                cuk_sr_log("box", "first");
            }
            id = cuk_id(p);
            if (id != "" && !isdefined(papDone[id]) && cuk_gs_stat(p, "use_pap", undefined) > 0)
            {
                papDone[id] = true;
                newly = true;
            }
        }
        if (!newly)
            continue;
        cuk_sr_roster();
        if (!papFirst)
        {
            papFirst = true;
            cuk_sr_log("pap", "first");
        }
        if (!papSquad && cuk_sr_squad_papped(papDone))
        {
            papSquad = true;
            cuk_sr_log("pap", "squad");
        }
        if (boxDone && papSquad)
            return;
    }
}

// two or more players in the squad (same rule as cuk_sr_log) and every one of them has Pack-a-Punched
function cuk_sr_squad_papped(papDone)
{
    n = 0;
    for (i = 0; i < level.cuk_sr_roster.size; i++)
    {
        m = level.cuk_sr_roster[i];
        if (m.seen < gettime() - 1500 && m.seen - m.since < level.cuk_sr_egg_stay)
            continue;
        if (!isdefined(papDone[m.id]))
            return false;
        n++;
    }
    return n >= 2;
}

function cuk_sr_is_milestone(rnd)
{
    for (i = 0; i < level.cuk_sr_milestones.size; i++)
        if (level.cuk_sr_milestones[i] == rnd)
            return true;
    return false;
}

// Round-1 leavers are marked, not dropped. Round 1 can be stalled as long as a squad likes, so a helper
// could do every step of an egg but the last and leave before round 2: an egg counts everyone who was
// in the game since round 1 began and stayed at least a minute (up to 4) - a random who joins and quits at
// once does not turn a solo egg into a 2P one. The round boards only count those still in at round 2.
function cuk_sr_prune()
{
    players = getplayers();
    for (r = 0; r < level.cuk_sr_roster.size; r++)
    {
        here = false;
        for (i = 0; i < players.size; i++)
        {
            if (isdefined(players[i]) && cuk_id(players[i]) == level.cuk_sr_roster[r].id)
            {
                here = true;
                break;
            }
        }
        if (!here)
            level.cuk_sr_roster[r].gone = true;
    }
}

function cuk_sr_roster()
{
    players = getplayers();
    for (i = 0; i < players.size; i++)
    {
        p = players[i];
        if (!isdefined(p) || !isdefined(p.name))
            continue;
        id = cuk_id(p);
        if (id == "")
            continue;
        slot = -1;
        for (r = 0; r < level.cuk_sr_roster.size; r++)
            if (level.cuk_sr_roster[r].id == id)
                slot = r;
        // a round-1 leaver back after round 2 counts as a new face, as before
        if (slot < 0 || isdefined(level.cuk_sr_roster[slot].gone))
        {
            if (level.cuk_sr_locked)
            {
                level.cuk_sr_invalid = true;
                cuk_say_all("^3Speedrun timing ended - a new player joined after round 1");
                return;
            }
            slot = level.cuk_sr_roster.size;
            level.cuk_sr_roster[slot] = spawnstruct();
            level.cuk_sr_roster[slot].id = id;
            level.cuk_sr_roster[slot].since = gettime();
        }
        level.cuk_sr_roster[slot].seen = gettime();
        level.cuk_sr_roster[slot].name = cuk_name(p);
    }
}

function cuk_sr_log(kind, target)
{
    elapsed = gettime() - level.cuk_sr_start;
    if (isdefined(level.cuk_sr_invalid))
        return;
    blocks = "";
    count = 0;
    for (i = 0; i < level.cuk_sr_roster.size; i++)
    {
        m = level.cuk_sr_roster[i];
        if (kind == "box" || kind == "pap")
        {
            // box and Pack-a-Punch runs end early, often in round 1, before the roster is pruned: count who
            // is in now, plus anyone who stayed a minute
            if (m.seen < gettime() - 1500 && m.seen - m.since < level.cuk_sr_egg_stay)
                continue;
        }
        else if (isdefined(m.gone) && (kind != "ee" || m.seen - m.since < level.cuk_sr_egg_stay))
            continue;
        if (blocks != "")
            blocks += ",";
        blocks += level.cuk_sr_roster[i].id + ":" + level.cuk_sr_roster[i].name;
        count++;
    }
    if (count == 0)
        return;
    // a swap in round 1 can leave 5 names on an egg; it still goes on the 4P board
    if (count > 4)
        count = 4;
    appendfile(level.cuk_sr_file, level.cuk_sr_run + "|" + level.cuk_map + "|" + kind + "|" + target + "|" + elapsed + "|" + count + "|" + blocks + "|" + level.cuk_port + "\n");
    if (kind == "box")
        cuk_say_all("^7First box spin in ^2" + cuk_fmt_time(elapsed));
    else if (kind == "pap" && target == "squad")
        cuk_say_all("^7Whole squad Pack-a-Punched in ^2" + cuk_fmt_time(elapsed));
    else if (kind == "pap")
        cuk_say_all("^7Pack-a-Punch in ^2" + cuk_fmt_time(elapsed));
    else if (kind == "ee")
        cuk_say_all("^7Easter egg in ^2" + cuk_fmt_time(elapsed));
    else
        cuk_say_all("^7Round " + target + " in ^2" + cuk_fmt_time(elapsed));
}

// ---------------------------------------------------------------- game stats (port of T5GameStats.gsc)
// One gamestats.txt line per player session: written when they leave ("left"), and for everyone still
// in when the game ends ("end"), so each session counts once. A bled-out player turns spectator until
// the next round, which is how bleed-outs are counted. Sessions under 30 s with no kills are skipped.

function cuk_gs_main()
{
    level.cuk_gs_file = level.cuk_dir + "/gamestats.txt";
    level.cuk_ev_file = level.cuk_dir + "/gameevents.txt";
    level.cuk_gs_sessions = [];
    level thread cuk_gs_watch_box_spins();
    level thread cuk_floor_sample();
    level thread cuk_floor_flush();
    level thread cuk_log_marks();
    level thread cuk_radar();
    level thread cuk_gs_watch_players();
    level thread cuk_gs_watch_end();
    level thread cuk_gs_watch_drops();
}

function cuk_gs_round()
{
    if (isdefined(level.round_number))
        return level.round_number;
    return 0;
}

function cuk_gs_over()
{
    if (isdefined(level.cuk_gs_ended))
        return true;
    return isdefined(level.intermission) && level.intermission;
}

function cuk_gs_watch_players()
{
    level endon("end_game");
    for (;;)
    {
        players = getplayers();
        for (i = 0; i < players.size; i++)
        {
            if (isdefined(players[i]) && !isdefined(players[i].cuk_gs))
                players[i] thread cuk_gs_track();
        }
        wait 1;
    }
}

function cuk_gs_track()
{
    s = spawnstruct();
    s.join_round = cuk_gs_round();
    s.join_time = gettime();
    s.bleedouts = 0;
    s.box = 0;
    s.perks = 0;
    s.pap = 0;
    s.powerups = 0;
    s.powerup_types = [];
    s.written = false;
    s.left = false;
    self.cuk_gs = s;
    level.cuk_gs_sessions[level.cuk_gs_sessions.size] = s;

    self thread cuk_gs_watch_bleedouts(s);
    self thread cuk_gs_watch_leave(s);
    self thread cuk_gs_watch_perks(s);
    self thread cuk_gs_watch_downs();
    self thread cuk_gs_watch_gums();

    // keep a copy of the numbers: the entity is gone by the time "disconnect" arrives
    self endon("disconnect");
    for (;;)
    {
        cuk_gs_snapshot(self, s);
        wait 1;
    }
}

function cuk_gs_watch_bleedouts(s)
{
    self endon("disconnect");
    last = "";
    for (;;)
    {
        state = "";
        if (isdefined(self.sessionstate))
            state = self.sessionstate;
        // only "playing" -> "spectator": a mid-round joiner starts as a spectator
        if (state == "spectator" && last == "playing" && !cuk_gs_over())
            s.bleedouts++;
        last = state;
        wait 0.25;
    }
}

// "perk_purchased" is sent to the buyer when they pay at a machine, so free perks (power-up, gums,
// perks given back after last stand) aren't counted.
function cuk_gs_watch_perks(s)
{
    self endon("disconnect");
    for (;;)
    {
        self waittill("perk_purchased", perk);
        s.perks++;
    }
}

// Every dropped power-up is watched until someone grabs it or it goes. The game names the grabber
// (power_up_grab_player) 0.1 s before hiding it, so a 0.05 s check sees it.
function cuk_gs_watch_drops()
{
    level endon("end_game");
    for (;;)
    {
        level waittill("powerup_dropped", powerup);
        if (isdefined(powerup))
            powerup thread cuk_gs_watch_drop();
    }
}

function cuk_gs_watch_drop()
{
    while (isdefined(self) && !isdefined(self.power_up_grab_player))
        wait 0.05;
    if (!isdefined(self))
        return;
    p = self.power_up_grab_player;
    if (!isdefined(p) || !isdefined(p.cuk_gs))
        return;
    name = "other";
    if (isdefined(self.powerup_name))
        name = cuk_gs_token(self.powerup_name);
    if (cuk_gs_map_item(name))
        return;
    s = p.cuk_gs;
    s.powerups++;
    if (!isdefined(s.powerup_types[name]))
        s.powerup_types[name] = 0;
    s.powerup_types[name] = s.powerup_types[name] + 1;
}

// A power-up name as a safe token for the line format.
function cuk_gs_token(name)
{
    name = "" + name;
    out = "";
    for (i = 0; i < 32 && i < name.size; i++)
    {
        c = name[i];
        if (c != "|" && c != ":" && c != "," && c != ";" && c != "=" && c != "/")
            out += c;
    }
    if (out == "")
        return "other";
    return out;
}

// Quest items some maps drop through the power-up system (Der Eisendrache's
// tram fuse, Zetsubou's seeds, Revelations' code cylinders, the rune
// pieces, Shadows' beast mana) are not power-ups, so they are not counted.
function cuk_gs_map_item(name)
{
    if (name == "castle_tram_token" || name == "island_seed" || name == "beast_mana")
        return true;
    if (issubstr(name, "code_cylinder") || issubstr(name, "demonic_rune"))
        return true;
    return false;
}

function cuk_gs_powerup_types(s)
{
    out = "";
    names = getarraykeys(s.powerup_types);
    for (i = 0; i < names.size; i++)
    {
        if (out != "")
            out += "/";
        out += names[i] + "=" + s.powerup_types[names[i]];
    }
    return out;
}

function cuk_gs_watch_leave(s)
{
    self waittill("disconnect");
    if (!s.written && !cuk_gs_over())
        cuk_gs_write(s, "left");
}

function cuk_gs_watch_end()
{
    level waittill("end_game");
    level.cuk_gs_ended = true;
    players = getplayers();
    for (i = 0; i < players.size; i++)
    {
        if (isdefined(players[i]) && isdefined(players[i].cuk_gs))
            cuk_gs_snapshot(players[i], players[i].cuk_gs);
    }
    for (i = 0; i < level.cuk_gs_sessions.size; i++)
    {
        s = level.cuk_gs_sessions[i];
        if (!s.written && !s.left)
            cuk_gs_write(s, "end");
    }
}

// BO3 keeps the scoreboard numbers in self.pers; the entity fields are the fallback.
function cuk_gs_stat(p, key, field)
{
    if (isdefined(p.pers) && isdefined(p.pers[key]))
        return int(p.pers[key]);
    if (isdefined(field))
        return int(field);
    return 0;
}

function cuk_gs_snapshot(p, s)
{
    if (isdefined(p.name))
        s.name = cuk_name(p);
    if (!isdefined(s.id))
    {
        id = cuk_id(p);
        if (id != "")
            s.id = id;
    }
    s.kills = cuk_gs_stat(p, "kills", p.kills);
    s.headshots = cuk_gs_stat(p, "headshots", p.headshots);
    s.downs = cuk_gs_stat(p, "downs", p.downs);
    s.revives = cuk_gs_stat(p, "revives", p.revives);
    s.box = cuk_gs_stat(p, "use_magicbox", undefined);
    s.pap = cuk_gs_stat(p, "use_pap", undefined);
    if (isdefined(p.score_total))
        s.points = int(p.score_total);
    else if (isdefined(p.score))
        s.points = int(p.score);
    else
        s.points = 0;
    s.last_seen = gettime();
}

// Each spin ends with "randomization_done" on the chest's zbarrier, with the offered weapon in
// zbarrier.weapon; a teddy bear sets the moving_chest_now flag first (zm_magicbox.gsc).
// chest_user is the player who paid.
function cuk_gs_watch_box_spins()
{
    while (!isdefined(level.chests))
        wait 1;
    for (i = 0; i < level.chests.size; i++)
    {
        if (isdefined(level.chests[i]) && isdefined(level.chests[i].zbarrier))
            level.chests[i] thread cuk_gs_watch_chest();
    }
}

function cuk_gs_watch_chest()
{
    level endon("end_game");
    for (;;)
    {
        self.zbarrier waittill("randomization_done");
        user = self.chest_user;
        if (!isdefined(user) || !isplayer(user))
            continue;
        weapon = "teddy";
        if (!cuk_flag_set("moving_chest_now") && isdefined(self.zbarrier.weapon) && isdefined(self.zbarrier.weapon.name))
            weapon = "" + self.zbarrier.weapon.name;
        cuk_gs_event(user, "box", weapon);
    }
}

// the downs count goes up on every down; where the player was when it did
function cuk_gs_watch_downs()
{
    self endon("disconnect");
    last = cuk_gs_stat(self, "downs", self.downs);
    for (;;)
    {
        wait 0.2;
        now = cuk_gs_stat(self, "downs", self.downs);
        if (now > last)
            cuk_gs_event(self, "down", int(self.origin[0]) + "," + int(self.origin[1]) + "," + int(self.origin[2]));
        last = now;
    }
}

// GobbleGums (28 Dec 2026): one "gum" line each time a player chews one, with the gum's name. The game keeps
// the gum in self.bgb ("none" without one); some are used up at once, so it is checked every server frame.
// bgbs_chewed is the game's own count: a chew whose name was missed is still counted, as "unknown".
function cuk_gs_watch_gums()
{
    self endon("disconnect");
    last = "none";
    chewed = cuk_gs_stat(self, "bgbs_chewed", undefined);
    named = 0;
    owed_at = 0;
    for (;;)
    {
        wait 0.05;
        gum = "none";
        if (isdefined(self.bgb))
            gum = "" + self.bgb;
        if (gum != last && gum != "none" && gum != "")
        {
            cuk_gs_event(self, "gum", cuk_gs_token(gum));
            named++;
        }
        last = gum;
        now = cuk_gs_stat(self, "bgbs_chewed", undefined);
        if (now - chewed > named)
        {
            if (owed_at == 0)
                owed_at = gettime();
            else if (gettime() - owed_at > 8000)
            {
                cuk_gs_event(self, "gum", "unknown");
                named++;
                owed_at = 0;
            }
        }
        else
            owed_at = 0;
    }
}

// live radar lines, stock maps only (custom maps get no radar)
function cuk_radar()
{
    stock = array("zm_zod", "zm_factory", "zm_castle", "zm_island", "zm_stalingrad", "zm_genesis", "zm_tomb",
                  "zm_moon", "zm_temple", "zm_cosmodrome", "zm_theater", "zm_prototype", "zm_asylum", "zm_sumpf");
    found = false;
    for (i = 0; i < stock.size; i++)
        if (stock[i] == level.cuk_map)
            found = true;
    if (!found)
        return;
    // [Shep 8 Nov] twice a second for a smoother, closer radar, but a player who hasn't moved, turned or
    // changed state is only re-sent every 5 seconds, so the logs don't grow
    for (;;)
    {
        wait 0.5;
        if (cuk_gs_over())
            return;
        players = getplayers();
        for (i = 0; i < players.size; i++)
        {
            p = players[i];
            if (!isdefined(p))
                continue;
            xuid = p getxuid();
            if (!isdefined(xuid))
                continue;
            xuid = tolower("" + xuid);
            if (getsubstr(xuid, 0, 2) == "0x")
                xuid = getsubstr(xuid, 2, xuid.size);
            alive = isdefined(p.sessionstate) && p.sessionstate == "playing";
            state = "up";
            if (!alive)
                state = "dead";
            else if (isdefined(p.revivetrigger) || (isdefined(p.laststand) && p.laststand))
                state = "down";
            alive_n = 0;
            if (alive)
                alive_n = 1;
            health = 0;
            if (isdefined(p.health))
                health = int(p.health);
            line = xuid + ";" + p.origin + ";" + p getplayerangles() + ";" + state
                + ";0;0;0;none;" + health + ";" + alive_n + ";0";
            if (isdefined(p.cuk_radar_line) && p.cuk_radar_line == line && gettime() - p.cuk_radar_at < 5000)
                continue;
            p.cuk_radar_line = line;
            p.cuk_radar_at = gettime();
            logprint("LiveRadar;" + line + "\n");
        }
    }
}

// every 2 s, one count for the cell each playing player stands in (floor plans for the heatmaps)
function cuk_floor_sample()
{
    level.cuk_floor = [];
    for (;;)
    {
        wait 2;
        if (cuk_gs_over())
            return;
        players = getplayers();
        for (i = 0; i < players.size; i++)
        {
            p = players[i];
            if (!isdefined(p) || !isdefined(p.sessionstate) || p.sessionstate != "playing")
                continue;
            key = int((p.origin[0] + 65536) / 64) + "," + int((p.origin[1] + 65536) / 64) + "," + int((p.origin[2] + 65536) / 128);
            if (!isdefined(level.cuk_floor[key]))
                level.cuk_floor[key] = 0;
            level.cuk_floor[key] = level.cuk_floor[key] + 1;
        }
    }
}

// the counts go out every 5 minutes (and at game over), 40 cells a line
function cuk_floor_flush()
{
    for (;;)
    {
        for (t = 0; t < 300 && !cuk_gs_over(); t++)
            wait 1;
        cells = level.cuk_floor;
        level.cuk_floor = [];
        if (isdefined(cells))
        {
            keys = getarraykeys(cells);
            data = "";
            n = 0;
            for (i = 0; i < keys.size; i++)
            {
                if (n > 0)
                    data = data + ";";
                data = data + keys[i] + "," + cells[keys[i]];
                n++;
                if (n == 40 || i == keys.size - 1)
                {
                    cuk_level_line("grid", data);
                    data = "";
                    n = 0;
                }
            }
        }
        if (cuk_gs_over())
            return;
    }
}

// where the perk machines, box spots and wall buys are
function cuk_log_marks()
{
    wait 10;
    vending = getentarray("zombie_vending", "targetname");
    for (i = 0; i < vending.size; i++)
    {
        if (isdefined(vending[i].script_noteworthy))
            cuk_mark("perk", vending[i].script_noteworthy, vending[i].origin);
    }
    for (t = 0; t < 1200 && !isdefined(level.chests); t++)
        wait 1;
    if (isdefined(level.chests))
    {
        for (i = 0; i < level.chests.size; i++)
        {
            if (isdefined(level.chests[i]) && isdefined(level.chests[i].origin))
                cuk_mark("box", "box", level.chests[i].origin);
        }
    }
    if (isdefined(level._spawned_wallbuys))
    {
        for (i = 0; i < level._spawned_wallbuys.size; i++)
        {
            w = level._spawned_wallbuys[i];
            if (isdefined(w) && isdefined(w.origin) && isdefined(w.weapon) && isdefined(w.weapon.name))
                cuk_mark("wall", "" + w.weapon.name, w.origin);
        }
    }
}

function cuk_mark(type, name, origin)
{
    cuk_level_line("mark", type + ":" + name + ":" + int(origin[0]) + "," + int(origin[1]) + "," + int(origin[2]));
}

function cuk_level_line(type, data)
{
    appendfile(level.cuk_ev_file, level.cuk_sr_run + "|" + level.cuk_map + "|" + cuk_gs_round() + "|" + level.cuk_port + "|0|-|"
        + type + "|" + data + "\n");
}

function cuk_gs_event(p, type, data)
{
    if (cuk_gs_over())
        return;
    id = cuk_id(p);
    if (id == "")
        return;
    appendfile(level.cuk_ev_file, level.cuk_sr_run + "|" + level.cuk_map + "|" + cuk_gs_round() + "|" + level.cuk_port + "|"
        + id + "|" + cuk_name(p) + "|" + type + "|" + data + "\n");
}

function cuk_gs_write(s, reason)
{
    s.written = true;
    if (reason == "left")
        s.left = true;
    if (!isdefined(s.last_seen) || !isdefined(s.name) || !isdefined(s.id))
        return;
    ms = s.last_seen - s.join_time;
    if (ms < 30000 && s.kills == 0)
        return;
    appendfile(level.cuk_gs_file, level.cuk_sr_run + "|" + level.cuk_map + "|" + cuk_gs_round() + "|" + reason + "|"
        + level.cuk_port + "|" + s.id + "|" + s.name + "|" + s.kills + "|" + s.headshots + "|" + s.downs + "|"
        + s.revives + "|" + s.bleedouts + "|" + s.points + "|" + s.join_round + "|" + ms + "|" + s.box + "|"
        + s.perks + "|" + s.pap + "|" + s.powerups + "|" + cuk_gs_powerup_types(s) + "\n");
}
