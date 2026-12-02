# Conservative supplementary analysis; no speculative execution of user code.
# Only inspect literal names or simple captured character bindings.
# Bound the extra work: examine at most 64 candidate names per expression.
name_candidates <- function(x) {
  if (!is.character(x) || is.object(x) || length(x) > 64L) return(character())
  unique(x[!is.na(x) & nzchar(x) & nchar(x) <= 256L])
}

lookup_tokens <- function(x) {
  if (!is.object(x) && is.atomic(x) && length(x) <= 64L &&
      (is.character(x) || is.numeric(x) || is.logical(x))) {
    return(name_candidates(as.character(x[!is.na(x)])))
  }
  character()
}

input_hints <- function(x) {
  if (is.atomic(x)) return(lookup_tokens(x))
  if (!is.list(x) || is.object(x) || length(x) > 64L) return(character())
  found <- unique(unlist(lapply(seq_along(x), function(i) {
    if (identical(x[[i]], quote(expr = ))) return(character())
    lookup_tokens(x[[i]])
  }), use.names = FALSE))
  head <- seq_len(min(64L, length(found)))
  as.character(found[head])
}

# Determine likely local names without executing assignments. This is a
# conservative exclusion list, not a complete lexical-scope analyser.
assigned_names <- function(x) {
  if (!is.call(x)) return(character())
  op <- if (is.symbol(x[[1L]])) as.character(x[[1L]]) else ""
  if (op %in% c("function", "quote", "substitute", "expression")) return(character())
  own <- if (op %in% c("<-", "=", "for") && length(x) >= 2L &&
             is.symbol(x[[2L]])) as.character(x[[2L]]) else character()
  unique(c(own, unlist(lapply(seq_along(x)[-1L], function(i) {
    if (identical(x[[i]], quote(expr = ))) character() else assigned_names(x[[i]])
  }), use.names = FALSE)))
}

lookup_names <- function(x, src, locals, hints = character(), local_hints = list(), tokens = FALSE) {
  if (is.character(x)) return(name_candidates(x))
  if (tokens && is.atomic(x)) return(lookup_tokens(x))
  if (is.symbol(x)) {
    if (as.character(x) %in% locals) {
      candidates <- local_hints[[as.character(x)]]
      if (length(candidates)) return(candidates)
      return(hints)
    }
    e <- find_binding(as.character(x), src)
    if (!is.null(e) && !stable_env(e)) {
      value <- get(as.character(x), e, inherits = FALSE)
      if (is.character(value)) return(name_candidates(value))
      if (tokens) return(lookup_tokens(value))
    }
  }
  # Recognize simple literal c(...) and paste0(...) name construction. Do
  # not evaluate calls or dispatch user methods in the submitting process.
  if (is.call(x) && is.symbol(x[[1L]]) &&
      as.character(x[[1L]]) %in% c("c", "paste0") && length(x) <= 5L &&
      is.null(names(as.list(x)))) {
    parts <- lapply(seq_along(x)[-1L], function(i) {
      if (identical(x[[i]], quote(expr = ))) character() else
        lookup_names(x[[i]], src, locals, hints, local_hints,
                     tokens = identical(x[[1L]], quote(paste0)))
    })
    if (!length(parts) || any(lengths(parts) == 0L)) return(character())
    if (as.character(x[[1L]]) == "c") return(name_candidates(unlist(parts)))
    if (prod(lengths(parts)) <= 64L) {
      return(Reduce(function(a, b) as.vector(outer(a, b, paste0)), parts))
    }
  }
  character()
}

# Only reject provably absent names in a direct, unconditional base get().
# Missing symbols in branches, formulas or data masks are not errors here.
preflight_direct <- function(fun) {
  if (!is.function(fun) || is.primitive(fun)) return(invisible(NULL))
  src <- environment(fun)
  if (stable_env(src)) return(invisible(NULL))
  expr <- body(fun)
  if (is.call(expr) && identical(expr[[1L]], quote(`{`)) && length(expr) == 2L)
    expr <- expr[[2L]]
  direct_get <- is.call(expr) && length(expr) == 2L && (
    identical(expr[[1L]], quote(base::get)) ||
    (identical(expr[[1L]], quote(get)) && !"get" %in% names(formals(fun)) &&
      identical(get("get", src, mode = "function"), base::get)))
  if (direct_get) {
    target <- lookup_names(expr[[2L]], src, names(formals(fun)))
    if (length(target) == 1L && !target %in% names(formals(fun)) &&
        is.null(find_binding(target, src))) {
      stop("autopar dependency check (before submission): get() cannot find '",
           target, "'. Define it in the function's lexical environment, pass it ",
           "as an explicit argument, or use a named list instead of get().", call. = FALSE)
    }
  }
  if (is.symbol(expr)) {
    name <- as.character(expr)
    if (nzchar(name) && !name %in% names(formals(fun)) &&
        name != "..." && !grepl("^\\.\\.[0-9]+$", name) &&
        is.null(find_binding(name, src))) {
      stop("autopar dependency check (before submission): object '", name,
           "' was not found. Define it in the function's lexical environment or pass it as an argument.",
           call. = FALSE)
    }
  }
  # Ordinary direct call to a missing function is equally unambiguous.
  if (is.call(expr) && is.symbol(expr[[1L]])) {
    op <- as.character(expr[[1L]])
    if (nzchar(op) && !op %in% names(formals(fun)) &&
        is.null(find_binding(op, src, "function"))) {
      stop("autopar dependency check (before submission): function '", op,
           "' was not found. Define it, load its package, or use pkg::function_name.",
           call. = FALSE)
    }
  }
  invisible(NULL)
}

# Collect likely values of straightforward assignments without executing them.
# Traverse syntax in source order; union values across branches and reassignments.
local_name_hints <- function(expr, src, locals, hints) {
  found <- list()
  walk <- function(x) {
    if (!is.call(x)) return(invisible(NULL))
    op <- if (is.symbol(x[[1L]])) as.character(x[[1L]]) else ""
    if (op %in% c("function", "quote", "substitute", "expression")) return(invisible(NULL))
    if (op %in% c("<-", "=") && length(x) == 3L && is.symbol(x[[2L]]) &&
        !identical(x[[3L]], quote(expr = ))) {
      key <- as.character(x[[2L]])
      if (length(found) < 64L || key %in% names(found)) {
        values <- lookup_names(x[[3L]], src, locals, hints, found, tokens = TRUE)
        values <- unique(c(found[[key]], values))
        found[[key]] <<- values[seq_len(min(64L, length(values)))]
      }
    }
    invisible(lapply(seq_along(x)[-1L], function(i) {
      if (!identical(x[[i]], quote(expr = ))) walk(x[[i]])
    }))
  }
  walk(expr)
  found
}

scan_dependencies <- function(expr, src, ctx, locals = character(), local_hints = list()) {
  if (stable_env(src)) return(invisible(NULL))
  if (is.symbol(expr)) {
    name <- as.character(expr)
    if (nzchar(name) && !name %in% locals && name != "...") {
      capture_binding(name, src, "any", ctx)
    }
    return(invisible(NULL))
  }
  if (!is.call(expr) && !is.expression(expr)) return(invisible(NULL))
  parts <- as.list(expr)
  if (!length(parts)) return(invisible(NULL))
  head <- parts[[1L]]
  op <- if (is.symbol(head)) as.character(head) else if (
    is.call(head) && length(head) == 3L && is.symbol(head[[1L]]) &&
    as.character(head[[1L]]) %in% c("::", ":::")) as.character(head[[3L]]) else ""
  if (op %in% c("::", ":::")) return(invisible(NULL))
  if (op %in% c("get", "get0", "mget", "exists", "match.fun", "do.call",
                "as.name", "as.symbol", "sym", "syms") && length(parts) >= 2L &&
      !identical(parts[[2L]], quote(expr = ))) {
    candidates <- lookup_names(parts[[2L]], src, locals, ctx$hints, local_hints)
    invisible(lapply(unique(candidates[!is.na(candidates) & nzchar(candidates)]),
                     capture_binding, e = src, mode = "any", ctx = ctx))
  }
  # A literal parsed expression is safe to parse for names, without running it.
  if (op %in% c("parse", "str2lang", "str2expression")) {
    text <- if (op == "parse") parts[["text"]] else if (length(parts) >= 2L) parts[[2L]] else NULL
    if (!is.null(text) && !identical(text, quote(expr = ))) {
      strings <- lookup_names(text, src, locals, local_hints = local_hints)
      if (length(strings) && !anyNA(strings) && sum(nchar(strings)) <= 65536) {
        parsed <- tryCatch(parse(text = strings), error = function(e) NULL)
        invisible(lapply(as.list(parsed), scan_dependencies, src = src, ctx = ctx, locals = locals, local_hints = local_hints))
      }
    }
  }
  # The ordinary head is covered by codetools. Inspect nested call heads,
  # but do not capture non-function bindings just because they share its name.
  # Avoid capturing field names in x$column or namespace-qualified expressions.
  if (op %in% c("$", "@")) parts <- parts[seq_len(min(2L, length(parts)))]
  if (op == "function" && length(parts) >= 3L) {
    locals <- union(locals, union(names(parts[[2L]]), assigned_names(parts[[3L]])))
    if (contains_dynamic_lookup(parts[[3L]]))
      local_hints <- local_name_hints(parts[[3L]], src, locals, ctx$hints)
    parts <- parts[-2L]
  }
  indices <- if (is.call(expr) && is.symbol(head)) seq_along(parts)[-1L] else seq_along(parts)
  # Quoted calls can hide function names from codetools, so explicitly look
  # up the head in function mode (not as a same-named ordinary value).
  if (is.call(expr) && is.symbol(head) && nzchar(op) && !op %in% locals)
    capture_binding(op, src, "function", ctx)
  invisible(lapply(indices, function(i) {
    if (!identical(parts[[i]], quote(expr = ))) {
      scan_dependencies(parts[[i]], src, ctx, locals, local_hints)
    }
  }))
  invisible(NULL)
}

# Preserve the original error text and give concrete recovery suggestions.
# Do not replay a failed task: it may have performed side effects already.
explain_worker_error <- function(e, operation) {
  msg <- conditionMessage(e)
  hint <- if (inherits(e, c("mizu_error_submit_timeout", "mizu_error_slots_exhausted"))) {
    "Collect some outstanding task handles before submitting more jobs."
  } else if (inherits(e, c("mizu_error_worker_died", "mizu_error_task_lost"))) {
    "A worker or its input disappeared. Check available RAM/shared memory and native package crashes. Restart R if the pool is unusable."
  } else if (inherits(e, c("mizu_error_startup", "mizu_error_stopped", "mizu_error_cancelled"))) {
    "Check that mizu and mori work on this platform, that workers can start, and that the pool has not been stopped."
  } else if (grepl("not found|could not find|unbound|not available", msg, ignore.case = TRUE)) {
    paste("A worker may be missing a variable, function, or package.",
          "Pass data as explicit arguments, use pkg::function(), or replace",
          "computed get()/eval() lookups with explicit named lists.",
          "For data-mask expressions, pass the data and formula explicitly.")
  } else if (grepl("external|pointer|connection|serializ", msg, ignore.case = TRUE)) {
    paste("Use ordinary serializable R data; open files or database connections",
          "inside the worker rather than passing live handles.")
  } else "Run the equivalent base call on one representative input to diagnose the original error."
  index <- if (is.list(e) && !is.null(e$index)) paste0(" (element ", e$index, ")") else ""
  structure(list(message = paste0(operation, " failed", index, ": ", msg, "\n", hint,
                                 "\nThe computation was not automatically retried."),
                 call = NULL, parent = e),
            class = c("autopar_worker_error", "error", "condition"))
}

# Inspect small lists of explicit language arguments. They may be evaluated
# later by eval(), model functions or another nonstandard evaluator.
scan_language_inputs <- function(x, src, ctx, depth = 0L) {
  if (is.null(src) || stable_env(src)) return(invisible(NULL))
  if (is.call(x) || is.expression(x) || is.symbol(x)) {
    scan_dependencies(x, src, ctx)
  } else if (is.list(x) && !is.object(x) && length(x) <= 64L && depth < 2L) {
    invisible(lapply(seq_along(x), function(i) {
      if (!identical(x[[i]], quote(expr = )))
        scan_language_inputs(x[[i]], src, ctx, depth + 1L)
    }))
  }
  invisible(NULL)
}

contains_dynamic_lookup <- function(expr) {
  # all.names inspects syntax only, including names within quoted expressions.
  any(all.names(expr, functions = TRUE, unique = TRUE) %in%
        c("get", "get0", "mget", "exists", "match.fun", "do.call",
          "as.name", "as.symbol", "sym", "syms", "parse", "str2lang", "str2expression"))
}
