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

`bin/build-program.sh` and `bin/run-program.sh` each start by sending one line on the calls pipe, which names the runner's features: `@launched`, then `tests.results_per_test`, `programs.stdout` and `programs.executed_lines`, separated by tabs.

`./bin/run-tests-in-docker.sh` also runs `bin/run-program-tests.sh`, which builds and runs the programs in `program-tests/` with a stand-in for the caller.

### Executed lines

The modules in `program/` are the runner's own code for a program.
The image compiles them into `program/ebin` when it is built, and `bin/build-program.sh` and `bin/run-program.sh` add that folder to Erlang's code path.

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
