# A single submission context, discarded after the task has been staged.
# Shared references themselves are kept alive by the task until collection.
new_snapshot <- function() {
  threshold <- getOption("autopar.share_bytes", 1024^2)
  stopifnot("autopar.share_bytes must be non-negative (Inf disables sharing)" =
              is.numeric(threshold) && length(threshold) == 1L &&
              !is.na(threshold) && threshold >= 0)
  ctx <- new.env(parent = emptyenv())
  ctx$frames <- new.env(hash = TRUE, parent = emptyenv())
  ctx$busy <- new.env(hash = TRUE, parent = emptyenv())
  ctx$shared <- new.env(hash = TRUE, parent = emptyenv())
  ctx$threshold <- threshold
  ctx$hints <- character()
  ctx
}

stable_env <- function(e) {
  identical(e, emptyenv()) || identical(e, baseenv()) || isNamespace(e)
}

# Preserve lexical lookup order without copying unrelated frame contents.
# In particular, never serialize the whole caller's .GlobalEnv.
snapshot_env <- function(e, ctx) {
  if (stable_env(e)) return(e)
  key <- lobstr::obj_addr(e)
  if (exists(key, ctx$frames, inherits = FALSE)) {
    return(get(key, ctx$frames, inherits = FALSE)$copy)
  }
  dest <- new.env(parent = snapshot_env(parent.env(e), ctx))
  # Retain original environments until the snapshot is complete; addresses
  # cannot then be recycled by the garbage collector.
  assign(key, list(source = e, copy = dest), ctx$frames)
  dest
}

# Locate the actual binding frame. A function-position lookup skips values
# that are not functions, just as ordinary R evaluation does.
find_binding <- function(name, e, mode = "any") {
  while (!identical(e, emptyenv())) {
    if (exists(name, envir = e, inherits = FALSE)) {
      if (bindingIsActive(name, e)) {
        stop("Cannot snapshot active binding '", name, "'. Supply its value explicitly.",
             call. = FALSE)
      }
      if (identical(mode, "any") ||
          is.function(get(name, envir = e, inherits = FALSE))) return(e)
    }
    e <- parent.env(e)
  }
  NULL
}

capture_binding <- function(name, e, mode, ctx) {
  src <- find_binding(name, e, mode)
  if (is.null(src) || stable_env(src)) return(invisible(NULL))
  dest <- snapshot_env(src, ctx)
  if (exists(name, dest, inherits = FALSE)) return(invisible(NULL))
  key <- paste0(lobstr::obj_addr(src), ":", name)
  # Break cycles in recursive and mutually recursive closures.
  if (exists(key, ctx$busy, inherits = FALSE)) return(invisible(NULL))
  assign(key, TRUE, ctx$busy)
  on.exit(rm(list = key, envir = ctx$busy), add = TRUE)
  value <- get(name, envir = src, inherits = FALSE)
  if (is.call(value) || is.expression(value)) scan_dependencies(value, src, ctx)
  assign(name, prepare_value(value, ctx), envir = dest)
  invisible(NULL)
}

capture_globals <- function(fun, src, ctx) {
  if (stable_env(src)) return(invisible(NULL))
  refs <- codetools::findGlobals(fun, merge = FALSE)
  # Bind variable and function lookups separately so name masking works.
  invisible(lapply(refs$variables, capture_binding, e = src,
                   mode = "any", ctx = ctx))
  invisible(lapply(refs$functions, capture_binding, e = src,
                   mode = "function", ctx = ctx))
  # Include symbols hidden inside quoted expressions, literal lookup names,
  # and expressions used by data masks. Never evaluate arbitrary user expressions.
  locals <- union(names(formals(fun)), assigned_names(body(fun)))
  local_hints <- if (contains_dynamic_lookup(body(fun)))
    local_name_hints(body(fun), src, locals, ctx$hints) else list()
  scan_dependencies(body(fun), src, ctx, locals, local_hints)
  defaults <- as.list(formals(fun))
  for (i in seq_along(defaults)) {
    if (!identical(defaults[[i]], quote(expr = )))
      scan_dependencies(defaults[[i]], src, ctx, locals, local_hints)
  }
  invisible(NULL)
}

capture_expr <- function(expr, src, ctx) {
  if (!stable_env(src) && (is.call(expr) || is.symbol(expr))) {
    # A dummy closure is only inspected; the expression is never evaluated.
    capture_globals(as.function(list(expr), envir = src), src, ctx)
  }
  invisible(NULL)
}

capture_fun <- function(fun, ctx) {
  if (!is.function(fun) || is.primitive(fun)) return(fun)
  src <- environment(fun)
  if (stable_env(src)) return(fun)
  dest <- snapshot_env(src, ctx)
  capture_globals(fun, src, ctx)
  environment(fun) <- dest
  # Debug/source references can retain unrelated source-file environments.
  attr(fun, "srcref") <- NULL
  attr(fun, "wholeSrcref") <- NULL
  attr(fun, "srcfile") <- NULL
  fun
}

# Share only sufficiently large, ordinary atomic data. lobstr measures the
# real footprint, so compact ALTREP sequences are not expanded unnecessarily.
# Never cache a user object across submissions: by-reference mutation exists.
share_vector <- function(x, ctx) {
  if (!is.atomic(x) || is.null(x) || is.infinite(ctx$threshold) ||
      mori::is_shared(x)) return(x)
  if (is.object(x) && !all(class(x) %in%
      c("matrix", "array", "factor", "ordered", "Date", "POSIXct", "POSIXt",
        "difftime", "integer64"))) return(x)
  # Cheap upper-bound filter for small numeric/raw inputs. Character data
  # can contain long strings, so use the real footprint for those.
  if (!is.character(x) && length(x) * 16 < ctx$threshold) return(x)
  if (as.numeric(lobstr::obj_size(x)) < ctx$threshold) return(x)
  key <- lobstr::obj_addr(x)
  if (exists(key, ctx$shared, inherits = FALSE)) {
    return(get(key, ctx$shared, inherits = FALSE)$value)
  }
  # A recoverable allocation/unsupported-type error does not justify
  # re-running user code; simply leave this input on the ordinary path.
  shared <- tryCatch(mori::share(x), error = function(e) x)
  assign(key, list(original = x, value = shared), envir = ctx$shared)
  shared
}

prepare_value <- function(x, ctx, depth = 0L) {
  if (is.function(x)) return(capture_fun(x, ctx))
  if (typeof(x) == "externalptr" || inherits(x, "connection")) {
    stop("External pointers and open connections cannot be moved to another R process.",
         call. = FALSE)
  }
  if (inherits(x, "formula")) {
    src <- environment(x)
    if (!is.null(src) && !stable_env(src)) {
      # Formulas typically resolve variables from their data argument, but
      # capture discoverable lexical names as well.
      invisible(lapply(as.list(x)[-1L], capture_expr, src = src, ctx = ctx))
      environment(x) <- snapshot_env(src, ctx)
    }
    return(x)
  }
  if (is.atomic(x)) return(share_vector(x, ctx))
  # Keep ordinary long lists on mizu's direct map/serialization path rather
  # than adding an expensive R traversal for every small scalar element.
  if (is.list(x) && (is.null(attr(x, "class")) ||
      identical(class(x), "data.frame")) && depth < 8L && length(x) <= 1024L) {
    # Single-bracket replacement preserves NULL elements and attributes.
    y <- x
    for (i in seq_along(x)) {
      if (!identical(x[[i]], quote(expr = ))) {
        z <- prepare_value(x[[i]], ctx, depth + 1L)
        # Avoid replacing unchanged values (and copying list headers).
        if (!identical(lobstr::obj_addr(z), lobstr::obj_addr(x[[i]]))) {
          y[i] <- list(z)
        }
      }
    }
    return(y)
  }
  x
}

# A direct call to FUN on the worker, with constants in a small environment.
# No per-element do.call(), and no collision between mizu's dot-prefixed
# controls and names supplied through the user's ... .
make_mapper <- function(fun, dots) {
  if (!length(dots)) return(fun)
  dest <- new.env(parent = baseenv())
  dest$.ap_fun <- fun
  keys <- paste0(".ap_arg_", seq_along(dots))
  for (i in seq_along(dots)) assign(keys[[i]], dots[[i]], envir = dest)
  expr <- c(list(quote(.ap_fun), quote(.ap_item)), lapply(keys, as.name))
  if (!is.null(names(dots))) names(expr) <- c("", "", names(dots))
  as.function(c(alist(.ap_item = ), list(as.call(expr))), envir = dest)
}
