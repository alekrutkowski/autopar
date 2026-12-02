test_that("the namespace has exactly the two requested exports", {
  expect_setequal(getNamespaceExports("autopar"),
                  c("do.call.async", "lapply.parallel"))
  expect_identical(names(formals(do.call.async)), names(formals(base::do.call)))
  expect_identical(names(formals(lapply.parallel)), names(formals(base::lapply)))
})

test_that("sequential fast paths are equivalent to base R", {
  expect_identical(lapply.parallel(integer(), stop), list())
  expect_identical(lapply.parallel(c(a = 2L), sqrt), list(a = sqrt(2L)))
  expect_identical(lapply.parallel(c(a = -1, b = 2), abs),
                   lapply(c(a = -1, b = 2), abs))
  expect_identical(lapply.parallel(1:10, identity), lapply(1:10, identity))
})

test_that("async calls return values, preserve NULL and cache collection", {
  task <- do.call.async(sum, list(1:10, na.rm = TRUE))
  expect_s3_class(task, "autopar_task")
  expect_identical(task[], 55L)
  expect_identical(task[], 55L)
  task2 <- do.call.async(function() invisible(NULL), list())
  expect_identical(task2[], NULL)
  expect_error(task[1], "Use task")
})

test_that("collection preserves values and printing respects worker visibility", {
  f <- function(x) invisible(x)
  # The worker must preserve visibility, including for NULL. The primitive
  # `[` always returns visibly; it cannot propagate an S3 method's flag.
  for (value in list(NULL, 17L)) {
    task <- do.call.async(f, list(value))
    reference <- withVisible(base::do.call(f, list(value)))
    expect_identical(reference$visible, FALSE)
    expect_identical(autopar:::collect_task(task), reference)
    expect_identical(withVisible(task[]), list(value = value, visible = TRUE))
    expect_output(print(task), NA)
    expect_identical(task[], value)
  }
  task <- do.call.async(identity, list(17L))
  expect_identical(autopar:::collect_task(task), list(value = 17L, visible = TRUE))
  expect_output(print(task), "17", fixed = TRUE)
})

test_that("async evaluation uses a separate R process", {
  task <- do.call.async(Sys.getpid, list())
  expect_false(identical(task[], Sys.getpid()))
})

test_that("async jobs can overlap caller work", {
  # A handshake rather than a brittle timing threshold: the worker waits
  # for a file that the caller can only write AFTER submission returns.
  flag <- tempfile()
  on.exit(unlink(flag), add = TRUE)
  task <- do.call.async(function(flag) {
    until <- Sys.time() + 10
    while (!file.exists(flag) && Sys.time() < until) Sys.sleep(0.01)
    file.exists(flag)
  }, list(flag))
  expect_true(file.create(flag))
  expect_true(task[])
})

test_that("function names, quoted expressions and envir work", {
  e <- new.env(parent = baseenv())
  e$offset <- 10L
  e$add <- function(x) x + offset
  environment(e$add) <- e
  expect_identical(do.call.async("add", list(quote(offset + 2L)), envir = e)[], 22L)
  expect_identical(do.call.async(identity, list(quote(a + b)), quote = TRUE)[],
                   quote(a + b))
  expect_identical(do.call.async(`[`, alist(1:4, 2L))[], 2L)
  expect_identical(do.call.async(`[`, list(matrix(1:4, 2), quote(expr = ), 2L))[],
                   3:4)
})

test_that("lexical snapshots capture closures, helpers, defaults and recursion", {
  factory <- function(a) {
    helper <- function(x) x * a
    function(x, b = a) helper(x) + b
  }
  f <- factory(3L)
  original <- environment(f)
  expect_identical(do.call.async(f, list(2L))[], 9L)
  expect_identical(environment(f), original)
  rec <- function(n) if (n <= 1L) 1L else n * rec(n - 1L)
  expect_identical(do.call.async(rec, list(5L))[], 120L)
  even <- function(n) if (n == 0L) TRUE else odd(n - 1L)
  odd <- function(n) if (n == 0L) FALSE else even(n - 1L)
  expect_true(do.call.async(even, list(8L))[])
})

test_that("submission snapshots an ordinary captured value", {
  x <- 8L
  task <- do.call.async(function() { Sys.sleep(0.05); x }, list())
  x <- 99L
  expect_identical(task[], 8L)
})

test_that("remote errors are raised and cached", {
  task <- do.call.async(function() stop("autopar test error"), list())
  expect_error(task[], "autopar test error")
  expect_error(task[], "autopar test error")
  expect_identical(do.call.async(sum, list(2L, 3L))[], 5L)
})

test_that("async result can be consumed through the event loop", {
  skip_if_not_installed("promises")
  skip_if_not_installed("later")
  task <- do.call.async(function() 42L, list())
  received <- NULL
  p <- promises::then(promises::as.promise(task), function(value) {
    received <<- value
    value
  })
  until <- Sys.time() + 10
  while (is.null(received) && Sys.time() < until) later::run_now(0.1)
  expect_identical(received, 42L)
  expect_identical(task[], 42L)
})
