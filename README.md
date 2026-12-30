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

`bin/build-program.sh` and `bin/run-program.sh` each start by sending one line on the calls pipe, which names the runner's features: `@launched`, then `tests.results_per_test`, `programs.stdout` and `programs.stdout_per_line`, separated by tabs.

`./bin/run-tests-in-docker.sh` also runs `bin/run-program-tests.sh`, which builds and runs the programs in `program-tests/` with a stand-in for the caller.

### Prints with their lines

The modules in `program/` are the runner's own code for a program.
The image compiles them into `program/ebin` when it is built, and `bin/build-program.sh` and `bin/run-program.sh` add that folder to Erlang's code path.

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
