can_parallel <- function() {
  skip_if(parallelly::availableCores() < 2L, "Requires two available CPU cores")
}
