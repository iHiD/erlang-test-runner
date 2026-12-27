#!/usr/bin/env sh

# Synopsis:
# Build the program in a folder once, so bin/run-program.sh can run it any number of times.

# Arguments:
# $1: path to the folder that holds the program, with main.erl as its entry file

# Output:
# The compiler's errors and warnings on the error output, and its exit code.
# The compiled modules are left in the folder as .beam files.

# Example:
# ./bin/build-program.sh path/to/program/folder/

if [ -z "$1" ]; then
    echo "usage: ./bin/build-program.sh path/to/program/folder/" >&2
    exit 1
fi

if [ -n "${INTEROP_CALLS:-}" ]; then
    printf '@launched\ttests.results_per_test\tprograms.stdout\n' > "${INTEROP_CALLS}"
fi

cd "$1" || exit 1

# Without an Emakefile in the folder, this compiles every .erl file in it.
# With one, it compiles the modules in the order the Emakefile gives.
output=$(erl -noinput -make 2>&1)
exit_code=$?

# The build prints a "Recompile:" line for each module, which isn't the compiler's.
printf '%s\n' "${output}" | grep -v -e '^Recompile: ' -e '^$' >&2

exit ${exit_code}
