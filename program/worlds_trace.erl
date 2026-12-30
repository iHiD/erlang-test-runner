%% Sends each line of main.erl that runs as @line_started, and each variable
%% it binds as @variable_changed, on the calls pipe in INTEROP_CALLS.
%%
%% bin/build-program.sh calls build/0, which builds the program as `erl -make`
%% does, then compiles main.erl again with this module as a parse transform.
%% The transform adds a call to line/1 before each expression of every body,
%% and a call to var/3 for each variable that an expression binds. Every node
%% in the code keeps its line, so the calls move nothing. bin/run-program.sh
%% calls main/0, which opens the pipe and runs main:main/0.
-module(worlds_trace).
-export([build/0, parse_transform/2]).
-export([main/0, run/1, line/1, var/3]).

-define(LINE_LIMIT, 10000).

%% ---------------------------------------------------------------------
%% Building

%% The program is first built as written, so the compiler's errors and
%% warnings describe the student's code. If the traced build fails, the plain
%% build stays, and bin/run-program.sh leaves programs.executed_lines out of
%% @launched.
build() ->
    case make:all() of
        up_to_date ->
            case compile:file("main.erl", [{parse_transform, ?MODULE}, return_errors]) of
                {ok, _} -> ok;
                _ -> ok = filelib:ensure_dir(".worlds/untraced"),
                     ok = file:write_file(".worlds/untraced", <<>>)
            end,
            erlang:halt(0);
        error ->
            erlang:halt(1)
    end.

%% ---------------------------------------------------------------------
%% The rewrite

%% Only main.erl is traced. The forms hold an error if main.erl didn't parse.
parse_transform(Forms, _Options) ->
    Main = lists:any(fun({attribute, _, module, main}) -> true; (_) -> false end, Forms),
    Broken = lists:keymember(error, 1, Forms),
    case Main andalso not Broken of
        true ->
            put(worlds_trace_temporaries, 0),
            [form(F) || F <- Forms];
        false ->
            Forms
    end.

form({function, Anno, Name, Arity, Clauses}) ->
    {function, Anno, Name, Arity, [clause(C, [], none) || C <- Clauses]};
form(Other) ->
    Other.

%% The variables bound by a clause's patterns are sent on the clause's line,
%% before its body runs. For a function, those are its parameters.
%% Previous is the line already sent when the clause's body starts: the line
%% of the case or try that holds it, or none for a function or a fun, which
%% runs when it is called.
clause({clause, Anno, Patterns, Guards, Body}, Bound0, Previous) ->
    New = pattern_vars(Patterns) -- Bound0,
    Bound = lists:usort(Bound0 ++ New),
    Line = erl_anno:line(Anno),
    {clause, Anno, Patterns, Guards, [var_call(Line, V) || V <- New] ++ body(Body, Bound, Previous)}.

%% Each expression of a body gets a line call before it, unless it is on the
%% same line as the one before. A match that binds new variables gets a var
%% call for each one after it. Nothing is added after a body's last
%% expression, so a call in last position stays a tail call. If the last
%% expression is a match that binds variables, its value is kept in a
%% temporary variable while they are sent.
body([], _Bound, _Previous) ->
    [];
body([Expression0 | Rest], Bound, Previous) ->
    Anno = element(2, Expression0),
    Line = erl_anno:line(Anno),
    Expression = expr(Expression0, Bound, Line),
    Before = case Line of
                 Previous -> [];
                 _ -> [line_call(Line)]
             end,
    New = case Expression of
              {match, _, Pattern, _} -> pattern_vars([Pattern]) -- Bound;
              {maybe_match, _, Pattern, _} -> pattern_vars([Pattern]) -- Bound;
              _ -> []
          end,
    Vars = [var_call(Line, V) || V <- New],
    case Rest of
        [] when New =:= [] ->
            Before ++ [Expression];
        %% `?=` can't be nested in another match.
        [] when element(1, Expression) =:= maybe_match ->
            Before ++ [Expression];
        [] ->
            Temporary = {var, Anno, temporary()},
            Before ++ [{match, Anno, Temporary, Expression}] ++ Vars ++ [Temporary];
        _ ->
            Before ++ [Expression] ++ Vars ++ body(Rest, lists:usort(Bound ++ bound_by(Expression0)), Line)
    end.

%% Walks into an expression to trace the bodies inside it. Line is the line
%% of the body's expression that holds it, which has just been sent, so a body
%% that starts on the same line doesn't send it again.
expr({'case', Anno, Expression, Clauses}, Bound, Line) ->
    {'case', Anno, expr(Expression, Bound, Line), [clause(C, Bound, Line) || C <- Clauses]};
expr({'if', Anno, Clauses}, Bound, Line) ->
    {'if', Anno, [clause(C, Bound, Line) || C <- Clauses]};
expr({'receive', Anno, Clauses}, Bound, Line) ->
    {'receive', Anno, [clause(C, Bound, Line) || C <- Clauses]};
expr({'receive', Anno, Clauses, Timeout, After}, Bound, Line) ->
    {'receive', Anno, [clause(C, Bound, Line) || C <- Clauses], expr(Timeout, Bound, Line), body(After, Bound, Line)};
expr({block, Anno, Body}, Bound, Line) ->
    {block, Anno, body(Body, Bound, Line)};
expr({'try', Anno, Body, Clauses, Catches, After}, Bound, Line) ->
    {'try', Anno, body(Body, Bound, Line),
     [clause(C, Bound, Line) || C <- Clauses],
     [clause(C, Bound, Line) || C <- Catches],
     body(After, Bound, Line)};
expr({'maybe', Anno, Body}, Bound, Line) ->
    {'maybe', Anno, body(Body, Bound, Line)};
expr({'maybe', Anno, Body, {'else', ElseAnno, Clauses}}, Bound, Line) ->
    {'maybe', Anno, body(Body, Bound, Line), {'else', ElseAnno, [clause(C, Bound, Line) || C <- Clauses]}};
%% A fun's parameters are new variables, even if a variable outside has the same name.
expr({'fun', Anno, {clauses, Clauses}}, Bound, _Line) ->
    {'fun', Anno, {clauses, [clause(C, Bound -- clause_vars(C), none) || C <- Clauses]}};
expr({named_fun, Anno, Name, Clauses}, Bound, _Line) ->
    {named_fun, Anno, Name, [clause(C, Bound -- clause_vars(C), none) || C <- Clauses]};
expr(Tuple, Bound, Line) when is_tuple(Tuple) ->
    list_to_tuple([expr(X, Bound, Line) || X <- tuple_to_list(Tuple)]);
expr(List, Bound, Line) when is_list(List) ->
    [expr(X, Bound, Line) || X <- List];
expr(Other, _Bound, _Line) ->
    Other.

line_call(Line) ->
    call(Line, line, [{integer, anno(Line), Line}]).

var_call(Line, Name) ->
    call(Line, var, [{integer, anno(Line), Line}, {atom, anno(Line), Name}, {var, anno(Line), Name}]).

call(Line, Function, Args) ->
    Anno = anno(Line),
    {call, Anno, {remote, Anno, {atom, Anno, ?MODULE}, {atom, Anno, Function}}, Args}.

%% Generated, so the compiler doesn't warn about the code the rewrite adds.
anno(Line) -> erl_anno:set_generated(true, erl_anno:new(Line)).

temporary() ->
    N = get(worlds_trace_temporaries),
    put(worlds_trace_temporaries, N + 1),
    list_to_atom("WorldsTrace__" ++ integer_to_list(N)).

clause_vars({clause, _, Patterns, _, _}) -> pattern_vars(Patterns).

pattern_vars(Patterns) ->
    lists:usort([V || V <- vars(Patterns), hd(atom_to_list(V)) =/= $_]).

vars({var, _, V}) -> [V];
vars(T) when is_tuple(T) -> vars(tuple_to_list(T));
vars(L) when is_list(L) -> lists:append([vars(X) || X <- L]);
vars(_) -> [].

%% The variables an expression leaves bound. Those inside funs and
%% comprehensions stay inside them.
bound_by({'fun', _, _}) -> [];
bound_by({named_fun, _, _, _}) -> [];
bound_by({lc, _, _, _}) -> [];
bound_by({bc, _, _, _}) -> [];
bound_by({mc, _, _, _}) -> [];
bound_by({var, _, '_'}) -> [];
bound_by({var, _, V}) -> [V];
bound_by(T) when is_tuple(T) -> bound_by(tuple_to_list(T));
bound_by(L) when is_list(L) -> lists:append([bound_by(X) || X <- L]);
bound_by(_) -> [].

%% ---------------------------------------------------------------------
%% Running

main() ->
    run(fun main:main/0).

run(Program) ->
    start(),
    Program().

%% Opens the calls pipe once, as an ordinary file, which any process can
%% write to. Each write waits until the text is written, so the events stay in
%% order with the interop layer's calls. The interop layer connects first, so
%% program_started comes before the first line.
start() ->
    case os:getenv("INTEROP_CALLS") of
        Path when Path =:= false; Path =:= "" ->
            ok;
        Path ->
            {ok, Pipe} = file:open(Path, [append, binary]),
            persistent_term:put({?MODULE, pipe}, Pipe),
            persistent_term:put({?MODULE, lines}, counters:new(1, [atomics])),
            connect()
    end.

connect() ->
    _ = code:ensure_loaded(interop),
    case erlang:function_exported(interop, connect, 0) of
        true -> interop:connect();
        false -> ok
    end.

line(Line) ->
    case persistent_term:get({?MODULE, lines}, undefined) of
        undefined ->
            ok;
        Lines ->
            counters:add(Lines, 1, 1),
            case counters:get(Lines, 1) of
                N when N =< ?LINE_LIMIT -> send(["line_started", Line]);
                N when N =:= ?LINE_LIMIT + 1 -> send(["lines_stopped", Line]);
                _ -> ok
            end
    end.

%% A value is written as Erlang writes it in code, 20 levels deep at most.
var(Line, Name, Value) ->
    case persistent_term:get({?MODULE, lines}, undefined) of
        undefined ->
            ok;
        Lines ->
            case counters:get(Lines, 1) =< ?LINE_LIMIT of
                true -> send(["variable_changed", Line, Name, io_lib:format("~0tP", [Value, 20])]);
                false -> ok
            end
    end.

send(Fields) ->
    Pipe = persistent_term:get({?MODULE, pipe}),
    ok = file:write(Pipe, ["@", lists:join("\t", [escape(Field) || Field <- Fields]), "\n"]).

escape(Field) when is_integer(Field) -> integer_to_binary(Field);
escape(Field) when is_atom(Field) -> atom_to_binary(Field);
escape(Field) ->
    lists:foldl(fun({From, To}, Text) -> binary:replace(Text, From, To, [global]) end,
                unicode:characters_to_binary(Field),
                [{<<"\\">>, <<"\\\\">>}, {<<"\t">>, <<"\\t">>}, {<<"\n">>, <<"\\n">>}, {<<"\r">>, <<"\\r">>}]).
