\name{do.call.async}
\alias{do.call.async}
\title{Execute a function call asynchronously}
\usage{
do.call.async(what, args, quote = FALSE, envir = parent.frame())
}
\arguments{
\item{what}{A function or a nonempty character string naming a function.}
\item{args}{A list of arguments, optionally named.}
\item{quote}{Logical scalar; quote arguments as in \code{base::do.call()}.}
\item{envir}{Environment in which to resolve the function name and argument
expressions. Statically discoverable lexical bindings are snapshotted.}
}
\value{An \code{autopar_task} handle. Use \code{task[]} to obtain the ordinary
R value. Printing the handle collects it and respects the worker's visibility
flag. As with ordinary indexing, \code{task[]} returns a visible value even
if the worker returned it invisibly. Collection is memoized.
With the optional promises package, \code{promises::as.promise(task)} collects
through the event loop.}
\description{Submit a base-style call to an automatically managed local worker.
The computation runs independently of the caller after submission.}
\details{The first submission may start a worker and stage arguments in shared
memory. Changes in a worker do not mutate the caller's R environment.
Ordinary free variables and many common dynamic lookups are captured. Session-dependent
code, dynamic lookup and some nonstandard evaluation are not portable.
The README describes dependency heuristics, pre-submission diagnostics,
worker error messages, limitations and optional settings.}
\seealso{\code{\link{lapply.parallel}}, \code{\link[base]{do.call}}}
\examples{
\dontrun{
task <- do.call.async(sum, list(1:100))
task[]
}}
