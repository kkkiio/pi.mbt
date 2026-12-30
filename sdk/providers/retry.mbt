///|
/// Marker raised by provider streams for failures a provider retry loop may
/// absorb; carries the already-formatted public failure message.
#derive(Debug, Eq)
pub(all) suberror RetryableApiError {
  RetryableApiError(String)
}
