# Task handles cache the first collection (including errors and NULL values).
# A handle pins the staged input until the worker has finished with it.
new_task <- function(task, pool, payload) {
  x <- new.env(parent = emptyenv())
  x$state <- "pending"
  x$pid <- Sys.getpid()
  x$task <- task
  x$pool <- pool
  x$payload <- payload
  x$owned <- owned_pool(pool)
  if (x$owned) .ap$pending <- .ap$pending + 1L
  class(x) <- "autopar_task"
  reg.finalizer(x, finalize_task, onexit = FALSE)
  x
}

release_task <- function(x) {
  if (x$owned && owned_pool(x$pool)) {
    .ap$pending <- max(0L, .ap$pending - 1L)
  }
  x$owned <- FALSE
  x$task <- NULL
  x$pool <- NULL
  x$payload <- NULL
  invisible(NULL)
}

finalize_task <- function(x) {
  if (!identical(x$pid, Sys.getpid())) return(invisible(NULL))
  if (identical(x$state, "pending")) {
    try(mizu::mizu_cancel(x$task), silent = TRUE)
    release_task(x)
  }
  invisible(NULL)
}

check_task <- function(x) {
  if (!identical(x$pid, Sys.getpid())) {
    stop("An autopar task handle is only usable in the R process that created it.",
         call. = FALSE)
  }
  invisible(NULL)
}

finish_task <- function(x, result) {
  stopifnot("worker response must preserve value and visibility" =
              is.list(result) && identical(names(result), c("value", "visible")) &&
              is.logical(result$visible) && length(result$visible) == 1L &&
              !is.na(result$visible))
  x$result <- result
  x$state <- "resolved"
  release_task(x)
  invisible(NULL)
}

fail_task <- function(x, error) {
  x$error <- explain_worker_error(error, "do.call.async")
  x$state <- "failed"
  release_task(x)
  invisible(NULL)
}

collect_task <- function(x) {
  check_task(x)
  if (identical(x$state, "promising")) {
    stop("A promise is already collecting this task; use the promise callback.",
         call. = FALSE)
  }
  if (identical(x$state, "pending")) {
    tryCatch(finish_task(x, mizu::mizu_collect(x$task)),
             error = function(e) fail_task(x, e))
  }
  if (identical(x$state, "failed")) stop(x$error)
  x$result
}

#' @export
`[.autopar_task` <- function(x, i, ..., drop = TRUE) {
  if (!missing(i) || ...length() > 0L) {
    stop("Use task[] to collect, then index the returned R object.", call. = FALSE)
  }
  # The primitive `[` forces visibility after S3 dispatch. Return the
  # ordinary value; print.autopar_task uses the stored worker visibility.
  collect_task(x)$value
}

#' @export
print.autopar_task <- function(x, ...) {
  result <- collect_task(x)
  if (result$visible) print(result$value, ...)
  invisible(x)
}

# Delayed S3 registration keeps promises an optional dependency.
#' @exportS3Method promises::as.promise
as.promise.autopar_task <- function(x) {
  check_task(x)
  if (identical(x$state, "resolved")) return(promises::promise_resolve(x$result$value))
  if (identical(x$state, "failed")) return(promises::promise_reject(x$error))
  if (identical(x$state, "promising")) return(x$promise)
  p <- promises::as.promise(x$task)
  x$state <- "promising"
  x$promise <- promises::then(
    p,
    onFulfilled = function(result) {
      tryCatch({
        finish_task(x, result)
        result$value
      }, error = function(e) {
        fail_task(x, e)
        stop(x$error)
      })
    },
    onRejected = function(e) {
      fail_task(x, e)
      stop(x$error)
    }
  )
  x$promise
}
