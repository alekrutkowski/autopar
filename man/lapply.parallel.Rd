\name{lapply.parallel}
\alias{lapply.parallel}
\title{Apply a function to each element in parallel}
\usage{
lapply.parallel(X, FUN, ...)
}
\arguments{
\item{X}{A vector or list, or an object coercible to a list.}
\item{FUN}{A function or name accepted by \code{base::match.fun()}.}
\item{...}{Additional arguments passed to \code{FUN}; no names are reserved.}
}
\value{A list with the same length and names as the coerced input.}
\description{An ordered local parallel analogue of \code{base::lapply()},
with automatic reuse of a shared-memory worker pool.}
\details{Empty and single-element inputs, a single available CPU and certain
cheap scalar operations use base R. Other eligible maps use the adaptive
work-stealing scheduler in mizu. Additional arguments are evaluated once
before parallel submission. Execution order is unspecified. The optional
\code{autopar.seed} setting enables reproducible per-element RNG streams for
parallel maps. See the README for limits and other settings.}
\seealso{\code{\link{do.call.async}}, \code{\link[base]{lapply}}}
\examples{
\dontrun{
lapply.parallel(1:4, function(i) { Sys.sleep(0.1); i^2 })
}}
