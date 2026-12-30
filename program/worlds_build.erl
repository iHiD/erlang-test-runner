%% Builds and runs a student's program with every feature of the runner:
%% worlds_errors, worlds_trace and worlds_stdout. Each of those modules has
%% its own build/0 and main/0 for a runner with that feature alone.
-module(worlds_build).
-export([build/0, main/0]).

%% The program is first built as written, so the compiler's errors and
%% warnings describe the student's code. Then main.erl is compiled again with
%% the line tracer and the print rewrite. If that fails, main.erl is compiled
%% with the print rewrite alone, and bin/run-program.sh leaves
%% programs.executed_lines out of @launched.
build() ->
    case make:all([no_type_opt]) of
        up_to_date ->
            Options = [no_type_opt, return_errors],
            case compile:file("main.erl", [{parse_transform, worlds_trace}, {parse_transform, worlds_stdout} | Options]) of
                {ok, _} ->
                    ok;
                _ ->
                    ok = filelib:ensure_dir(".worlds/untraced"),
                    ok = file:write_file(".worlds/untraced", <<>>),
                    _ = compile:file("main.erl", [{parse_transform, worlds_stdout} | Options])
            end,
            erlang:halt(0);
        error ->
            worlds_errors:compile_errors(),
            erlang:halt(1)
    end.

main() ->
    worlds_errors:run(fun() -> worlds_stdout:run(fun() -> worlds_trace:run(fun main:main/0) end) end).
