#!/usr/bin/env sh

# Synopsis:
# Build the program in a folder once, so bin/run-program.sh can run it any number of times.

# Arguments:
# $1: path to the folder that holds the program, with main.erl as its entry file

# Output:
# The compiler's errors and warnings on the error output, and its exit code.
# The compiled modules are left in the folder as .beam files, and the runner's
# own modules from program/ in the folder's .worlds folder.
# main.beam is built with worlds_stdout, which gives each print its line.

# Example:
# ./bin/build-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\ttests.results_per_test\tprograms.stdout\tprograms.stdout_per_line\n' > "${INTEROP_CALLS}"
fi

runner_dir=$(cd "$(dirname "$0")/.." && pwd)

cd "$1" || exit 1

# Without an Emakefile in the folder, this compiles every .erl file in it.
# With one, it compiles the modules in the order the Emakefile gives.
# The runner's modules are compiled first, in the same Erlang, which saves
# starting Erlang twice.
output=$(WORLDS_RUNNER_DIR="${runner_dir}" erl -noinput -eval '
    Modules = filelib:wildcard(filename:join(os:getenv("WORLDS_RUNNER_DIR"), "program/*.erl")),
    ok = filelib:ensure_path(".worlds"),
    [{ok, _} = compile:file(Module, [{outdir, ".worlds"}, report]) || Module <- Modules],
    true = code:add_patha(".worlds"),
    worlds_stdout:build().' 2>&1)
exit_code=$?

# The build prints a "Recompile:" line for each module, which isn't the compiler's.
printf '%s\n' "${output}" | grep -v -e '^Recompile: ' -e '^$' >&2

exit ${exit_code}
