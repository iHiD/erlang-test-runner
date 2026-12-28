%% Sends each print of a student's program on the calls pipe in INTEROP_CALLS,
%% as @stdout_written with the line of main.erl that printed it.
%%
%% Every print on the BEAM is a message to the printing process's group
%% leader, which replies once the text is written. run/1 puts a group leader in
%% front of the program that sends each print on the pipe before it replies, so
%% prints reach the pipe in order with the program's calls.
%%
%% The group leader can't learn the line from the stack, because a print in
%% the last position of a function leaves no frame for that function. So
%% bin/build-program.sh compiles main.erl with this module as a parse
%% transform, which turns each io print call into print_at/4 with its line.
%% print_at/4 keeps the line in the process dictionary while the print runs.
-module(worlds_stdout).
-export([build/0, parse_transform/2]).
-export([main/0, run/1, print_at/4]).

-define(PRINTERS, [format, fwrite, put_chars, write, nl]).

%% ---------------------------------------------------------------------
%% Building

%% The program is first built as written, because the compiler checks the
%% format strings of io:format/2 and warns about them. If the second compile
%% fails, the plain build stays and its prints are sent with no line.
build() ->
    case make:all() of
        up_to_date ->
            _ = compile:file("main.erl", [{parse_transform, ?MODULE}, return_errors]),
            erlang:halt(0);
        error ->
            erlang:halt(1)
    end.

%% ---------------------------------------------------------------------
%% The rewrite

%% Only main.erl is rewritten. The forms hold an error if main.erl didn't parse.
parse_transform(Forms, _Options) ->
    Main = lists:any(fun({attribute, _, module, main}) -> true; (_) -> false end, Forms),
    case Main andalso not lists:keymember(error, 1, Forms) of
        true -> rewrite(Forms);
        false -> Forms
    end.

%% io:format("~p~n", [X]) on line 7 becomes
%% worlds_stdout:print_at(7, io, format, ["~p~n", [X]]).
rewrite({call, Anno, {remote, _, {atom, _, io}, {atom, _, Function}}, Args}) ->
    case lists:member(Function, ?PRINTERS) of
        true ->
            {call, Anno, {remote, Anno, {atom, Anno, ?MODULE}, {atom, Anno, print_at}},
             [{integer, Anno, erl_anno:line(Anno)}, {atom, Anno, io}, {atom, Anno, Function}, list(Anno, rewrite(Args))]};
        false ->
            {call, Anno, {remote, Anno, {atom, Anno, io}, {atom, Anno, Function}}, rewrite(Args)}
    end;
%% fun io:format/2 becomes a fun that calls print_at/4 on the line of the fun.
rewrite({'fun', Anno, {function, {atom, _, io}, {atom, _, Function}, {integer, _, Arity}}} = Fun) ->
    case lists:member(Function, ?PRINTERS) of
        true ->
            Vars = [{var, Anno, list_to_atom("WorldsStdout__" ++ integer_to_list(N))} || N <- lists:seq(1, Arity)],
            Call = {call, Anno, {remote, Anno, {atom, Anno, ?MODULE}, {atom, Anno, print_at}},
                    [{integer, Anno, erl_anno:line(Anno)}, {atom, Anno, io}, {atom, Anno, Function}, list(Anno, Vars)]},
            {'fun', Anno, {clauses, [{clause, Anno, Vars, [], [Call]}]}};
        false ->
            Fun
    end;
rewrite(Tuple) when is_tuple(Tuple) ->
    list_to_tuple(rewrite(tuple_to_list(Tuple)));
rewrite(List) when is_list(List) ->
    [rewrite(X) || X <- List];
rewrite(Other) ->
    Other.

list(Anno, []) -> {nil, Anno};
list(Anno, [Head | Tail]) -> {cons, Anno, Head, list(Anno, Tail)}.

%% ---------------------------------------------------------------------
%% The call the rewrite adds

print_at(Line, Module, Function, Args) ->
    Outer = put({?MODULE, line}, Line),
    try
        apply(Module, Function, Args)
    catch
        %% The error names the program's own call, as it would without the rewrite.
        Class:Reason:Stack ->
            erlang:raise(Class, Reason, [Frame || Frame <- Stack, element(1, Frame) =/= ?MODULE])
    after
        case Outer of
            undefined -> erase({?MODULE, line});
            _ -> put({?MODULE, line}, Outer)
        end
    end.

%% ---------------------------------------------------------------------
%% Running

main() ->
    run(fun main:main/0).

%% Runs the program with the group leader, which the processes it spawns
%% inherit. The interop layer connects first, so program_started comes before
%% the first print.
run(Program) ->
    case os:getenv("INTEROP_CALLS") of
        Path when Path =:= false; Path =:= "" ->
            Program();
        Path ->
            Original = group_leader(),
            Self = self(),
            Leader = spawn_link(fun() -> leader(open(Path, Self), Original) end),
            receive
                {Leader, opened} -> ok
            end,
            group_leader(Leader, self()),
            connect(),
            try
                Program()
            after
                group_leader(Original, self())
            end
    end.

open(Path, Parent) ->
    {ok, Pipe} = file:open(Path, [append, raw, binary]),
    Parent ! {self(), opened},
    Pipe.

connect() ->
    _ = code:ensure_loaded(interop),
    case erlang:function_exported(interop, connect, 0) of
        true -> interop:connect();
        false -> ok
    end.

%% ---------------------------------------------------------------------
%% The group leader

%% A request that isn't a print, such as reading input, goes to the original
%% group leader, which replies straight to the program.
leader(Pipe, Original) ->
    receive
        {io_request, From, ReplyAs, Request} = Message ->
            case text(Request) of
                {ok, <<>>} ->
                    From ! {io_reply, ReplyAs, ok};
                {ok, Text} ->
                    ok = file:write(Pipe, ["@stdout_written\t", line(From), "\t", escape(Text), "\n"]),
                    From ! {io_reply, ReplyAs, ok};
                {error, _} = Error ->
                    From ! {io_reply, ReplyAs, Error};
                forward ->
                    Original ! Message
            end;
        _ ->
            ok
    end,
    leader(Pipe, Original).

text({put_chars, Encoding, Chars}) ->
    binary(Encoding, Chars);
text({put_chars, Encoding, Module, Function, Args}) ->
    try apply(Module, Function, Args) of
        Chars -> binary(Encoding, Chars)
    catch
        _:_ -> {error, Function}
    end;
text({put_chars, Chars}) ->
    binary(latin1, Chars);
text({put_chars, Module, Function, Args}) ->
    text({put_chars, latin1, Module, Function, Args});
text({requests, Requests}) ->
    Texts = [text(Request) || Request <- Requests],
    case lists:all(fun({ok, _}) -> true; (_) -> false end, Texts) of
        true -> {ok, << <<Text/binary>> || {ok, Text} <- Texts >>};
        false -> forward
    end;
text(_) ->
    forward.

binary(Encoding, Chars) ->
    case unicode:characters_to_binary(Chars, Encoding) of
        Binary when is_binary(Binary) -> {ok, Binary};
        _ -> {error, put_chars}
    end.

%% The printing process waits for the reply, so its dictionary still holds
%% the line set by print_at/4. A print the rewrite didn't see has no line.
line(Pid) ->
    case erlang:process_info(Pid, dictionary) of
        {dictionary, Dictionary} ->
            case lists:keyfind({?MODULE, line}, 1, Dictionary) of
                {_, Line} -> integer_to_binary(Line);
                false -> <<>>
            end;
        _ ->
            <<>>
    end.

escape(Text) ->
    lists:foldl(fun({From, To}, Acc) -> binary:replace(Acc, From, To, [global]) end, Text,
                [{<<"\\">>, <<"\\\\">>}, {<<"\t">>, <<"\\t">>}, {<<"\n">>, <<"\\n">>}, {<<"\r">>, <<"\\r">>}]).
