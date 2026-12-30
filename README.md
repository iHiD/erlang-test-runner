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

`bin/build-program.sh` and `bin/run-program.sh` each start by sending one line on the calls pipe, which names the runner's features: `@launched`, then `tests.results_per_test`, `programs.stdout` and `programs.structured_errors`, separated by tabs.

`./bin/run-tests-in-docker.sh` also runs `bin/run-program-tests.sh`, which builds and runs the programs in `program-tests/` with a stand-in for the caller.

### Errors as data

The modules in `program/` are the runner's own code for a program.
The image compiles them into `program/ebin` when it is built, and `bin/build-program.sh` and `bin/run-program.sh` add that folder to Erlang's code path.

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
