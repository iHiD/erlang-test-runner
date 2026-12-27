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

`bin/build-program.sh` and `bin/run-program.sh` each start by sending one line on the calls pipe, which names the runner's features: `@launched`, then `tests.results_per_test` and `programs.stdout`, separated by tabs.

`./bin/run-tests-in-docker.sh` also runs `bin/run-program-tests.sh`, which builds and runs the programs in `program-tests/` with a stand-in for the caller.
