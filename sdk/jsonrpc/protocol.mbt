///|
/// Adapted for Pi from moonbitlang/openseek (jsonrpc/protocol.mbt, Apache-2.0).
/// Why a request did not yield a result: the peer answered with a JSON-RPC error
/// object, or the transport ended before any reply arrived.
pub suberror ResponseError {
  /// The peer answered with a JSON-RPC error object, carrying its `code` and
  /// `message`. `data` retains the optional protocol-defined diagnostic value
  /// instead of discarding the only structured context supplied by the peer.
  Failed(code~ : Int32, message~ : String, data~ : Json?)
  /// The transport ended before a reply to the request arrived.
  Closed
}

///|
pub impl Show for ResponseError with fn output(self, logger) {
  match self {
    Failed(code~, message~, data~) => {
      logger.write_string("JSON-RPC error \{code}: \{message}")
      if data is Some(data) {
        logger.write_string("; data=" + data.stringify())
      }
    }
    Closed => logger.write_string("transport closed before a reply")
  }
}

///|
/// Build a request envelope with a numeric id. Numeric ids let the client
/// correlate replies by `Int` rather than carrying arbitrary id shapes.
fn build_request(id : Int32, method_ : String, params : Json) -> Json {
  {
    "jsonrpc": "2.0",
    "id": Json(id.to_double()),
    "method": method_,
    "params": params,
  }
}

///|
/// Build a notification envelope — a request with no id, which the peer never
/// answers.
fn build_notification(method_ : String, params : Json) -> Json {
  { "jsonrpc": "2.0", "method": method_, "params": params }
}

///|
/// Build a success reply echoing a peer request's id (used to answer `ping`).
fn build_success_reply(id : Json, result : Json) -> Json {
  { "jsonrpc": "2.0", "id": id, "result": result }
}

///|
/// The JSON-RPC reserved code for an unimplemented method.
const MethodNotFound : Int32 = -32601

///|
/// Build an error reply echoing a peer request's id.
fn build_error_reply(
  id : Json,
  code : Int32,
  message : String,
  data : Json?,
) -> Json {
  let error : Map[String, Json] = {
    "code": Json(code.to_double()),
    "message": message,
  }
  match data {
    Some(value) => error["data"] = value
    None => ()
  }
  { "jsonrpc": "2.0", "id": id, "error": Json::object(error) }
}

///|
/// One request initiated by the peer. Callers may read the id for correlation,
/// but the opaque type keeps construction inside this package; answers still
/// go through `Client::respond` or `Client::respond_error`, preserving the
/// single-writer transport rule.
struct PeerRequest {
  id : Json
  method_ : String
  params : Json
}

///|
/// What an inbound message is, so the client can route it: a reply to one of our
/// requests (carrying the outcome to deliver), a request *from* the peer we must
/// answer, or a notification we hand to the notification handler.
priv enum Incoming {
  Reply(Int32, Result[Json, ResponseError])
  PeerRequest(PeerRequest)
  Notification(String, Json)
  Unknown
}

///|
/// Classify an inbound message. A `method` field marks a request (with id) or a
/// notification (without); otherwise an `id` marks a reply.
fn classify_incoming(message : Json) -> Incoming {
  if message is { "method": String(method_), .. } {
    match message {
      { "id": id, "params": params, .. } =>
        PeerRequest({ id, method_, params, })
      { "id": id, .. } => PeerRequest({ id, method_, params: null, })
      { "params": params, .. } => Notification(method_, params)
      _ => Notification(method_, null)
    }
  } else {
    match message {
      { "id": Number(id, ..), .. } =>
        if int_reply_id(id) is Some(reply_id) {
          let outcome : Result[Json, ResponseError] = Ok(parse_outcome(message)) catch {
            error => Err(error)
          }
          Reply(reply_id, outcome)
        } else {
          Unknown
        }
      _ => Unknown
    }
  }
}

///|
/// A numeric reply id as an `Int`, but only when it round-trips exactly (no
/// fractional part, in `Int` range). Otherwise `None`.
fn int_reply_id(id : Double) -> Int32? {
  let as_int = id.to_int()
  if as_int.to_double() == id {
    Some(as_int)
  } else {
    None
  }
}

///|
/// Read the outcome of a reply. A present, non-null `error` wins (so a failure
/// is never masked as success even when a peer sends both), but an explicit
/// `error: null` alongside a result — which many hand-rolled servers emit — is
/// not a failure; a reply with neither is a successful empty result.
///
/// Raises the peer's `ResponseError` for a real error object; the caller that
/// routes the message decides to carry it as reply data.
fn parse_outcome(message : Json) -> Json raise ResponseError {
  match message {
    { "error": error, .. } if !(error is Null) => raise parse_error(error)
    { "result": value, .. } => value
    _ => null
  }
}

///|
/// Pull `code`/`message` out of a JSON-RPC error object, defaulting each when
/// the peer omits it.
fn parse_error(error : Json) -> ResponseError {
  let code = match error {
    { "code": Number(code, ..), .. } => code.to_int()
    _ => 0
  }
  let message = match error {
    { "message": String(message), .. } => message
    _ => ""
  }
  let data = match error {
    { "data": data, .. } => Some(data)
    _ => None
  }
  Failed(code~, message~, data~)
}
