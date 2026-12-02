# autopar

Two functions for automatic local asynchronous and parallel evaluation in R.
No cluster setup, data export or worker configuration is required for ordinary
self-contained R functions and many common dynamic dependencies.

[GitHub repository](https://github.com/alekrutkowski/autopar) | [Report an issue](https://github.com/alekrutkowski/autopar/issues)

**Status:** experimental, version 0.2.2. The backend APIs were checked against
mizu 0.1.1 and mori 0.2.2. The supplied tests and benchmarks are intended to be
run on the target systems; no performance measurements or passing runtime
checks are claimed for this release.

## When should I use autopar?

Use base R for simple operations, autopar for independent work that costs enough
CPU time or waiting time to justify sending it to another process.

| Your workload                         | Recommended function | Reason                                      |
| ------------------------------------- | -------------------- | ------------------------------------------- |
| A single sum, mean or scalar addition | Base R               | Worker setup and transfer cost more.        |
| A long model fit while you edit code  | `do.call.async()`    | The console stays available after submission. |
| Several independent slow jobs         | `do.call.async()`    | Their execution can overlap.                |
| Hundreds of independent regressions   | `lapply.parallel()`  | Multiple cores can fit models concurrently. |
| Independent simulations / bootstraps  | `lapply.parallel()`  | Each replicate is a separate task.           |
| Cheap calculations on a whole vector  | Vectorized base R    | Avoids constructing thousands of tasks.     |
| Huge results, tiny per-item work       | Usually base R       | Output transfer and allocation may dominate. |
| Tasks with shared mutable state       | Base R               | Workers cannot mutate the caller's session. |

### Asynchronous is about waiting less, not making one job faster

Illustrative timing (the boxes are not measured benchmark results):

```text
                  time ------------------------------------------------->
Base do.call()    [---------- job A ----------][---- caller work ----]

Async caller      [submit][---- caller work ----].....[collect]
Async worker              [---------- job A ----------]
```

If job A takes 10 seconds and the caller has 6 seconds of independent work,
ordinary sequential execution takes 16 seconds. An ideal overlapping run
would take about 10 seconds plus submission and collection overhead. If you
immediately collect `task[]`, there is no overlap and base R will usually win.
The first call also starts an R process; a warm pool can reuse it.

### Parallel is about doing several jobs at once

```text
                  time ------------------------------------------------->
Base lapply()     [ A ][ B ][ C ][ D ][ E ][ F ]

Worker 1          [ A ][ D ]
Worker 2          [ B ][ E ]          -> collect in A, B, C, D, E, F order
Worker 3          [ C ][ F ]
```

For `n` independent equal-cost tasks of duration `t` and `p` available workers,
a useful approximation is `T_base = n*t` and
`T_parallel = H + ceiling(n/p)*t`, where `H` is the total extra overhead
(startup, discovery, staging, scheduling and result gathering). Parallel wins
when the saved compute time exceeds `H`. Unequal task costs, contention,
large result lists and already-multithreaded libraries reduce the speedup.
There is no universally valid minimum task duration; measure your workload.
The cheap-scalar heuristic avoids some obvious losses, without running your
function twice. Unknown cheap closures can still be slower in parallel.

### Example: model specifications on one common data set

```r
set.seed(42)
d <- data.frame(y = rnorm(50000), x = rnorm(50000), z = rnorm(50000))
forms <- rep(list(y ~ x, y ~ z, y ~ x + z, y ~ x * z), 8)
fit <- function(formula) coef(lm(formula, data = d))

serial <- system.time(a <- lapply(forms, fit))
cold   <- system.time(b <- lapply.parallel(forms, fit))
warm   <- system.time(c <- lapply.parallel(forms, fit))
stopifnot(isTRUE(all.equal(a, b)), isTRUE(all.equal(a, c)))
c(serial = serial[["elapsed"]], cold = cold[["elapsed"]],
  warm = warm[["elapsed"]])
```

Run the measurements in a fresh R session if you want to measure cold startup.
For short runs repeat several times; report the median rather than the fastest
run. Compare like-for-like output. If BLAS, OpenMP or data.table already uses
many threads, reduce those thread counts or `autopar.workers` before timing.
Large read-only common inputs are the best candidates for shared-memory
staging; a first copy into shared pages may still be necessary.

## Installation

Requires R 4.3 or later, a 64-bit platform supported by mizu and mori (Linux,
Windows or macOS), and enough local shared memory. On Linux, mizu requires
kernel 5.3 or newer. The autopar package itself has no compiled source; its
performance-critical code lives in the compiled dependencies.

### Install from the source repository

Extract the repository ZIP and open R in the extracted `autopar` directory.
The following installs required dependencies and autopar itself, respecting
minimum dependency versions in `DESCRIPTION`:

```r
if (!requireNamespace("pak", quietly = TRUE)) {
    install.packages("pak", repos = "https://cloud.r-project.org")
}
pak::local_install(".", upgrade = FALSE)
library(autopar)
```

Once the GitHub repository is published, the equivalent is
`pak::pak("alekrutkowski/autopar")`.

### Install from an R-built source archive

If you already have `autopar_0.2.2.tar.gz` built by `R CMD build`, install the
required packages before installing the local file:

```r
install.packages(c("mizu", "mori", "parallelly", "lobstr"),
                 repos = "https://cloud.r-project.org")
install.packages("autopar_0.2.2.tar.gz", repos = NULL, type = "source")
library(autopar)
```

Minimum versions: mizu 0.1.1, mori 0.2.2 and lobstr 1.1.0; codetools is
normally included among R's recommended packages. Use the same R installation
and library for installation and checking. Windows R and Ubuntu/WSL R have
separate libraries and need separate installations. Prefer native binary
packages where available; source builds of dependencies may need a compiler
and the corresponding R development tools (Rtools on Windows).

For development, use the one-command build-and-check procedure below. It
also installs all declared test dependencies.

## The two functions

### `do.call.async(what, args, quote = FALSE, envir = parent.frame())`

Submit the call to a local R worker and continue doing other work.

```r
f <- function(x, delay = 1) {
  Sys.sleep(delay)
  sum(x)
}

task <- do.call.async(f, list(x = 1:100, delay = 2))
# The caller is free after submission, while f is running.
other <- sqrt(144)
answer <- task[]  # Wait only here, if the result is not already available.
answer             # 5050
other              # 12
```

A function name, named argument list, `quote` and `envir` work in the same
style as `base::do.call()`. The actual call is constructed and evaluated by
`base::do.call()` inside the worker. Ordinary captured bindings are snapshotted
at submission, so later reassignment in the caller does not change the job.

```r
e <- new.env(parent = baseenv())
e$x <- 20L
e$f <- function(z) z + 1L

do.call.async("f", list(quote(x)), envir = e)[]
# 21L
```

`task[]` returns an ordinary R value, including `NULL`. Repeated collection
returns the cached value; errors are cached and re-signalled. Printing a task
also collects it, so do not print it while trying to keep the console free.

If the original function uses `invisible()`, autopar retains that visibility
flag with the result. `print(task)` respects the flag, but `task[]` always
returns visibly because R's `[` primitive forces visibility. Assign the
result (`value <- task[]`) when you do not want it printed.

Submit independent tasks before collecting either of them:

```r
a <- do.call.async(function() { Sys.sleep(2); 10L }, list())
b <- do.call.async(function() { Sys.sleep(2); 20L }, list())
c(a[], b[])
```

On systems with at least two available CPUs the owned pool can grow to run
both jobs concurrently. First-use worker startup and pool growth take time;
subsequent submissions to a warm pool are much cheaper. Submission also has
to evaluate the supplied arguments and stage them before returning. If its
finite queue is full, async submission errors rather than waiting indefinitely.

For Shiny, plumber or other event-driven uses, optionally install `promises`
and use `promises::as.promise(task)`. The backend handles completion through
the event loop. A handle cannot be synchronously collected while its promise
is still consuming it; use the promise callback or collect after resolution.

```r
promises::then(promises::as.promise(task), function(value) print(value))
```

For a lazily resolved variable in an ordinary R session, base R also offers:

```r
job <- do.call.async(f, list(x = 1:100, delay = 2))
delayedAssign("answer", job[])
# Other work ...
answer + 1  # First access forces and caches the result.
```

This is opt-in syntactic sugar. The asynchronous function itself returns a
handle, because an arbitrary unfinished value cannot be an ordinary R object.

### `lapply.parallel(X, FUN, ...)`

Like `lapply()`, returns a list in input order, including names and `NULL`
elements. For suitable workloads, uses several R processes concurrently.

```r
X <- setNames(1:8, letters[1:8])
lapply.parallel(X, function(i, k) {
  Sys.sleep(0.1)
  i^2 + k
}, k = 10)
```

The input is coerced as in base `lapply()`, and `FUN` is resolved by
`match.fun()`. Extra arguments retain their names, even if those names happen
to coincide with mizu's control parameters. The map waits before returning,
just as `lapply()` does. Jobs can complete in any order, but the result list
always follows input order.

## Performance design

| Optimization                 | What it does                                          |
| ---------------------------- | ----------------------------------------------------- |
| Lazy, reusable worker pool   | Starts on demand and grows to the needed capacity.    |
| Native work stealing         | Balances variable-duration work across processes.     |
| Shared-memory transport      | Uses mizu's local C queues rather than R sockets.     |
| Once-per-map staging         | Ships the map and constants once, not per element.    |
| Selective mori sharing       | Avoids copying compatible large vectors per worker.   |
| ALTREP-aware size checks     | Avoids unnecessarily expanding compact sequences.     |
| Per-submission deduplication | Reuses the same shared view for repeated references.  |
| Compact lexical snapshots    | Captures referenced values, not the entire workspace. |
| Sequential fast paths        | Avoids dispatch when parallelism is likely wasteful.  |
| Adaptive streaming heuristic | Bounds staging for very large ordinary lists.         |
| Nested work                  | Reuses the current worker pool instead of forking.    |

A newly allocated ordinary R vector must initially be placed into shared
memory. That is one copy, not literally zero copies end-to-end. After this,
compatible readers use memory-mapped pages through ALTREP. Arbitrary R objects
cannot all be represented this way. In particular, ordinary list containers,
complex classes, environments, and objects requiring standard R serialization
can still be decoded or copied in workers. Mutating a shared vector may also
materialize a private copy. Large outputs are subject to the backend's
transport rules. There is deliberately no long-lived cache keyed by a user's
object address, because objects such as data.tables can mutate by reference.

`mizu_map()` already implements native adaptive batching. Adding a separate
per-element queue, an R-level dispatch loop or another C scheduler here would
usually increase costs. The package uses mizu directly for that reason.
A parallel map is still not necessarily faster than the base C loop for cheap
functions. No user code is executed speculatively to estimate its runtime.

The first async call starts one worker; a map or multiple outstanding async
calls grows that pool up to the configured cap. Workers remain alive for reuse
until the package is unloaded or the R process ends. If a worker disappears,
the pool is inspected before the next submission; an owned pool can replace
missing workers. Submitted user code is never automatically retried. A task
can fail if a worker dies, and startup or shared-memory failures are surfaced.

## Optional settings (none required)

Set worker settings before the first call in a session. The number of available
cores is detected on first use and cached for that session. An existing pool
is not shrunk when the worker option changes.

| Option                   | Default | Meaning                                              |
| ------------------------ | ------- | ---------------------------------------------------- |
| `autopar.workers`        | `16L`   | Maximum workers, capped by available cores and 63.   |
| `autopar.share_bytes`    | `2^20`  | Minimum actual vector size for mori; `Inf` disables. |
| `autopar.force_parallel` | `FALSE` | Bypass the cheap-scalar heuristic, where eligible.   |
| `autopar.seed`           | `NULL`  | Explicit parallel RNG seed, or `c(seed, offset)`.    |
| `autopar.stream`         | `NULL`  | Auto-stream huge lists; `TRUE`/`FALSE` overrides.    |

```r
options(autopar.workers = 8L, autopar.seed = 123L)
```

The automatic streaming heuristic samples the sizes of up to 16 evenly spaced
list elements and selects streaming when a list has more than 1,024 elements
and its estimated size is at least 64 MiB. It never evaluates `FUN` to make
this decision. Streaming is a memory/throughput tradeoff and not a guarantee
that every individual chunk will fit in available shared memory.

A pool set by an advanced user via `mizu::mizu_set_default_pool()` is respected
and never resized or stopped by autopar. A nested call made by a mizu worker
uses that worker's current pool. These externally configured pools can have
worker or nested-submitter limits different from autopar's own defaults.

## Compatibility and limitations

- **Async values:** collecting with `[]` is necessary. A handle is not an
  ordinary vector, data.frame, model or other result type; there is no general
  way to make `is.numeric()`, `typeof()`, native package code and arbitrary R
  functions automatically wait on such a handle. Use the collected object.
- **Independent processes:** worker-side `<<-`, `assign()`, options, graphics
  devices, open connections, registered callbacks and changes to `.GlobalEnv`
  do not update the caller. Functions with process-local resources or
  nonportable external pointers are unsuitable. Top-level pointers and open
  connections that are encountered while preparing values are rejected, but
  nested pointers inside arbitrary objects cannot all be detected.
- **Lexical snapshots:** ordinary free variables, helpers, recursion and
  default arguments are discovered using codetools. Supplementary analysis
  also recognizes many quoted expressions and dynamic lookups (see below).
  Active bindings encountered during capture raise a diagnostic. Ordinary
  environment-valued arguments and complex classes use the backend's normal
  serialization semantics, not shared mutable references. Long lists and
  deeply nested or classed lists are intentionally not fully traversed.
- **Nonstandard evaluation:** `lapply.parallel()` forces `...` once before a
  parallel submission; base `lapply()` may leave unused promises unevaluated.
  Argument expressions, call stacks, `substitute()` and side-effect order can
  therefore differ. The sequential fast paths retain base evaluation semantics.
- **Errors and conditions:** remote errors are propagated by mizu. Worker
  warnings/messages/output may be emitted from the worker process and are not
  re-signalled through the caller's condition handlers. Some original error
  fields may be truncated by mizu. Other tasks may already have executed when
  a map fails. Cancellation is advisory and does not interrupt running R code.
- **Random numbers:** `set.seed()` in the caller alone does not reproduce the
  sequential base stream in another R process. For parallel maps, set
  `autopar.seed` to obtain mizu's deterministic per-element streams independent
  of worker count and scheduling, for actual parallel execution. Sequential
  fast paths use the caller's normal RNG, and async calls use worker RNG state;
  supply an explicit seed to the function if needed.
- **Memory:** shared-memory mappings need sufficient OS capacity (notably
  `/dev/shm` on Linux, Docker and some WSL environments). Very large allocations
  may fail and some OS-level shared-memory failures can terminate a process.
  Shared objects can contain process/machine-local references; materialize them
  before long-term `saveRDS()` or transmission to another machine. The mori
  reference manual recommends `rlang::duplicate()` for that purpose. Keep
  ordinary in-memory data when portability is required.
- **Oversubscription:** mizu workers are R processes. If your computation uses
  multithreaded BLAS, OpenMP, data.table, or another native thread pool, reduce
  those thread counts or reduce the worker cap. No global thread or environment
  settings are changed automatically.
- **Backend maturity:** mizu 0.1.x is experimental. This package intentionally
  relies on its documented public API and does not use a socket or fork
  fallback. It is designed for local 64-bit systems supported by mizu/mori,
  not webR, remote clusters or arbitrary older kernels.

## Dynamic dependencies: what works and how to fix errors

A worker has its own R session. It needs the values your function refers to,
including names that only appear inside expressions. Autopar first uses
codetools and then scans R syntax without executing the function. It can
capture many common cases automatically, for example:

```r
series_A <- c(10, 20, 30)
series_B <- c(40, 50, 60)
key <- "series_A"

# Literal and captured lookup names.
do.call.async(function() get("series_A"), list())[]
do.call.async(function() get(key), list())[]

# Names constructed from small character inputs.
lapply.parallel(c("A", "B"), function(k) mean(get(paste0("series_", k))))

# Quoted expressions and parsed literal/captured strings.
multiplier <- 1.2
expr <- quote(x * multiplier)
do.call.async(function() eval(expr, list(x = 10)), list())[]
```

The scanner recognizes `get`, `get0`, `mget`, `exists`, `match.fun`,
`do.call`, `as.name`, `as.symbol`, `sym` and `syms` with simple literal or
captured character names. It recognizes small unnamed `c()` and `paste0()`
expressions, including simple local assignments to lookup keys, and uses short
character and numeric arguments and map inputs as candidate names. It inspects quoted syntax, small lists of explicit language arguments,
formula environments, and literal or captured strings in `parse(text=...)`,
`str2lang()` and `str2expression()`. It does not execute the user function or evaluate arbitrary calls
to guess dependencies. Capturing referenced bindings can force their promises. Individual lookup candidate lists are capped at 64 names of at most 256
characters; this prevents an unbounded search through a workspace. As a
tradeoff, a data-mask column name can coincidentally match a lexical object
and cause an unnecessary capture. Use explicit data arguments for ambiguous
cases, particularly if similarly named objects are large.

### Two stages of diagnostics

1. **Before submission:** a missing function supplied by name, an ordinary
   unconditional direct call to a missing function, a direct reference to a
   missing object, or a direct `get()` of
   a known absent name fails before a worker is started for that job.
   Optional branches and data-mask names are not rejected merely because
   they are absent from the caller. Active bindings and detected live
   external pointers/connections are also rejected during preparation.
2. **During execution or collection:** some names cannot be known until
   the function runs. Worker errors include the original error text and
   a suggestion for resolving it. The original transported condition is
   available as `e$parent`; the wrapper is an `autopar_worker_error`.
   `lapply.parallel()` reports errors when submission or collection fails,
   including the element index if provided by mizu. `do.call.async()` reports
   worker errors when `task[]` is collected (or a promise is rejected).
   Failed computations are never automatically rerun.

For example, the following direct lookup raises a pre-submission diagnostic:

```r
do.call.async(function() get("not_defined_anywhere"), list())
```

For more complicated lookups, a named list is often simpler and faster:

```r
series <- list(A = series_A, B = series_B)
lapply.parallel(c("A", "B"), function(k, data) mean(data[[k]]), data = series)
```

If a package function is missing, qualify it (`stats::lm`, for example).
For data masks or formulas, pass the table and formula explicitly. For open
files and database connections, pass a path or connection specification and
open the resource within the worker. If the error remains, run the base
call on a representative input, then report a small reproducible example at
[GitHub issues](https://github.com/alekrutkowski/autopar/issues).

Arbitrary reflection remains impossible to predict: dynamic code from a file,
computed names using arbitrary functions, `parent.frame()`, direct references
to the worker's `.GlobalEnv`, S3/S4 method registration and mutable session
state may require refactoring. Preflight cannot guarantee absence of runtime
errors without actually executing user code, which would defeat async and
could duplicate side effects. These cases are deliberately not silently
retried in the main session.

## Tests and benchmarks

### One-command build and check

Extract the repository ZIP and change to its `autopar` directory. Run:

```sh
Rscript --vanilla check.R
```

On Windows PowerShell, use:

```powershell
Rscript.exe --vanilla check.R
```

The script installs pak if needed, resolves the declared dependencies
(including `Suggests` for the tests), builds a native source archive using
`R CMD build`, verifies its `Packaged` metadata, and runs
`R CMD check --as-cran` on that archive. The archive and `autopar.Rcheck`
log directory are created in the repository root. Existing satisfying
dependencies are reused; the resolver may install or upgrade packages when
needed. If the check fails, the script also prints the complete failing test log.
The script is for development only and is excluded from built packages. It does not change the package's two-function interface.

If no LaTeX installation is available, append `--no-manual` to the script
command. This skips PDF manual generation, not the package regression tests.

### Equivalent manual commands

First install the dependencies from an R session in the repository root:

```r
if (!requireNamespace("pak", quietly = TRUE)) {
    install.packages("pak", repos = "https://cloud.r-project.org")
}
pak::local_install_dev_deps(".", upgrade = FALSE, ask = FALSE)
```

Then from a shell:

```sh
R CMD build .
R CMD check --as-cran autopar_0.2.2.tar.gz
```

On Windows use `R.exe` instead of `R` if PowerShell cannot resolve the
executable. `R CMD check` does not install dependencies. If it reports missing
packages, install them in the R installation used for the check and try again.
For a source archive built outside R, a missing build timestamp is expected;
rebuild from the extracted source tree using `R CMD build` rather than editing
or inventing a `Packaged` field.

A first submission can still receive a `New submission` NOTE. The requested
repository and issue-tracker URLs can receive a 404 NOTE until the repository
is public and the issue tracker is enabled. These are separate from code
errors. Keep the URLs in the metadata; publish the repository before a formal
CRAN submission. For a local code check without CRAN incoming-feasibility
checks, use ordinary `R CMD check --no-manual autopar_0.2.2.tar.gz`.

### Reading a failed test log

`R CMD check` often displays only the last lines of a failed test run. The
complete output, including each failure's original message, is saved under
`autopar.Rcheck/tests/testthat.Rout.fail` in the directory where you ran the
check. If you ran the command from your home directory, read it using:

```powershell
Get-Content "$HOME/autopar.Rcheck/tests/testthat.Rout.fail"
```

On Linux or WSL:

```sh
cat ~/autopar.Rcheck/tests/testthat.Rout.fail
```

Report the complete failing log, not just `00check.log`. Version 0.2.1 passed
74 of 76 assertions on both Windows 11 and Ubuntu in a maintainer-provided
check log. Version 0.2.2 corrects the invalid panel fixture, distinguishes
worker visibility from indexing visibility, and removes the unresolved
worker-expression symbols flagged by static analysis. A full new check is
needed to establish the result of these changes.

After installing autopar, run its tests directly from the repository root:

```r
testthat::test_local(".")
```

Run the benchmark from the shell:

```sh
Rscript bench/benchmark.R
```

The benchmark reports cold-start time, warm submission/collection overhead,
map speedup relative to base R, and a raw mizu comparison. It covers cheap
operations, CPU-intensive work, a large common vector and waiting workloads.
It checks output agreement before timing. It does not assert universal
speedups or use upstream microbenchmarks as autopar measurements.

The tests also cover weighted panel regressions, dynamic series selection,
quoted and parsed expressions, explicit formulas, portfolio covariance and
risk, heterogeneous nested records, optional data.table aggregation, and
pre-submission and remote error diagnostics.

The repository includes GitHub Actions for checks on Linux, Windows and
macOS, and a source release when a `v*` tag is pushed. The CI workflows are
provided as configuration, not as evidence of completed platform tests.
Because autopar contains no native source, there is no autopar DLL or shared
library to build; mizu/mori/lobstr must be available for the target platform.

## Dependencies and acknowledgements

- **mizu** and **mori**, by Charlie Gao and contributors at Posit: compiled
  shared-memory transport, work stealing and ALTREP-backed shared objects.
  [mizu source](https://github.com/shikokuchuo/mizu),
  [mori source](https://github.com/r-lib/mori).
- **codetools**, by Luke Tierney: static free-variable analysis.
  [CRAN](https://CRAN.R-project.org/package=codetools).
- **parallelly**, by Henrik Bengtsson and contributors: CPU resource detection.
  [Documentation](https://parallelly.futureverse.org/).
- **lobstr**, by the r-lib contributors: ALTREP-aware object sizes and addresses.
  [Documentation](https://lobstr.r-lib.org/).
- **promises** and **later**, by Joe Cheng and contributors: optional
  event-driven collection and its tests.
  [promises](https://rstudio.github.io/promises/),
  [later](https://later.r-lib.org/).
- **data.table**, by Matt Dowle, Arun Srinivasan and contributors: optional
  realistic aggregation test. [Project](https://r-datatable.com/).
- **testthat**, by Hadley Wickham and contributors: package test framework.
  [Documentation](https://testthat.r-lib.org/).
- **R Core Team**: the R interpreter, base `do.call()` and `lapply()`, ALTREP
  and the R package infrastructure. [R](https://www.r-project.org/).
- **pak**, by the r-lib contributors: development dependency resolution.
  [Documentation](https://pak.r-lib.org/).
- **r-lib/actions** and **rcmdcheck**: GitHub CI and package checks.
  [Actions](https://github.com/r-lib/actions),
  [rcmdcheck](https://rcmdcheck.r-lib.org/).

Relevant backend reference manuals:
[mizu map](https://shikokuchuo.net/mizu/reference/mizu_map.html),
[mizu task submission](https://shikokuchuo.net/mizu/reference/mizu_submit.html),
[mizu pool](https://shikokuchuo.net/mizu/reference/mizu_pool.html),
[mori on CRAN](https://CRAN.R-project.org/package=mori),
[R thread-safety guidance](https://cran.r-project.org/doc/manuals/r-devel/R-exts.html).

## License

MIT. Author and maintainer: Alek Rutkowski (`alek.rutkowski@gmail.com`).
