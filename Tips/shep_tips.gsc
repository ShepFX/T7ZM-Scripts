// [Shep] Tells players about the map vote (28 Dec 2026): on their first spawn of a game, and to everyone
// every 10 minutes. The other tips (.afk, .lock, .counter, shep.rip) come from the Shep core.

autoexec function shep_tips_init()
{
    level thread shep_tips_watch();
    level thread shep_tips_repeat();
}

// a check every 2 seconds, so a missed "connected" can't leave a player without the message
function shep_tips_watch()
{
    for (;;)
    {
        wait 2;
        players = getplayers();
        for (i = 0; i < players.size; i++)
        {
            if (!isdefined(players[i]) || isdefined(players[i].shep_tips_shown) || !isalive(players[i]))
                continue;
            players[i].shep_tips_shown = true;
            players[i] thread shep_tips_show(6);
        }
    }
}

function shep_tips_show(delay)
{
    self endon("disconnect");
    wait delay;
    self iprintlnbold("^2Map vote:^7 type ^2.map^7 in chat to change map");
    wait 3;
    self iprintln("^7Or name one: ^2.map kino^7   Restart: ^2.restart");
}

function shep_tips_repeat()
{
    for (;;)
    {
        wait 600;
        players = getplayers();
        for (i = 0; i < players.size; i++)
            if (isdefined(players[i]))
                players[i] iprintln("^2Map vote:^7 type ^2.map^7 to vote for another map, or ^2.map kino^7 for one by name");
    }
}
