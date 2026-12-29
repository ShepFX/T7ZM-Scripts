// [Shep] BO3 Dead Ops Arcade (cp_doa_bo3): high rounds only (29 Dec 2026).
//
// Goes in boiii/custom_scripts/cp/ (the map runs in campaign's mode). highrounds.txt and currentround.txt are in
// shep_stats.gsc's format and written by the same code, so the site reads this server like any other. No speedruns,
// kills or other stats, on purpose (owner, 29 Dec).
//
// The game keeps the round in level.doa.round_number; shep_doa_rounds() copies it to level.round_number for the
// shared code. After a game over the game starts again on the same loaded map, so the watcher runs game after game.
// A game left by everyone would wait at its round for the next player to join, and hand them that round as a
// record, so shep_doa_empty() ends it. It raises the game's own game over flag: map_restart(0) crashed the server.

autoexec function shep_doa_init()
{
    level thread shep_doa_main();
}

function shep_doa_main()
{
    level.cuk_port = getdvarstring("net_port");
    level.cuk_dir = "cuk/" + level.cuk_port;
    level.cuk_map = getdvarstring("mapname");
    if (level.cuk_map != "cp_doa_bo3")
        return;
    level.cuk_hr_file = level.cuk_dir + "/highrounds.txt";
    level.cuk_live_file = level.cuk_dir + "/currentround.txt";
    if (!directoryexists("cuk"))
        mkdir("cuk");
    if (!directoryexists(level.cuk_dir))
        mkdir(level.cuk_dir);

    cuk_hr_load();
    if (!fileexists(level.cuk_hr_file))
        cuk_hr_save();

    level thread shep_doa_rounds();
    level thread shep_doa_empty();
    level thread cuk_join_watch();
}

function shep_doa_running()
{
    return isdefined(level.doa) && isdefined(level.doa.round_number) && cuk_flag_set("doa_game_is_running") && !cuk_flag_set("doa_game_is_over");
}

// the record is the round reached, saved as each new round starts, until the game's own game over
function shep_doa_rounds()
{
    for (;;)
    {
        while (!shep_doa_running())
            wait 0.05;
        level.round_number = level.doa.round_number;
        level.cuk_round_skipped = undefined;
        level thread cuk_live_round();
        level thread cuk_live_clear("end_game");
        last = -1;
        while (shep_doa_running())
        {
            level.round_number = level.doa.round_number;
            if (level.round_number != last && getplayers().size > 0)
            {
                // a jump of more than one round isn't played: no records for the rest of this game
                if (last >= 1 && level.round_number > last + 1)
                    level.cuk_round_skipped = true;
                last = level.round_number;
                if (last >= 2)
                    cuk_hr_check(last);
            }
            wait 0.05;
        }
        level notify("end_game");
    }
}

function shep_doa_empty()
{
    played = false;
    empty = 0;
    for (;;)
    {
        wait 1;
        if (getplayers().size > 0)
        {
            played = true;
            empty = 0;
            continue;
        }
        if (!played || !shep_doa_running())
            continue;
        empty++;
        if (empty >= 20)
        {
            played = false;
            empty = 0;
            logprint("shep_doa: empty for 20 s, new game\n");
            level.flag["doa_game_is_over"] = true;
            level notify("doa_game_is_over");
        }
    }
}

// ---------------------------------------------------------------- shared with shep_stats.gsc from here on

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

function cuk_flag_set(name)
{
    return isdefined(level.flag) && isdefined(level.flag[name]) && level.flag[name];
}
