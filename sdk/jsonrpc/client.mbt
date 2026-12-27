///|
/// Adapted for Pi from moonbitlang/openseek (jsonrpc/client.mbt, Apache-2.0).
/// The message transport a `Client` speaks over. It owns framing and delivery,
/// exchanging whole JSON-RPC messages. `recv` yields `None` at end of stream.
/// `send` is called only by the writer task (a single sender). `close` unblocks
/// any in-progress `recv`/`send` and is idempotent.
pub(open) trait Transport {
  /// Send one whole JSON-RPC message to the peer.
  async fn send(Self, Json) -> Unit
  /// Receive the next whole JSON-RPC message, or `None` once the stream ends.
  async fn recv(Self) -> Json?
  /// Close the transport, unblocking any in-progress `recv`/`send` so the
  /// client's reader and writer tasks return. Must be idempotent.
  fn close(Self) -> Unit
}

///|
/// Cap on the outbox so a peer flooding requests (each answered by the reader)
/// cannot grow it without bound while the writer is backpressured. Generous
/// enough that ordinary request/notify traffic never approaches it.
const OutboxCapacity : Int32 = 1024

///|
/// JSON-RPC server error used when an installed peer-request handler cannot
/// accept more work without blocking the reader.
const ServerBusy : Int32 = -32000

///|
/// JSON-RPC standard error used when an installed peer-request handler fails.
/// The handler runs on the reader task, so its error must become a reply rather
/// than escape and close the client with every unrelated request still pending.
const InternalError : Int32 = -32603

///|
/// JSON-RPC standard error for a message the receiver must not dispatch.
const InvalidRequest : Int32 = -32600

///|
priv struct RequestDelivery {
  mut started : Bool
  mut cancelled : Bool
}

///|
priv enum Outgoing {
  Message(Json)
  Request(Json, RequestDelivery)
  Wake
}

///|
/// A JSON-RPC client. Build it with `@jsonrpc.Client`, spawn `run_message_pump` and
/// `run_writer`, then issue `request`/`notify`. Requests may be concurrent;
/// replies are matched by id.
struct Client {
  transport : &Transport
  pending : Map[Int32, @async.Queue[Result[Json, ResponseError]]]
  outbox : @async.Queue[Outgoing]
  cancellations : Map[Int32, Unit]
  reject_batches : Bool
  mut next_id : Int32
  mut closed : Bool
  mut on_notification : (String, Json) -> Unit
  mut on_request : (PeerRequest) -> Bool raise
  mut accepts_requests : Bool
  mut on_close : () -> Unit
}

///|
/// Build a client over `transport`. Pure setup — no I/O and no background task.
/// The caller must spawn `run_message_pump` and `run_writer` before issuing
/// requests (see the module comment). Closing the transport makes in-flight and
/// later requests fail with `Closed`. `reject_batches` rejects JSON-RPC batch
/// arrays with one invalid-request reply; by default they are dispatched
/// element-by-element for legacy peers.
pub fn[T : Transport] Client::Client(
  transport : T,
  reject_batches~ : Bool = false,
) -> Client {
  {
    transport: transport as &Transport,
    pending: Map([]),
    outbox: Queue(kind=Blocking(OutboxCapacity)),
    cancellations: Map([]),
    reject_batches,
    next_id: 1,
    closed: false,
    on_notification: (_, _) => (),
    on_request: _ => false,
    accepts_requests: false,
    on_close: () => (),
  }
}

///|
/// Issue a request and await its result. Concurrency-safe and order-independent:
/// many requests may be outstanding at once, and each reply is routed to its
/// request by id by the reader. Requires running `run_message_pump` and
/// `run_writer`. Raises `ResponseError::Failed` on a JSON-RPC error reply, or
/// `ResponseError::Closed` if the client closes before the reply arrives.
/// With `cancel_on_exit`, abandoning an outstanding request queues an MCP-style
/// cancellation notification. Transports may translate it into stream closure.
pub async fn Client::request(
  self : Client,
  method_~ : String,
  params~ : Json,
  cancel_on_exit~ : Bool = false,
) -> Json {
  guard !self.closed else { raise Closed }
  let id = self.next_id
  self.next_id += 1
  let inbox : @async.Queue[Result[Json, ResponseError]] = Queue(kind=Unbounded)
  self.pending.set(id, inbox)
  defer self.pending.remove(id)
  let mut completed = false
  let delivery : RequestDelivery = { started: false, cancelled: false, }
  defer (if cancel_on_exit && !completed && !self.closed {
    delivery.cancelled = true
    if delivery.started {
      self.cancellations[id] = ()

      (self.outbox.try_put(Wake) catch { _ => false }) |> ignore
    }
  })

  self.outbox.put(Request(build_request(id, method_, params), delivery)) catch {
    _ => ()
  }
  let result = inbox.get()
  completed = true
  result.unwrap_or_error()
}

///|
/// Send a notification (no reply expected). Like `request`, it enqueues on the
/// outbox and so may block if the outbox is full (the writer is backpressured).
pub async fn Client::notify(
  self : Client,
  method_~ : String,
  params~ : Json,
) -> Unit {
  guard !self.closed else { return }
  self.enqueue(build_notification(method_, params))
}

///|
/// Answer a peer-initiated request with a successful result. This uses the
/// regular bounded outbox, so it may wait for writer backpressure but never
/// writes concurrently with another client task.
pub async fn Client::respond(
  self : Client,
  request : PeerRequest,
  result : Json,
) -> Unit {
  guard !self.closed else { return }
  self.enqueue(build_success_reply(request.id, result))
}

///|
/// Answer a peer-initiated request with a JSON-RPC error.
pub async fn Client::respond_error(
  self : Client,
  request : PeerRequest,
  code~ : Int32,
  message~ : String,
  data? : Json,
) -> Unit {
  guard !self.closed else { return }
  self.enqueue(build_error_reply(request.id, code, message, data))
}

///|
/// Enqueue one outgoing request/notification for the writer. Blocks only if the
/// outbox is full (the writer is backpressured); a closed outbox (the client is
/// shutting down) drops the message, since the owning request already fails via
/// its inbox.
async fn Client::enqueue(self : Client, message : Json) -> Unit {
  self.outbox.put(Message(message)) catch {
    _ => ()
  }
}

///|
/// Enqueue a reader-generated reply (a peer-request answer) without ever
/// blocking the reader: if the outbox is full (a flooding peer) or closed, drop
/// it. This keeps routing live and the outbox bounded.
fn Client::try_enqueue(self : Client, message : Json) -> Unit {
  (self.outbox.try_put(Message(message)) catch { _ => false }) |> ignore
}

///|
/// The writer task: the sole caller of `transport.send`, draining the outbox
/// until the client closes. A failed send closes the client (so a request never
/// waits on a reply to a message that could not be sent). Spawn exactly one.
pub async fn Client::run_writer(self : Client) -> Unit {
  defer self.close()
  while !self.closed {
    let cancelled = self.cancellations.keys().to_array()
    for id in cancelled {
      self.cancellations.remove(id)
      self.transport.send(
        build_notification("notifications/cancelled", { "requestId": Json(id) }),
      ) catch {
        _ => return
      }
    }

    if !self.cancellations.is_empty() {
      continue
    }
    let outgoing = self.outbox.get() catch { _ => break }
    let message = match outgoing {
      Wake => continue
      Message(message) => message
      Request(message, delivery) => {
        if delivery.cancelled {
          continue
        }
        delivery.started = true
        message
      }
    }
    self.transport.send(message) catch {
      _ => break
    }
  }
}

///|
/// The reader task: owns `transport.recv` and routes each inbound message until
/// the stream ends or the client closes. Spawn exactly one, on a task that
/// outlives the requests. Closes the client on every exit — end of stream, a
/// transport error, or cancellation — so `is_closed` is always truthful and no
/// request is left hanging.
pub async fn Client::run_message_pump(self : Client) -> Unit {
  while !self.closed {
    let ended = {
      errdefer self.close()
      self.route_next()
    }
    if ended {
      break
    }
  }
  self.close()
}

///|
/// Read and route one inbound message. Returns `true` once the transport has
/// ended. Cancellation propagates.
async fn Client::route_next(self : Client) -> Bool {
  let message = self.transport.recv() catch { _ => return true }
  guard message is Some(message) else { return true }

  match message {
    Array(items) =>
      if self.reject_batches {
        self.try_enqueue(
          build_error_reply(
            Json::null(),
            InvalidRequest,
            "Invalid request",
            None,
          ),
        )
      } else {
        for item in items {
          self.dispatch(item)
        }
      }
    _ => self.dispatch(message)
  }
  false
}

///|
/// Act on one classified message: deliver a reply to its request, answer a peer
/// request (via the outbox, never inline on the read path), or run the
/// notification handler.
async fn Client::dispatch(self : Client, message : Json) -> Unit {
  match classify_incoming(message) {
    Reply(reply_id, outcome) =>
      if self.pending.get(reply_id) is Some(target) {
        target.put(outcome)
      }
    PeerRequest(request) => {
      let reply = if request.id is Null {
        Some(
          build_error_reply(request.id, InvalidRequest, "Invalid request", None),
        )
      } else if request.method_ == "ping" {
        Some(build_success_reply(request.id, Json::empty_object()))
      } else if !self.accepts_requests {
        Some(
          build_error_reply(
            request.id,
            MethodNotFound,
            "Method not found",
            None,
          ),
        )
      } else {
        try (self.on_request)(request) catch {
          _ =>
            Some(
              build_error_reply(
                request.id,
                InternalError,
                "Internal error",
                None,
              ),
            )
        } noraise {
          true => None
          false =>
            Some(build_error_reply(request.id, ServerBusy, "Server busy", None))
        }
      }

      if reply is Some(reply) {
        self.try_enqueue(reply)
      }
    }
    Notification(method_, params) => (self.on_notification)(method_, params)
    Unknown => ()
  }
}

///|
/// Mark the client closed, close the transport (unblocking a parked reader/
/// writer) and the outbox, and fail every outstanding request with `Closed`.
/// Idempotent and synchronous (transport and queue `close` never suspend), so
/// it is safe to run during cancellation unwind.
pub fn Client::close(self : Client) -> Unit {
  if self.closed {
    return
  }
  self.closed = true
  self.transport.close()
  self.outbox.close()
  self.cancellations.clear()
  for _, inbox in self.pending {
    inbox.close(error=Closed)
  }
  (self.on_close)()
}
