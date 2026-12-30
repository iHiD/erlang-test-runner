#!/usr/bin/env sh

# Synopsis:
# Test bin/build-program.sh and bin/run-program.sh by building the programs in
# program-tests/ and running them with a stand-in for the caller on the other
# end of the two named pipes.

# Output:
# Outputs what differs from the expected calls, output and exit codes.

# Example:
# ./bin/run-program-tests.sh

exit_code=0
work_dir=$(mktemp -d)

# Copies a program's folder to a place the build can write to, and builds it.
# $1: program folder
build_program() {
    rm -rf "${work_dir}/program"
    cp -r "$1" "${work_dir}/program"
    bin/build-program.sh "${work_dir}/program" > "${work_dir}/build-output" 2>&1
    build_exit_code=$?
}

# Builds a program with a reader on the calls pipe, and keeps every line it reads.
# $1: program folder
build_program_with_pipe() {
    rm -rf "${work_dir}/program" "${work_dir}/calls"
    cp -r "$1" "${work_dir}/program"
    mkfifo "${work_dir}/calls"
    cat "${work_dir}/calls" > "${work_dir}/build-calls" &
    INTEROP_CALLS="${work_dir}/calls" bin/build-program.sh "${work_dir}/program" > "${work_dir}/build-output" 2>&1
    build_exit_code=$?
    wait
}

# Runs the built program, records each call as name:line, and answers each one.
# It keeps each error event whole, in the order they came.
# The program can move twice, and the test chooses the reply to turn_left.
# $1: reply to turn_left
run_program() {
    rm -f "${work_dir}/calls" "${work_dir}/replies"
    mkfifo "${work_dir}/calls" "${work_dir}/replies"
    : > "${work_dir}/received"
    : > "${work_dir}/errors"

    INTEROP_CALLS="${work_dir}/calls" INTEROP_REPLIES="${work_dir}/replies" \
        bin/run-program.sh "${work_dir}/program" > "${work_dir}/output" 2> "${work_dir}/error-output" &
    program=$!

    # A program that never opens the pipes would leave these opens waiting, so they run in the background.
    (
        exec 3< "${work_dir}/calls" 4> "${work_dir}/replies"
        moves=0
        while IFS="$(printf '\t')" read -r name line <&3; do
            case "${name}" in
                @error_*) printf '%s\t%s\n' "${name}" "${line}" >> "${work_dir}/errors" ;;
                # printf, because echo in some shells turns the escaped \n of a print into a new line.
                *) printf '%s:%s\n' "${name}" "${line}" >> "${work_dir}/received" ;;
            esac
            case "${name}" in @*) continue ;; esac
            case "${name}" in
                can_move)
                    if [ "${moves}" -lt 2 ]; then printf 'ok\ttrue\n' >&4; else printf 'ok\tfalse\n' >&4; fi
                    ;;
                move)
                    moves=$((moves + 1))
                    printf 'ok\n' >&4
                    ;;
                turn_left) printf '%b\n' "$1" >&4 ;;
                *) printf 'ok\n' >&4 ;;
            esac
        done
    ) &
    caller=$!

    wait "${program}"
    program_exit_code=$?
    kill "${caller}" 2> /dev/null
    wait "${caller}" 2> /dev/null
    received=$(tr '\n' ' ' < "${work_dir}/received")
    output=$(tr '\n' ' ' < "${work_dir}/output")
    errors=$(cat "${work_dir}/errors")
}

check() {
    if [ "$2" != "$3" ]; then
        echo "$1: expected '$3', got '$2'"
        exit_code=1
    fi
}

launched="$(printf '@launched:tests.results_per_test\tprograms.stdout\tprograms.structured_errors\tprograms.executed_lines\tprograms.stdout_per_line')"
# Each line of main.erl that runs comes before the calls it makes, and each
# print arrives with its line, in order with the calls.
expected_calls="${launched} program_started:0 @line_started:6 $(printf '@stdout_written:6\tStarting\\n') @line_started:7 @line_started:12 can_move:12 @line_started:14 move:14 @line_started:15 @line_started:12 can_move:12 @line_started:14 move:14 @line_started:15 @line_started:12 can_move:12 @line_started:17 @line_started:8 turn_left:8 "

echo "maze: one build, then three runs of it"
build_program program-tests/maze
check "maze: build exit code" "${build_exit_code}" 0
check "maze: build output" "$(cat "${work_dir}/build-output")" ""
# The runs below would fail if they needed the code, because only the built files are left.
rm "${work_dir}"/program/*.erl "${work_dir}"/program/*.hrl "${work_dir}/program/Emakefile"

run_program 'ok'
# The last print is in the last position of main/0, so it leaves no frame on the stack.
check "maze, ok: calls" "${received}" "${expected_calls}@line_started:9 $(printf '@stdout_written:9\tFinished\\n') "
check "maze, ok: output" "${output}" ""
check "maze, ok: exit code" "${program_exit_code}" 0

run_program 'done'
check "maze, done: calls" "${received}" "${expected_calls}"
check "maze, done: output" "${output}" ""
check "maze, done: exit code" "${program_exit_code}" 0

run_program 'error\tYou walked into a wall'
check "maze, error: calls" "${received}" "${expected_calls}"
check "maze, error: output" "${output}" ""
check "maze, error: exit code" "${program_exit_code}" 1

echo "does-not-compile: the build fails and names the line"
build_program program-tests/does-not-compile
check "does-not-compile: build exit code" "${build_exit_code}" 1
if ! grep -q '^main.erl:6:' "${work_dir}/build-output"; then
    echo "does-not-compile: the build's output doesn't name line 6"
    cat "${work_dir}/build-output"
    exit_code=1
fi

echo "does-not-compile: the build sends the first syntax error, and not the knock-on error"
build_program_with_pipe program-tests/does-not-compile
check "does-not-compile: build exit code with a pipe" "${build_exit_code}" 1
check "does-not-compile: build calls" "$(cat "${work_dir}/build-calls")" "$(printf '@launched\ttests.results_per_test\tprograms.stdout\tprograms.structured_errors\tprograms.executed_lines\tprograms.stdout_per_line\n@error_raised\tsyntax\t6\t\tsyntax error before: io\tfile\tmain.erl\tstart_column\t5\traw\tmain.erl:6:5: syntax error before: io')"

echo "does-not-compile: a run of a program that was never built"
run_program 'ok'
check "does-not-compile: run exit code" "${program_exit_code}" 1
check "does-not-compile: calls" "${received}" ""

echo "crashes: the run sends the error with a frame for each call"
build_program program-tests/crashes
check "crashes: build exit code" "${build_exit_code}" 0
run_program 'ok'
check "crashes: exit code" "${program_exit_code}" 1
check "crashes: output" "${output}" ""
check "crashes: errors" "${errors}" "$(printf '%s\n' \
    '@error_raised	runtime	15	badmatch	no match of right hand side value {3,3}	file	main.erl	raw	exception error: no match of right hand side value {3,3}\n  in function  main:check/1 (main.erl:15)\n  in call from main:count/1 (main.erl:11)\n  in call from main:main/0 (main.erl:7)' \
    '@error_frame_added	15	main.erl	main:check/1' \
    '@error_frame_added	11	main.erl	main:count/1' \
    '@error_frame_added	7	main.erl	main:main/0')"
if ! grep -q 'in call from main:count/1' "${work_dir}/error-output"; then
    echo "crashes: the error output doesn't show the crash"
    cat "${work_dir}/error-output"
    exit_code=1
fi

echo "variables: each binding and each parameter is sent with its line"
build_program program-tests/variables
check "variables: build exit code" "${build_exit_code}" 0
run_program 'ok'
check "variables: calls" "${received}" "$(printf '%s ' "${launched}" program_started:0 @line_started:6 \
    "$(printf '@variable_changed:11\tCount\t0')" @line_started:12 can_move:12 @line_started:14 move:14 @line_started:15 \
    "$(printf '@variable_changed:11\tCount\t1')" @line_started:12 can_move:12 @line_started:14 move:14 @line_started:15 \
    "$(printf '@variable_changed:11\tCount\t2')" @line_started:12 can_move:12 @line_started:17 \
    "$(printf '@variable_changed:6\tSteps\t2')" @line_started:7 "$(printf '@variable_changed:7\tName\t"maze"')" \
    @line_started:8 turn_left:8 @line_started:9)"

if [ ${exit_code} -eq 0 ]; then
    echo "run-program tests passed"
fi

exit ${exit_code}
