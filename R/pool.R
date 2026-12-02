# Mutable state is process-local; no workers start during package loading.
.ap <- new.env(parent = emptyenv())

.onLoad <- function(libname, pkgname) {
  .ap$pid <- Sys.getpid()
  .ap$pool <- NULL
  .ap$capacity <- 0L
  .ap$workers <- 0L
  .ap$pending <- 0L
  .ap$cores <- NULL
  invisible(NULL)
}

.onUnload <- function(libpath) {
  if (identical(.ap$pid, Sys.getpid()) && !is.null(.ap$pool)) {
    try(mizu::mizu_pool_stop(.ap$pool, timeout = 1), silent = TRUE)
    .ap$pool <- NULL
  }
  invisible(NULL)
}

# An explicit option may lower, but not silently exceed, the CPU allocation.
worker_limit <- function() {
  cap <- getOption("autopar.workers", 16L)
  stopifnot("autopar.workers must be a positive whole number" =
              is.numeric(cap) && length(cap) == 1L && is.finite(cap) &&
              cap >= 1 && cap == floor(cap))
  if (is.null(.ap$cores)) .ap$cores <- parallelly::availableCores()
  as.integer(min(cap, 63L, .ap$cores))
}

# Reuse a worker's current pool for nested work, then a user-set default pool.
# Only an autopar-owned pool is resized or shut down by this package.
get_pool <- function(wanted, cap) {
  current <- mizu::mizu_current_pool()
  if (!is.null(current)) return(current)
  default <- mizu::mizu_default_pool()
  if (!is.null(default)) return(default)

  if (!identical(.ap$pid, Sys.getpid())) {
    stop("autopar pools cannot be inherited by forked R processes; use a fresh R process.",
         call. = FALSE)
  }
  wanted <- as.integer(max(1, min(wanted, cap)))
  if (!is.null(.ap$pool)) {
    # Snapshot only; never retry a submitted computation. A stopped pool can
    # be replaced for FUTURE submissions. Existing handles retain their pool.
    status <- tryCatch(mizu::mizu_pool_info(.ap$pool), error = function(e) NULL)
    if (is.null(status) || isTRUE(status$shutdown)) {
      .ap$pool <- NULL
      .ap$pending <- 0L
    } else {
      .ap$workers <- sum(status$workers == "live")
    }
  }
  if (is.null(.ap$pool)) {
    # Smaller rings reduce fixed shared-memory use, while retaining enough
    # result slots per submitter for queued async calls and nested maps.
    pool <- mizu::mizu_pool(
      n_workers = wanted, max_workers = cap, max_submitters = cap + 1L,
      injection_cap = 256L, per_worker_cap = 256L,
      result_slots = max(4096L, 256L * (cap + 1L))
    )
    .ap$pool <- pool
    .ap$capacity <- cap
    .ap$workers <- wanted
    .ap$pending <- 0L
  } else {
    wanted <- min(wanted, .ap$capacity)
    if (wanted > .ap$workers) {
      # A startup failure can stop the existing pool, so propagate the
      # failure rather than retrying tasks with possible side effects.
      mizu::mizu_spawn_workers(.ap$pool, n = wanted - .ap$workers)
      .ap$workers <- wanted
    }
  }
  .ap$pool
}

owned_pool <- function(pool) {
  identical(.ap$pid, Sys.getpid()) && !is.null(.ap$pool) &&
    identical(pool, .ap$pool)
}
