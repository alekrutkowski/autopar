# Implementation notes

## Submission path

1. Resolve the function in the caller, preserving the public base signature.
2. Build a lexical snapshot using codetools and bounded supplementary syntax
   analysis. Namespace closures retain
   their namespace environments; local and global environments are projected
   onto a matching chain of new environments containing only discovered names.
   A busy-binding table breaks recursion cycles. Each submission has its own
   snapshot, so no stale global values are reused on later calls.
3. For compatible, sufficiently large atomic vectors, create a mori shared
   view. Deduplicate by object address only within the submission, keeping the
   original object referenced to prevent address reuse. lobstr's actual-size
   check avoids unnecessary materialization of compact ALTREP values.
4. Lazily obtain a local mizu pool. Start a single worker for a single call;
   grow when a map or pending async handles require more workers. Respect a
   current/default external pool; never stop an external pool.
5. Submit the real do.call expression or a staged map. For maps, extra
   arguments are bound to symbols in a compact function environment, avoiding
   per-element list construction/do.call and backend parameter collisions.
6. Return the async handle or collect the map. The handle owns the staging
   references until collection. First result/error is memoized. Finalization
   requests cancellation for discarded pending tasks.

## Safety decisions

- No R API calls from extra threads in one interpreter. Independent R worker
  processes are required for arbitrary R closures.
- No unsafe forking in a multithreaded R session.
- No speculative execution, profiling by executing FUN, or implicit retry of
  user code, because functions may have side effects.
- No persistent cache of ordinary R object addresses across submissions.
- No claim that dynamic scope, RNG, output conditions or session mutations are
  identical across processes.
- No custom compiled code duplicating the scheduler already implemented in
  mizu. Native dependencies supply the transport and data-mapping hot path.

## Tests to run before release

In addition to the included testthat suite, run benchmarks on Linux, WSL2 and
Windows with at least 2 and ideally 8 available cores. Compare memory usage on
large common inputs using proportional set size (PSS) on Linux rather than
summing RSS, which double-counts shared pages. Measure cold pool creation,
warm submission latency and throughput separately. Compare against base R and
raw mizu; consider mirai + mori as another baseline if socket/remote support is
needed. Test constrained shared-memory volumes in an isolated process.

The deliverable is an experimental revised implementation, not a measured performance
claim or a verified release binary.
