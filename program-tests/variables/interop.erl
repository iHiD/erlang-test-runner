-module(interop).
-export([connect/0, exec/3, exec/4, parse_transform/2]).

exec(Name, Line, Args) ->
    exec(Name, Line, Args, string).

exec(Name, Line, Args, Returns) ->
    Call = lists:join("\t", [text(Name), integer_to_list(Line) | [text(Arg) || Arg <- Args]]),
    Ref = make_ref(),
    server() ! {self(), Ref, [Call, "\n"]},
    receive
        {Ref, Value} -> convert(Returns, Value)
    end.

text(Value) when is_binary(Value) -> Value;
text(Value) when is_atom(Value) -> atom_to_list(Value);
text(Value) when is_integer(Value) -> integer_to_list(Value);
text(Value) when is_float(Value) -> io_lib:format("~p", [Value]);
text(Value) -> unicode:characters_to_binary(Value).

convert(none, _) -> ok;
convert(boolean, Value) -> Value =:= <<"true">>;
convert(number, Value) -> binary_to_integer(Value);
convert(_, Value) -> unicode:characters_to_list(Value).

%% Opens the pipes and sends program_started, if no call has done so yet.
%% A runner that sends its own events on the calls pipe calls this before main:main/0,
%% so that program_started comes first. It returns once program_started has its reply.
connect() ->
    Ref = make_ref(),
    server() ! {self(), Ref, connect},
    receive
        {Ref, ok} -> ok
    end.

%% One process holds both pipes, because only the process that opens a raw file can use it.
%% Erlang runs no code before main:main/0, so the first call or connect/0 starts that process.
server() ->
    case whereis(?MODULE) of
        undefined ->
            Pid = spawn(fun open/0),
            try register(?MODULE, Pid) of
                true ->
                    Pid ! start,
                    Pid
            catch
                error:badarg ->
                    exit(Pid, kill),
                    server()
            end;
        Pid ->
            Pid
    end.

open() ->
    receive
        start -> ok
    end,
    {ok, Calls} = file:open(os:getenv("INTEROP_CALLS"), [write, raw]),
    {ok, Replies} = file:open(os:getenv("INTEROP_REPLIES"), [read, raw, binary]),
    request(Calls, Replies, "program_started\t0\n"),
    serve(Calls, Replies).

serve(Calls, Replies) ->
    receive
        {From, Ref, connect} ->
            From ! {Ref, ok};
        {From, Ref, Call} ->
            From ! {Ref, request(Calls, Replies, Call)}
    end,
    serve(Calls, Replies).

request(Calls, Replies, Call) ->
    ok = file:write(Calls, Call),
    case binary:split(read_line(Replies, <<>>), <<"\t">>) of
        [<<"ok">>, Value] -> Value;
        [<<"ok">>] -> <<>>;
        [<<"done">> | _] -> halt(0);
        _ -> halt(1)
    end.

%% Erlang's line readers wait for a full buffer or the end of the file, so they would never return a reply.
read_line(Replies, Line) ->
    case file:read(Replies, 1) of
        {ok, <<"\n">>} -> Line;
        {ok, Byte} -> read_line(Replies, <<Line/binary, Byte/binary>>);
        _ -> Line
    end.

%% A function gives no dependable way to find its caller's line at run time,
%% because a call in the last position of a function leaves nothing on the stack.
%% So the compiler rewrites each call to one of a world's functions, such as move(),
%% into interop:exec(move, Line, [], none). The world's header lists the functions.
parse_transform(Forms, _Options) ->
    Defined = [{Name, Arity} || {function, _, Name, Arity, _} <- Forms],
    Functions = [Function
                 || {attribute, _, interop_functions, List} <- Forms,
                    {Name, Arity, _} = Function <- List,
                    not lists:member({Name, Arity}, Defined)],
    rewrite(Forms, Functions).

rewrite({call, Anno, {atom, _, Name} = Callee, Args}, Functions) ->
    case lists:keyfind(Name, 1, Functions) of
        {Name, Arity, Returns} when Arity =:= length(Args) ->
            exec_call(Anno, Name, list(Anno, rewrite(Args, Functions)), Returns);
        _ ->
            {call, Anno, Callee, rewrite(Args, Functions)}
    end;
rewrite({'fun', Anno, {function, Name, Arity}} = Fun, Functions) ->
    case lists:keyfind(Name, 1, Functions) of
        {Name, Arity, Returns} ->
            Vars = [{var, Anno, list_to_atom("InteropArg" ++ integer_to_list(N))}
                    || N <- lists:seq(1, Arity)],
            Body = exec_call(Anno, Name, list(Anno, Vars), Returns),
            {'fun', Anno, {clauses, [{clause, Anno, Vars, [], [Body]}]}};
        _ ->
            Fun
    end;
rewrite(Tuple, Functions) when is_tuple(Tuple) ->
    list_to_tuple(rewrite(tuple_to_list(Tuple), Functions));
rewrite([Head | Tail], Functions) ->
    [rewrite(Head, Functions) | rewrite(Tail, Functions)];
rewrite(Other, _Functions) ->
    Other.

exec_call(Anno, Name, Args, Returns) ->
    {call, Anno, {remote, Anno, {atom, Anno, ?MODULE}, {atom, Anno, exec}},
     [{atom, Anno, Name}, {integer, Anno, erl_anno:line(Anno)}, Args, {atom, Anno, Returns}]}.

list(Anno, []) -> {nil, Anno};
list(Anno, [Head | Tail]) -> {cons, Anno, Head, list(Anno, Tail)}.
