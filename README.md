erlang_test_runner
=====

An escript

Build
-----

    $ rebar3 escriptize

Run
---

    $ _build/default/bin/erlang_test_runner

## Running Tests Locally

To run the full test suite locally, you need to have [Docker](https://www.docker.com/) installed.

Additionally, the `SOURCE_PATH` environment variable must point to the root of the cloned repository. On Linux/macOS, you can run the tests using the following command:

```bash
SOURCE_PATH=$(pwd) rebar3 ct
```

## Running a program

A caller that runs one program several times builds it once, so building and running are two scripts.

`./bin/build-program.sh <program-dir>` compiles the Erlang modules in that folder with `erl -make`, and leaves a `.beam` file next to each one.
If the folder has an `Emakefile`, the modules are compiled in the order it gives.
The compiler's errors and warnings go to the error output, and a program that doesn't compile gives an exit code other than 0.

`./bin/run-program.sh <program-dir>` runs `main:main/0` from that folder once.
The caller sets `INTEROP_CALLS` and `INTEROP_REPLIES` to the paths of two named pipes before it starts the script.
The program inherits them, and its library uses them to send each call to the caller and read the reply.
The program's output, error output and exit code are its own.

`bin/build-program.sh` and `bin/run-program.sh` each start by sending one line on the calls pipe, which names the runner's features: `@launched`, then `tests.results_per_test`, `programs.stdout`, `programs.structured_errors`, `programs.executed_lines` and `programs.stdout_per_line`, separated by tabs.

`./bin/run-tests-in-docker.sh` also runs `bin/run-program-tests.sh`, which builds and runs the programs in `program-tests/` with a stand-in for the caller.

### The runner's modules

The modules in `program/` are the runner's own code for a program.
The image compiles them into `program/ebin` when it is built, and `bin/build-program.sh` and `bin/run-program.sh` add that folder to Erlang's code path.

Each feature has its own module, with its own `build/0` and `main/0`.
`worlds_build` builds the program and runs it with all of them: `main:main/0` runs inside `worlds_trace:run/1`, inside `worlds_stdout:run/1`, inside `worlds_errors:run/1`.
It builds the program as written first, then compiles `main.erl` again with both parse transforms, `worlds_trace` and then `worlds_stdout`.

### Errors as data

If `main.erl` doesn't compile, `worlds_errors:build/0` compiles it again to get the errors as data, and sends each one on the calls pipe:

```
@error_raised	compile	7	unbound_var	variable 'Z' is unbound	file	main.erl	start_column	10	raw	main.erl:7:10: variable 'Z' is unbound
```

Errors from `erl_scan` and `erl_parse` have the kind `syntax` and no type, and the build sends only the first of them, because the compiler's later errors (such as `function main/0 undefined`) follow from it.
Other errors have the kind `compile`, and their type is the tag of the compiler's description, such as `unbound_var` or `undefined_function`.

`bin/run-program.sh` runs the program through `worlds_errors:main/0`.
If the program crashes, it prints Erlang's description of the error on the error output, sends `@error_raised` with the kind `runtime`, then sends one `@error_frame_added` for each frame of the stack in `main.erl`, innermost first, and stops with exit code 1.
The type is the error's tag (`badmatch`, `function_clause`, `undef`), or `throw` or `exit`.
A call in the last position of a function leaves no frame, so its caller is missing from the stack.
The build turns off the compiler's type optimisation (`no_type_opt`), which would otherwise turn a call it can prove will fail into such a call.
A crash in a process the program spawns is not sent.

### Executed lines

`worlds_trace:build/0` builds the program as written first, so the compiler's errors and warnings describe the student's code.
Then it compiles `main.erl` again with `worlds_trace` as a parse transform, which adds calls that send events:

- `@line_started` before each expression of every body in `main.erl`, unless the expression before it was on the same line.
- `@variable_changed` after each match that binds a new variable, with the match's line and the value as Erlang writes it in code (`~0tP`, 20 levels deep).
- `@variable_changed` for the variables bound by a function's or a `fun`'s parameters, and by the patterns of `case`, `receive` and `catch` clauses, on the clause's line.

Every node of Erlang's abstract code keeps its line, so the calls move no line.
Nothing is added after a body's last expression, so a recursive call in last position stays a tail call.
If that last expression is a match, its value is held in a temporary variable while the new variables are sent.
Variables bound inside comprehensions, or inside an expression such as `f(X = 1)`, are not sent.

If the traced compile fails, the plain build stays, and `bin/run-program.sh` leaves `programs.executed_lines` out of `@launched`.

`bin/run-program.sh` runs the program through `worlds_trace:main/0`.
It opens the calls pipe once, as an ordinary file that any process can write to, and calls the world's `interop:connect/0` so that `program_started` comes before the first line.
After 10,000 lines it sends `@lines_stopped` and the program carries on untraced.

### Prints with their lines

`bin/run-program.sh` runs the program through `worlds_stdout:main/0`, which gives it a group leader of its own.
Every print on the BEAM is a message to the printing process's group leader, and the printer waits for the reply.
This group leader sends the text on the calls pipe before it replies, so prints arrive in order with the world calls:

```
@stdout_written	6	Starting\n
```

The text goes to the pipe in place of the output.
Processes the program spawns inherit the group leader.
Requests that aren't prints, such as reading input, go to the original group leader.
`worlds_stdout` calls the world's `interop:connect/0` first, so `program_started` comes before the first print.

A print in the last position of a function leaves no frame on the stack, so the group leader can't learn the line from it.
So `worlds_stdout:build/0` builds the program as written, then compiles `main.erl` again with `worlds_stdout` as a parse transform.
It turns each `io:format`, `io:fwrite`, `io:put_chars`, `io:write` and `io:nl` call, and each `fun io:format/2`, into a call to `worlds_stdout:print_at/4` with its line.
`print_at/4` keeps the line in the printing process's dictionary while the print runs, and the group leader reads it from there.
The plain build comes first because the compiler checks the format strings of `io:format` calls and warns about them.
A print the rewrite can't see, such as one through `apply/3`, is sent with an empty line.
A print to another device, such as `io:format(standard_error, ...)`, isn't sent.
