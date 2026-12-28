-module(main).
-export([main/0]).
-include("maze.hrl").

main() ->
    move(),
    Steps = count(3),
    io:format("~p~n", [Steps]).

count(N) ->
    Steps = check(N),
    Steps + 1.

check(N) ->
    {ok, Steps} = {N, N},
    Steps.
