# Deterministic realistic fixtures: panel data, regression, portfolio risk,
# irregular missing values, nested records, and data-mask expressions.
panel_fixture <- function(n = 6000L) {
  i <- seq_len(n)
  # Cycle through all firms within each year, rather than confounding
  # firm and year. Each complete 144-row block covers every firm/year pair.
  year <- 2010L + ((i - 1L) %/% 12L) %% 12L
  day <- ((i - 1L) %/% 144L) %% 365L
  data.frame(firm = factor(rep(LETTERS[1:12], length.out = n)),
             year = year, date = as.Date(sprintf("%04d-01-01", year)) + day,
             sales = 100 + i %% 97L + sin(i),
             cost = 30 + i %% 23L + cos(i),
             employees = 5L + i %% 31L,
             region = factor(rep(c("north", "south", "west"), each = 5L,
                                 length.out = n)),
             weight = 1 + (i %% 19L) / 10)
}

test_that("panel fixture contains repeated observations across years within firms", {
  # This guard is deliberately independent of the worker pool. It detects
  # invalid model fixtures even when the machine has only one available CPU.
  panel <- panel_fixture()
  groups <- split(panel, panel$firm)
  expect_true(all(vapply(groups, function(d) length(unique(d$year)) == 12L,
                        logical(1))))
  expect_true(all(vapply(groups, function(d) all(table(d$year) > 1L),
                        logical(1))))
  expect_identical(format(panel$date, "%Y"), as.character(panel$year))
})

test_that("weighted panel regressions match sequential coefficient estimates", {
  can_parallel()
  panel <- panel_fixture()
  panel$sales[seq(7L, nrow(panel), by = 37L)] <- NA_real_
  groups <- split(panel, panel$firm)
  f <- function(d) {
    model <- stats::lm(sales ~ cost + employees + factor(year), data = d,
                       weights = weight, na.action = stats::na.omit)
    list(coefficients = stats::coef(model), n = stats::nobs(model),
         residual_sd = stats::sigma(model))
  }
  # Validate the ordinary base-R calculation before submitting any work.
  # A broken model or fixture must not be misreported as a parallel bug.
  reference <- lapply(groups, f)
  expect_true(all(vapply(reference, function(z) {
    all(is.finite(z$coefficients)) && is.finite(z$residual_sd) && z$n > 0L
  }, logical(1))))
  expect_equal(vapply(reference, function(z) as.integer(z$n), integer(1)),
               vapply(groups, function(d) as.integer(sum(!is.na(d$sales))), integer(1)))
  actual <- lapply.parallel(groups, f)
  expect_equal(actual, reference, tolerance = 1e-10)
})

test_that("dynamic lexical lookups handle literals, captured names and input names", {
  can_parallel()
  series_A <- c(1, NA, 3, 5)
  series_B <- c(2, 4, NA, 8)
  name <- "series_A"
  expect_equal(do.call.async(function() mean(get(name), na.rm = TRUE), list())[], 3)
  expect_equal(do.call.async(function() mget(c("series_A", "series_B"), inherits = TRUE), list())[],
               list(series_A = series_A, series_B = series_B))
  f <- function(region) mean(get(paste0("series_", region)), na.rm = TRUE)
  expect_equal(lapply.parallel(c(A = "A", B = "B"), f),
               lapply(c(A = "A", B = "B"), f))
  series_1 <- series_A
  series_2 <- series_B
  g <- function(i) {
    nm <- paste0("series_", i)
    mean(get(nm), na.rm = TRUE)
  }
  expect_equal(lapply.parallel(1:2, g), lapply(1:2, g))
  expect_equal(do.call.async(function(nm) sum(get(nm), na.rm = TRUE),
                             list("series_B"))[], 14)
})

test_that("quoted and parsed expressions retain external lexical constants", {
  panel <- panel_fixture(1200L)
  exchange_rate <- 1.08
  fixed_fee <- 2.5
  expr <- quote(sales * exchange_rate - fixed_fee)
  text <- "sales * exchange_rate - fixed_fee"
  f <- function(d) mean(eval(expr, d))
  g <- function(d) mean(eval(parse(text = text), d))
  expect_equal(do.call.async(f, list(panel))[], f(panel))
  expect_equal(do.call.async(g, list(panel))[], g(panel))
  h <- function(d, code) mean(eval(code, d))
  expect_equal(do.call.async(h, list(panel, expr), quote = TRUE)[], h(panel, expr))
  expect_equal(do.call.async(function(d) with(d, mean(sales * exchange_rate)),
                             list(panel))[], with(panel, mean(sales * exchange_rate)))
})

test_that("explicit formulas capture helper functions and constants", {
  panel <- panel_fixture(1200L)
  scale_cost <- 10
  transform_cost <- function(x) x / scale_cost
  form <- sales ~ transform_cost(cost) + employees
  f <- function(d, formula) stats::coef(stats::lm(formula, data = d))
  expect_equal(do.call.async(f, list(panel, form))[], f(panel, form), tolerance = 1e-10)
})

test_that("portfolio matrix workloads preserve attributes and numerical accuracy", {
  can_parallel()
  i <- seq_len(24000L)
  returns <- matrix(sin(i / 11) + cos(i / 31), ncol = 8L,
                    dimnames = list(NULL, paste0("asset", 1:8))) / 100
  scenarios <- setNames(lapply(1:12, function(j) {
    w <- (seq_len(8L) + j) %% 9L + 1L
    w / sum(w)
  }), paste0("portfolio", 1:12))
  old <- options(autopar.share_bytes = 1024)
  on.exit(options(old), add = TRUE)
  f <- function(w) {
    daily <- drop(returns %*% w)
    list(mean = mean(daily), volatility = stats::sd(daily),
         quantiles = stats::quantile(daily, c(.01, .05, .5, .95, .99)),
         covariance = stats::cov(returns))
  }
  expect_equal(lapply.parallel(scenarios, f), lapply(scenarios, f), tolerance = 1e-10)
})

test_that("heterogeneous records preserve missing values, classes and names", {
  can_parallel()
  rows <- lapply(1:12, function(i) list(
    id = sprintf("record-%02d", i), date = as.Date("2020-01-01") + i,
    stamp = as.POSIXct("2020-01-01", tz = "UTC") + i,
    group = factor(c("low", "high", NA), levels = c("low", "high"), ordered = TRUE),
    measurements = c(i, NA_real_, Inf, -Inf, NaN), raw = as.raw(c(0, i, 255)),
    nested = list(kept = NULL, z = 1 + 2i)))
  names(rows) <- paste0("r", 1:12)
  f <- function(x) list(record = x, finite = sum(is.finite(x$measurements)),
                         date = x$date + 7L)
  expect_equal(lapply.parallel(rows, f), lapply(rows, f))
})

test_that("data.table aggregation with computed columns agrees with base mapping", {
  skip_if_not_installed("data.table")
  can_parallel()
  panel <- panel_fixture()
  groups <- split(panel, panel$firm)
  column <- "sales"
  correction <- 1.15
  f <- function(d) {
    .datatable.aware <- TRUE
    dt <- data.table::as.data.table(d)
    # Explicit namespace use loads the method on a fresh worker.
    out <- dt[, list(total = sum(get(column) * correction)), by = region]
    as.data.frame(out)
  }
  reference <- lapply(groups, f)
  expect_equal(lapply.parallel(groups, f), reference, tolerance = 1e-10)
})

test_that("missing direct dependencies are diagnosed before submission", {
  expect_error(do.call.async("autopar_nonexistent_fun_92", list()),
               "before submission.*autopar_nonexistent_fun_92")
  expect_error(do.call.async(function() get("autopar_nonexistent_value_92"), list()),
               "before submission.*autopar_nonexistent_value_92")
  expect_error(do.call.async(function() autopar_nonexistent_value_92, list()),
               "before submission.*autopar_nonexistent_value_92")
  expect_error(do.call.async(function() autopar_nonexistent_fun_92(), list()),
               "before submission.*autopar_nonexistent_fun_92")
  # Missing names in unused branches are not preflight errors.
  expect_identical(do.call.async(function() if (FALSE) missing_92 else 7L, list())[], 7L)
  expect_identical(do.call.async(function() get0("missing_92", ifnotfound = 3L), list())[], 3L)
})

test_that("a worker error retains its text, supplies a remedy, and is cached", {
  task <- do.call.async(function(n) get(sprintf("autopar_missing_%d", n)), list(927L))
  # This is intentionally a runtime-dependent lookup outside the heuristic.
  e <- tryCatch(task[], error = identity)
  expect_s3_class(e, "autopar_worker_error")
  expect_match(conditionMessage(e), "autopar_missing_927")
  expect_match(conditionMessage(e), "explicit arguments")
  expect_true(inherits(e$parent, "condition"))
  expect_identical(tryCatch(task[], error = identity), e)
})

test_that("overlapping model fits return independently collected estimates", {
  panel <- panel_fixture(12000L)
  f <- function(d, formula) stats::coef(stats::lm(formula, data = d))
  a <- do.call.async(f, list(panel, sales ~ cost + employees))
  b <- do.call.async(f, list(panel, sales ~ cost * employees))
  expect_equal(b[], f(panel, sales ~ cost * employees), tolerance = 1e-10)
  expect_equal(a[], f(panel, sales ~ cost + employees), tolerance = 1e-10)
  expect_identical(a[], a[])
})
