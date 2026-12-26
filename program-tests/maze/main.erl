-module(main).
-export([main/0]).
-include("maze.hrl").

main() ->
    io:format("Starting~n"),
    walk(),
    turn_left(),
    io:format("Finished~n").

walk() ->
    case can_move() of
        true ->
            move(),
            walk();
        false ->
            ok
    end.
