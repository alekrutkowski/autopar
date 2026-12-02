# Developer helper: run from the autopar source directory.
# Usage: Rscript --vanilla check.R [--no-manual]
local({
    flags <- commandArgs(trailingOnly = TRUE)
    if (any(!flags %in% "--no-manual")) {
        stop("Usage: Rscript --vanilla check.R [--no-manual]", call. = FALSE)
    }
    if (!file.exists("DESCRIPTION") || !dir.exists("R")) {
        stop("Run this script from the extracted autopar source directory.",
             call. = FALSE)
    }
    desc <- read.dcf("DESCRIPTION")
    stopifnot("Expected the autopar source tree" =
                  identical(unname(desc[1L, "Package"]), "autopar"))
    if (getRversion() < "4.3.0") {
        stop("autopar requires R 4.3 or later.", call. = FALSE)
    }

    # Ensure that noninteractive installation has a writable library.
    if (file.access(.libPaths()[1L], 2L) != 0L) {
        user_lib <- strsplit(Sys.getenv("R_LIBS_USER"), .Platform$path.sep,
                             fixed = TRUE)[[1L]]
        user_lib <- path.expand(user_lib[nzchar(user_lib)])
        if (!length(user_lib)) {
            stop("Set R_LIBS_USER to a writable R package library and retry.",
                 call. = FALSE)
        }
        dir.create(user_lib[1L], recursive = TRUE, showWarnings = FALSE)
        if (file.access(user_lib[1L], 2L) != 0L) {
            stop("Cannot write to the user R library: ", user_lib[1L],
                 call. = FALSE)
        }
        .libPaths(c(user_lib[1L], .libPaths()))
    }
    # Pass the same library paths to child R processes.
    Sys.setenv(R_LIBS = paste(.libPaths(), collapse = .Platform$path.sep))
    repos <- getOption("repos")
    if (is.null(repos) || !"CRAN" %in% names(repos) ||
        is.na(repos[["CRAN"]]) || !nzchar(repos[["CRAN"]]) ||
        identical(repos[["CRAN"]], "@CRAN@")) {
        repos["CRAN"] <- "https://cloud.r-project.org"
        options(repos = repos)
    }
    message("\n1. Install declared runtime and test dependencies")
    if (!requireNamespace("pak", quietly = TRUE)) {
        install.packages("pak", lib = .libPaths()[1L])
    }
    if (!requireNamespace("pak", quietly = TRUE)) {
        stop("Installation of pak failed. Check CRAN access and the R library.",
             call. = FALSE)
    }
    pak::local_install_dev_deps(".", lib = .libPaths(),
                                upgrade = FALSE, ask = FALSE)

    exe <- file.path(R.home("bin"),
                     if (.Platform$OS.type == "windows") "R.exe" else "R")
    run <- function(args) {
        status <- system2(exe, args)
        if (!identical(as.integer(status), 0L)) {
            if (identical(args[seq_len(2L)], c("CMD", "check"))) {
                failure_log <- file.path("autopar.Rcheck", "tests", "testthat.Rout.fail")
                if (file.exists(failure_log)) {
                    message("\nComplete failing test log: ", normalizePath(failure_log))
                    cat(readLines(failure_log, warn = FALSE), sep = "\n")
                }
            }
            stop("R ", paste(args, collapse = " "),
                 " failed (exit status ", status, "). See the output above.",
                 call. = FALSE)
        }
        invisible(NULL)
    }
    archive <- paste0(desc[1L, "Package"], "_", desc[1L, "Version"], ".tar.gz")
    message("\n2. Build the source archive with R CMD build")
    run(c("CMD", "build", "."))
    if (!file.exists(archive)) {
        stop("R CMD build did not produce ", archive, call. = FALSE)
    }
    tmp <- tempfile("autopar-build-metadata-")
    dir.create(tmp)
    tryCatch({
        utils::untar(archive, files = "autopar/DESCRIPTION", exdir = tmp)
        built <- read.dcf(file.path(tmp, "autopar", "DESCRIPTION"))
        stopifnot("Native build timestamp is missing" =
                      "Packaged" %in% colnames(built) &&
                      !is.na(built[1L, "Packaged"]) &&
                      nzchar(built[1L, "Packaged"]),
                  "Unexpected built package version" =
                      built[1L, "Version"] == desc[1L, "Version"])
    }, finally = unlink(tmp, recursive = TRUE))

    message("\n3. Run R CMD check --as-cran on ", archive)
    message("Check log: ", file.path(getwd(), "autopar.Rcheck", "00check.log"))
    run(c("CMD", "check", "--as-cran", unique(flags), shQuote(archive)))
    message("\nCheck command completed. Review the final status and log above.")
})
