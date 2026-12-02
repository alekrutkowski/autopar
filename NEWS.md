# autopar 0.2.2

- Fix the panel fixture: each firm now appears in multiple years, allowing
  regressions with year fixed effects. Check the fixture independently and
  fit the sequential reference models before submitting parallel work.
- Clarify that R's indexing primitive always returns visibly. Preserve the
  worker's visibility flag internally and respect it when printing a task.
  Test both invisible NULL and non-NULL results, cached results and printing.
- Bind the four worker expression arguments using the public formal names
  in `do.call.async()`, addressing the `quoted` and `where` code-check note
  without suppressing static analysis.
- Print the complete test failure log from the native build/check helper and
  exclude previous check directories and release archives from native builds.

# autopar 0.2.1

- Use canonical CRAN package links and the current mori repository URL.
- Include a repository-level `check.R` script that resolves declared runtime
  and test dependencies, performs a native `R CMD build`, verifies the build
  metadata, and runs `R CMD check --as-cran` on the resulting archive.
- Explain separate R libraries, missing dependencies and expected incoming
  feasibility notes. Preserve the requested repository and issue-tracker URLs.
- Distribute the source tree for native building, rather than a manually
  assembled release tarball. No changes to the execution engine or tests.

# autopar 0.2.0

- Add explicit Author and Maintainer fields, copyright role, repository URL and BugReports URL.
- Supplement codetools with bounded discovery of dynamic names, quoted expressions and parsed strings.
- Add conservative direct-call preflight checks and contextual submission/worker errors.
- Extend regression tests to statistical models, matrices, mixed records and data.table.
- Explain latency, throughput, overhead and troubleshooting in the README.
- Distribute a USTAR source archive without PAX extended headers.

# autopar 0.1.0

- Introduces `do.call.async()` and `lapply.parallel()`.
- Reuses and grows local mizu worker pools automatically.
- Captures statically discoverable lexical dependencies and stages large
  compatible vectors through mori, avoiding one full data copy per worker.
- Provides memoized asynchronous collection and optional promise integration.
- Includes unit tests, a reproducible benchmark script and GitHub workflows.
