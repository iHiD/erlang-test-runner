#!/usr/bin/env sh

# Synopsis:
# Build the program in a folder once, so bin/run-program.sh can run it any number of times.

# Arguments:
# $1: path to the folder that holds the program, with main.erl as its entry file

# Output:
# The compiler's errors and warnings on the error output, and its exit code.
# The compiled modules are left in the folder as .beam files.
# If INTEROP_CALLS is set, each error in main.erl is also sent on the calls pipe
# as @error_raised.
# main.beam is built with worlds_trace, which sends each line that runs, and
# worlds_stdout, which gives each print its line.

# Example:
# ./bin/build-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

# The build keeps this end of the calls pipe open, so a caller that reads the
# pipe until it closes also reads the errors sent after this line.
if [ -n "${INTEROP_CALLS:-}" ]; then
    exec 9> "${INTEROP_CALLS}"
    printf '@launched\ttests.results_per_test\tprograms.stdout\tprograms.structured_errors\tprograms.executed_lines\tprograms.stdout_per_line\n' >&9
fi

runner_dir=$(cd "$(dirname "$0")/.." && pwd)

cd "$1" || exit 1

# Without an Emakefile in the folder, this compiles every .erl file in it.
# With one, it compiles the modules in the order the Emakefile gives.
# The image compiled the runner's modules in program/ into program/ebin.
output=$(erl -noinput -pa "${runner_dir}/program/ebin" -eval 'worlds_build:build().' 2>&1)
exit_code=$?

# The build prints a "Recompile:" line for each module, which isn't the compiler's.
printf '%s\n' "${output}" | grep -v -e '^Recompile: ' -e '^$' >&2

exit ${exit_code}
