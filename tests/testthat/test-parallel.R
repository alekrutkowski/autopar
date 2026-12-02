test_that("ordered maps preserve names, values, NULLs and coercion", {
  can_parallel()
  xs <- setNames(as.list(1:8), c("x", "x", "", NA, "a", "b", "c", "d"))
  f <- function(x) if (x == 3L) NULL else x * x
  expect_identical(lapply.parallel(xs, f), lapply(xs, f))
  expect_identical(lapply.parallel(data.frame(x = 1:4, y = 5:8), sum),
                   lapply(data.frame(x = 1:4, y = 5:8), sum))
  expect_identical(lapply.parallel(factor(c("a", "b", "a")), as.character),
                   lapply(factor(c("a", "b", "a")), as.character))
  expect_identical(lapply.parallel(list(1:3, 4:6), "sum"), list(6L, 15L))
})

test_that("parallel maps really execute on multiple worker PIDs", {
  can_parallel()
  pids <- unlist(lapply.parallel(1:16, function(i) {
    Sys.sleep(0.08)
    Sys.getpid()
  }), use.names = FALSE)
  expect_true(length(unique(pids)) >= 2L)
  expect_false(Sys.getpid() %in% pids)
})

test_that("dots are forwarded with no backend control-name collisions", {
  can_parallel()
  f <- function(x, .seed, .template, .pool, .timeout, .collect, .n_chunks,
                .stream, .f, .x) {
    c(x, .seed, .template, .pool, .timeout, .collect, .n_chunks, .stream, .f, .x)
  }
  dots <- list(.seed = 1L, .template = 2L, .pool = 3L, .timeout = 4L,
               .collect = 5L, .n_chunks = 6L, .stream = 7L, .f = 8L, .x = 9L)
  expect_identical(do.call(lapply.parallel, c(list(1:8, f), dots)),
                   do.call(lapply, c(list(1:8, f), dots)))
  expect_identical(lapply.parallel(1:8, `+`, 2L), lapply(1:8, `+`, 2L))
  expect_identical(lapply.parallel(list(1:2, 3:4), c, a = NULL),
                   lapply(list(1:2, 3:4), c, a = NULL))
})

test_that("shared vector staging handles repeated references and compact ALTREP", {
  can_parallel()
  old <- options(autopar.share_bytes = 1024)
  on.exit(options(old), add = TRUE)
  data <- rep(1.5, 20000L)
  f <- function(i, other) c(data[[i]], other[[i]])
  expect_identical(lapply.parallel(1:8, f, other = data),
                   lapply(1:8, f, other = data))
  expect_identical(lapply.parallel(1:4, function(i, x) x[[i]], x = 1:1000000),
                   as.list(1:4))
  ctx <- autopar:::new_snapshot()
  shared <- autopar:::prepare_value(data, ctx)
  expect_true(mori::is_shared(shared))
  expect_identical(lobstr::obj_addr(shared),
                   lobstr::obj_addr(autopar:::prepare_value(data, ctx)))
  expect_false(mori::is_shared(autopar:::prepare_value(1:1000000, ctx)))
})

test_that("map RNG streams are reproducible with an explicit seed", {
  can_parallel()
  old <- options(autopar.seed = 123L)
  on.exit(options(old), add = TRUE)
  f <- function(i) stats::rnorm(3L)
  a <- lapply.parallel(1:12, f)
  b <- lapply.parallel(1:12, f)
  expect_identical(a, b)
  expect_false(identical(a[[1L]], a[[2L]]))
})

test_that("nested maps reuse workers and propagate errors", {
  can_parallel()
  expect_identical(lapply.parallel(1:4, function(i) {
    autopar::lapply.parallel(1:3, function(j) i + j)
  }), lapply(1:4, function(i) lapply(1:3, function(j) i + j)))
  expect_error(lapply.parallel(1:6, function(i) {
    if (i == 3L) stop("element failed")
    i
  }), "element failed")
})
