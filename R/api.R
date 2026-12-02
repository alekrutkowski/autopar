#' Execute a function call asynchronously
#'
#' Submit a base-style function call to an automatically managed local worker.
#' The computation runs independently of the caller after submission.
#'
#' @param what A function or a nonempty character string naming a function.
#' @param args A list of arguments, optionally named.
#' @param quote Logical scalar; quote arguments as in [base::do.call()].
#' @param envir Environment in which to resolve the function name and argument
#'   expressions. Ordinary free variables and many common dynamic dependencies
#'   are snapshotted.
#' @return An `autopar_task` handle. Use `task[]` to wait for and return the
#'   ordinary R value, or `promises::as.promise(task)` for event-driven use.
#'   Printing the handle also collects it and respects the worker's visibility
#'   flag. As with ordinary indexing, `task[]` returns a visible value, even
#'   if the worker returned it invisibly. Collection is memoized.
#' @details The first submission may start a worker and stage arguments in
#'   shared memory. Subsequent submissions reuse the worker pool. Changes to
#'   the caller's environment are not propagated back from a worker. See the
#'   README for dynamic dependency discovery, diagnostics and portability.
#' @seealso [lapply.parallel()], [base::do.call()]
#' @examplesIf interactive()
#' task <- do.call.async(sum, list(1:100))
#' task[]
#' @export
#' @md
do.call.async <- function(what, args, quote = FALSE, envir = parent.frame()) {
  stopifnot("what must be a function or a nonempty character scalar" =
              is.function(what) || (is.character(what) && length(what) == 1L &&
              !is.na(what) && nzchar(what)),
            "args must be a list" = is.list(args),
            "quote must be TRUE or FALSE" = is.logical(quote) &&
              length(quote) == 1L && !is.na(quote),
            "envir must be an environment" = is.environment(envir))

  ctx <- new_snapshot()
  ctx$hints <- input_hints(args)
  if (is.character(what)) {
    if (is.null(find_binding(what, envir, "function"))) {
      stop("autopar dependency check (before submission): function '", what,
           "' was not found. Define it, load its package, or pass pkg::function_name.",
           call. = FALSE)
    }
    resolved_fun <- get(what, envir, mode = "function")
    preflight_direct(resolved_fun)
    capture_binding(what, envir, "function", ctx)
  } else {
    resolved_fun <- what
    preflight_direct(what)
  }
  if (!is.primitive(resolved_fun)) scan_language_inputs(args, environment(resolved_fun), ctx)
  if (!quote && !stable_env(envir)) {
    for (i in seq_along(args)) {
      if (!identical(args[[i]], base::quote(expr = ))) {
        capture_expr(args[[i]], envir, ctx)
      }
    }
  }
  payload <- list(what = capture_fun(what, ctx),
                  args = prepare_value(args, ctx),
                  quote = quote, envir = snapshot_env(envir, ctx))
  cap <- worker_limit()
  pool <- tryCatch(get_pool(min(cap, .ap$pending + 1L), cap),
                   error = function(e) stop(explain_worker_error(e, "do.call.async worker setup")))
  # Explicit zero wait prevents an indefinitely blocked submission when the
  # injection queue is full. The first call still pays startup/staging cost.
  # mizu captures the expression and evaluates it on the worker with
  # these four named bindings. Use the existing formal names so static
  # code analysis can also resolve every symbol in the expression.
  raw_task <- tryCatch(mizu::mizu_submit(
    pool,
    base::withVisible(base::do.call(what, args, quote = quote, envir = envir)),
    what = payload$what, args = payload$args, quote = payload$quote,
    envir = payload$envir, .timeout = 0
  ), error = function(e) stop(explain_worker_error(e, "do.call.async submission")))
  task <- new_task(raw_task, pool, payload)
  stopifnot("result must be an asynchronous task" = inherits(task, "autopar_task"))
  task
}

# Cheap scalar operations normally lose to base lapply once the parallel
# result-list allocation and staging costs are included. This is a conservative
# heuristic, not speculative execution or timing user functions twice.
cheap_scalar <- function(X, FUN, dots_empty) {
  if (!dots_empty || !is.atomic(X) || is.object(X)) return(FALSE)
  candidates <- list(identity, abs, sqrt, exp, log, sin, cos, tan,
                     is.na, is.null, is.finite, is.infinite, is.nan,
                     as.integer, as.double, as.logical, length, typeof)
  any(vapply(candidates, identical, logical(1), y = FUN))
}

#' Apply a function to each element in parallel
#'
#' An ordered, local parallel analogue of [base::lapply()] that automatically
#' reuses a shared-memory worker pool. No worker configuration is required.
#'
#' @param X A vector or list, or an object coercible to a list.
#' @param FUN A function or a name accepted by [base::match.fun()].
#' @param ... Additional arguments passed to `FUN` without reserving any names.
#' @return A list with the same length and names as the coerced `X`.
#' @details Empty and single-element inputs, a single available CPU and certain
#'   cheap scalar functions use base R directly. All other eligible maps use
#'   mizu's adaptive work-stealing map. Arguments in `...` are evaluated once
#'   before parallel submission. Task execution order is unspecified; returned
#'   results always follow input order. For reproducible parallel random draws,
#'   set the optional `autopar.seed` option (see README).
#' @seealso [do.call.async()], [base::lapply()]
#' @examplesIf interactive()
#' lapply.parallel(1:4, function(i) { Sys.sleep(0.1); i^2 })
#' @export
#' @md
lapply.parallel <- function(X, FUN, ...) {
  FUN <- match.fun(FUN)
  if (!is.vector(X) || is.object(X)) X <- as.list(X)
  stopifnot("FUN must resolve to a function" = is.function(FUN),
            "X must be a vector or list after coercion" = is.vector(X))
  n <- length(X)
  if (n <= 1L) return(base::lapply(X, FUN, ...))
  cap <- worker_limit()
  force_parallel <- isTRUE(getOption("autopar.force_parallel", FALSE))
  if (cap == 1L || (!force_parallel && cheap_scalar(X, FUN, ...length() == 0L))) {
    return(base::lapply(X, FUN, ...))
  }
  seed <- getOption("autopar.seed", NULL)
  stopifnot("autopar.seed must be NULL or one/two finite whole numbers" =
              is.null(seed) || (is.numeric(seed) && length(seed) %in% c(1L, 2L) &&
              all(is.finite(seed)) && all(seed == floor(seed)) &&
              abs(seed[1L]) <= .Machine$integer.max &&
              (length(seed) == 1L || seed[2L] >= 0)))

  ctx <- new_snapshot()
  preflight_direct(FUN)
  raw_dots <- list(...)
  ctx$hints <- unique(c(input_hints(X), input_hints(raw_dots)))
  ctx$hints <- ctx$hints[seq_len(min(64L, length(ctx$hints)))]
  if (!is.primitive(FUN)) {
    scan_language_inputs(X, environment(FUN), ctx)
    scan_language_inputs(raw_dots, environment(FUN), ctx)
  }
  # FUN, X and dots share the same snapshot context, so repeated references
  # to the same large vector are staged only once during this submission.
  fun <- capture_fun(FUN, ctx)
  dots <- prepare_value(raw_dots, ctx)
  input <- prepare_value(X, ctx)
  mapper <- make_mapper(fun, dots)
  pool <- tryCatch(get_pool(min(n, cap), cap),
                   error = function(e) stop(explain_worker_error(e, "lapply.parallel worker setup")))
  # All user's ... are in mapper's lexical frame, not in mizu_map's own ... .
  task <- tryCatch(mizu::mizu_map(pool, input, mapper, .seed = seed,
                         .stream = stream_map(input)),
                   error = function(e) stop(explain_worker_error(e, "lapply.parallel submission")))
  collected <- FALSE
  on.exit(if (!collected) try(mizu::mizu_cancel(task), silent = TRUE), add = TRUE)
  out <- tryCatch(mizu::mizu_collect(task),
                  error = function(e) stop(explain_worker_error(e, "lapply.parallel")))
  collected <- TRUE
  stopifnot("parallel map must return a list of the expected length" =
              is.list(out) && length(out) == n)
  if (!identical(names(out), names(X))) names(out) <- names(X)
  stopifnot("parallel map must preserve input names" = identical(names(out), names(X)))
  out
}

# Very large ordinary lists may otherwise need decoding on every worker.
# Estimate their size from at most sixteen evenly spaced elements rather
# than walking the whole list. This is intentionally a bounded heuristic.
stream_map <- function(x) {
  stream <- getOption("autopar.stream", NULL)
  stopifnot("autopar.stream must be NULL, TRUE or FALSE" =
              is.null(stream) || (is.logical(stream) && length(stream) == 1L &&
                !is.na(stream)))
  if (!is.null(stream)) return(stream)
  n <- length(x)
  if (!is.list(x) || n <= 1024L) return(FALSE)
  ii <- unique(round(seq(1, n, length.out = 16L)))
  # The estimate need not be exact; streaming is a memory/throughput tradeoff.
  n * as.numeric(lobstr::obj_size(x[ii])) / length(ii) >= 64 * 1024^2
}
