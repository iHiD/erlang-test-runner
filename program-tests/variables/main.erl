-module(main).
-export([main/0]).
-include("maze.hrl").

main() ->
    Steps = walk(0),
    {Name, _} = {"maze", Steps},
    turn_left(),
    Name.

walk(Count) ->
    case can_move() of
        true ->
            move(),
            walk(Count + 1);
        false ->
            Count
    end.
