%% Sends the errors of a student's program on the calls pipe in INTEROP_CALLS,
%% as @error_raised and @error_frame_added.
%%
%% bin/build-program.sh calls build/0, which builds the program as `erl -make`
%% does and sends any errors in main.erl. bin/run-program.sh calls main/0,
%% which runs main:main/0 and sends the error if the program crashes.
-module(worlds_errors).
-export([build/0, compile_errors/0, main/0, run/1]).

%% ---------------------------------------------------------------------
%% Building

%% With type optimisation, the compiler turns a call it can prove will fail
%% into a tail call, so the callers' frames vanish from the stack.
build() ->
    case make:all([no_type_opt]) of
        up_to_date ->
            erlang:halt(0);
        error ->
            compile_errors(),
            erlang:halt(1)
    end.

%% make:all/0 has already printed the errors, so this compiles main.erl again
%% to get them as data. If the failure was in another module, main.erl may
%% compile, and then there is nothing to send.
compile_errors() ->
    case compile:file("main.erl", [binary, return_errors]) of
        {error, Errors, _Warnings} ->
            Infos = [{Location, Module, Description}
                     || {File, Infos} <- Errors, filename:basename(File) =:= "main.erl",
                        {Location, Module, Description} <- Infos],
            [compile_error(Info) || Info <- first_syntax_error(Infos)];
        _ ->
            ok
    end.

%% After a syntax error the compiler goes on, and reports knock-on errors such
%% as "function main/0 undefined" for the function that didn't parse.
first_syntax_error(Infos) ->
    case [Info || {_, Module, _} = Info <- Infos, kind(Module) =:= "syntax"] of
        [First | _] -> [First];
        [] -> Infos
    end.

compile_error({Location, Module, Description}) ->
    Message = unicode:characters_to_binary(Module:format_error(Description)),
    {Line, Column} = case Location of
                         {L, C} -> {L, C};
                         L when is_integer(L) -> {L, none};
                         _ -> {none, none}
                     end,
    Raw = ["main.erl", [[":", integer_to_list(N)] || N <- [Line, Column], is_integer(N)], ": ", Message],
    StartColumn = case Column of
                      none -> [];
                      _ -> ["start_column", Column]
                  end,
    send(["error_raised", kind(Module), Line, compile_type(Module, Description), Message, "file", "main.erl"]
         ++ StartColumn ++ ["raw", Raw]).

kind(erl_scan) -> "syntax";
kind(erl_parse) -> "syntax";
kind(_) -> "compile".

%% A syntax error has no name of its own. Other errors are tagged, such as
%% unbound_var in {unbound_var, 'Z'}.
compile_type(Module, Description) ->
    case kind(Module) of
        "syntax" -> "";
        _ when is_atom(Description) -> Description;
        _ when is_tuple(Description), is_atom(element(1, Description)) -> element(1, Description);
        _ -> Module
    end.

%% ---------------------------------------------------------------------
%% Running

main() ->
    run(fun main:main/0).

%% Runs the program. If it crashes, this sends the error, prints Erlang's own
%% description of it on the error output, and stops with exit code 1.
run(Program) ->
    %% The BEAM keeps 8 frames of a stack by default.
    erlang:system_flag(backtrace_depth, 64),
    try
        Program()
    catch
        exit:normal ->
            ok;
        Class:Reason:Stack ->
            runtime_error(Class, Reason, Stack),
            erlang:halt(1)
    end.

%% The stack has a frame for each call that was still running in main.erl,
%% innermost first. A call in the last position of a function leaves no frame.
runtime_error(Class, Reason, FullStack) ->
    Stack = lists:takewhile(fun(Frame) -> not runner(element(1, Frame)) end, FullStack),
    Raw = unicode:characters_to_binary(erl_error:format_exception(Class, Reason, Stack)),
    io:put_chars(standard_error, [Raw, "\n"]),
    Frames = [{Line, function(Function, Arity)}
              || {main, Function, Arity, Location} <- Stack,
                 Line <- [proplists:get_value(line, Location)], is_integer(Line)],
    Line = case Frames of
               [{First, _} | _] -> First;
               [] -> none
           end,
    send(["error_raised", "runtime", Line, runtime_type(Class, Reason), message(Raw),
          "file", "main.erl", "raw", Raw]),
    [send(["error_frame_added", FrameLine, "main.erl", Name]) || {FrameLine, Name} <- Frames],
    ok.

%% The stack below the program's frames is the runner's own modules, then Erlang's start.
runner(Module) -> lists:prefix("worlds_", atom_to_list(Module)).

%% badmatch in {badmatch, 3}, badarg, or the class of a throw or an exit.
runtime_type(error, Reason) when is_atom(Reason) -> Reason;
runtime_type(error, Reason) when is_tuple(Reason), is_atom(element(1, Reason)) -> element(1, Reason);
runtime_type(Class, _) -> Class.

%% The first line of Erlang's description, such as "no match of right hand
%% side value 3", without "exception error: " in front.
message(Raw) ->
    [First | _] = binary:split(Raw, <<"\n">>),
    case re:run(First, <<"^exception [a-z]+: (.*)$">>, [{capture, all_but_first, binary}, unicode]) of
        {match, [Message]} -> Message;
        nomatch -> First
    end.

function(Function, Arity) when is_list(Arity) -> function(Function, length(Arity));
function(Function, Arity) -> io_lib:format("main:~tw/~b", [Function, Arity]).

%% ---------------------------------------------------------------------
%% The calls pipe

send(Fields) ->
    case os:getenv("INTEROP_CALLS") of
        Path when Path =:= false; Path =:= "" ->
            ok;
        Path ->
            {ok, Pipe} = file:open(Path, [append, raw, binary]),
            ok = file:write(Pipe, ["@", lists:join("\t", [escape(Field) || Field <- Fields]), "\n"]),
            ok = file:close(Pipe)
    end.

escape(none) -> <<>>;
escape(Field) when is_integer(Field) -> integer_to_binary(Field);
escape(Field) when is_atom(Field) -> atom_to_binary(Field);
escape(Field) ->
    lists:foldl(fun({From, To}, Text) -> binary:replace(Text, From, To, [global]) end,
                unicode:characters_to_binary(Field),
                [{<<"\\">>, <<"\\\\">>}, {<<"\t">>, <<"\\t">>}, {<<"\n">>, <<"\\n">>}, {<<"\r">>, <<"\\r">>}]).
