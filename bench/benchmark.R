# Run in a fresh R session after installing autopar.
# Usage: Rscript bench/benchmark.R
# Optional: set AUTOPAR_BENCH_WORKERS, AUTOPAR_BENCH_REPS.
library(autopar)
workers <- as.integer(Sys.getenv("AUTOPAR_BENCH_WORKERS", "4"))
reps <- as.integer(Sys.getenv("AUTOPAR_BENCH_REPS", "5"))
stopifnot(is.finite(workers), workers >= 1L, is.finite(reps), reps >= 1L)
workers <- min(workers, parallelly::availableCores())
options(autopar.workers = workers)
cat("R:", R.version.string, "\nPlatform:", R.version$platform,
    "\nWorkers:", workers, "\nmizu:", as.character(packageVersion("mizu")),
    "\nmori:", as.character(packageVersion("mori")), "\n")
seconds <- function(expr) unname(system.time(force(expr), gcFirst = FALSE)[["elapsed"]])
# Cold async includes namespace loading, first worker startup and dispatch.
cold <- seconds({ h <- do.call.async(sum, list(1:100)); h[] })
cat("Cold async, seconds:", cold, "\n")
# Warm the full pool before evaluating throughput.
expand <- seconds(lapply.parallel(seq_len(max(2L, workers)), function(i) {
  Sys.sleep(0.05); i
}))
cat("Pool growth / warm-up, seconds:", expand, "\n")
# Measure batches, not individual microsecond-scale calls using a coarse clock.
N <- 100L
latencies <- lapply(seq_len(reps), function(i) {
  dispatch <- seconds(handles <- lapply(seq_len(N), function(j) {
    do.call.async(sum, list(1:100))
  }))
  collect <- seconds(values <- lapply(handles, function(h) h[]))
  stopifnot(all(unlist(values, use.names = FALSE) == 5050))
  roundtrip <- seconds(invisible(lapply(seq_len(N), function(j) {
    do.call.async(sum, list(1:100))[]
  })))
  1000 / N * c(dispatch_ms = dispatch, collect_ms = collect,
               sequential_roundtrip_ms = roundtrip)
})
cat("Warm per-call averages (ms, median across repetitions):\n")
print(apply(do.call(rbind, latencies), 2, median))
set.seed(100)
large <- runif(1e6)
workloads <- list(
  cheap_scalar = list(x = seq_len(10000L), f = abs),
  trivial_closure = list(x = seq_len(10000L), f = function(i) i + 1L),
  expensive_cpu = list(x = seq_len(16L), f = function(i) {
    a <- seq_len(500000L) / (i + 1)
    sum(sqrt(a) * sin(a))
  }),
  common_vector = list(x = seq_len(16L), f = function(i) {
    sum(sqrt(large + i))
  }),
  waits = list(x = seq_len(12L), f = function(i) { Sys.sleep(0.05); i })
)
# The raw mizu comparison intentionally uses self-contained functions or
# an explicit constant argument; autopar handles global capture itself.
raw_pool <- mizu::mizu_pool(n_workers = workers)
run_case <- function(name, w) {
  base_result <- lapply(w$x, w$f)
  stopifnot(isTRUE(all.equal(base_result, lapply.parallel(w$x, w$f))))
  if (name == "common_vector") {
    raw_fun <- function(i, large) sum(sqrt(large + i))
    environment(raw_fun) <- baseenv()
    raw_run <- function() mizu::mizu_collect(mizu::mizu_map(raw_pool, w$x, raw_fun,
                                                            large = large))
  } else {
    # The benchmark functions are defined at top level and have no external
    # dependencies other than base functions.
    raw_run <- function() mizu::mizu_collect(mizu::mizu_map(raw_pool, w$x, w$f))
  }
  stopifnot(isTRUE(all.equal(base_result, raw_run())))
  timings <- lapply(seq_len(reps), function(i) {
    # Randomized order minimizes systematic warm-up effects.
    runners <- list(base = function() lapply(w$x, w$f),
                    autopar = function() lapply.parallel(w$x, w$f), raw_mizu = raw_run)
    order <- sample(names(runners))
    out <- vapply(order, function(k) seconds(runners[[k]]()), numeric(1))
    out[names(runners)]
  })
  med <- apply(do.call(rbind, timings), 2, median)
  data.frame(workload = name, base_s = med[["base"]], autopar_s = med[["autopar"]],
             raw_mizu_s = med[["raw_mizu"]],
             speedup = if (med[["autopar"]] > 0) med[["base"]] / med[["autopar"]] else NA_real_)
}
tryCatch(print(do.call(rbind, Map(run_case, names(workloads), workloads)), row.names = FALSE),
         finally = mizu::mizu_pool_stop(raw_pool))
