#!/usr/bin/env sh

# Synopsis:
# Run the program that bin/build-program.sh built, once.

# Arguments:
# $1: path to the folder that holds the built program

# The caller sets INTEROP_CALLS and INTEROP_REPLIES to the paths of two named
# pipes, and the program's library uses them.

# Output:
# The program's output, error output and exit code.
# If INTEROP_CALLS is set, each line of main.erl that runs is also sent on the
# calls pipe as @line_started, and each variable it binds as @variable_changed.

# Example:
# INTEROP_CALLS=/tmp/calls INTEROP_REPLIES=/tmp/replies ./bin/run-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/run-program.sh path/to/program/folder/" >&2
    exit 1
fi

# The program inherits this open end of the calls pipe, so a caller that reads
# the pipe until it closes also reads the program's calls.
# If the traced build of main.erl failed, the program runs untraced.
if [ -n "${INTEROP_CALLS:-}" ]; then
    exec 9> "${INTEROP_CALLS}"
    if [ -f "$1/.worlds/untraced" ]; then
        printf '@launched\ttests.results_per_test\tprograms.stdout\n' >&9
    else
        printf '@launched\ttests.results_per_test\tprograms.stdout\tprograms.executed_lines\n' >&9
    fi
fi

runner_dir=$(cd "$(dirname "$0")/.." && pwd)

cd "$1" || exit 1

if [ ! -f main.beam ]; then
    echo "main.beam is missing. Build the program with bin/build-program.sh first." >&2
    exit 1
fi

# A program that crashes would otherwise spend its time writing erl_crash.dump.
export ERL_CRASH_DUMP_SECONDS=0

# worlds_trace opens the calls pipe for the line events, then runs main:main/0.
exec erl -noinput -pa "${runner_dir}/program/ebin" -s worlds_trace main -s init stop
