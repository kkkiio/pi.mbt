///|
/// Adapted for Pi from moonbitlang/openseek (mcp/streamhttp/connect.mbt, Apache-2.0).
/// The default handshake deadline, matching the stdio transport's.
const DefaultHandshakeTimeoutMs : Int32 = 30000

///|
/// A live Streamable HTTP MCP connection: the initialized client. Its
/// reader/writer tasks run on the task group passed to `connect`; the
/// connection is torn down when that group ends, or eagerly via `shutdown`.
struct HttpConnection {
  client : @mcp.McpClient
  init : @mcp.InitializeResult
}

///|
/// The initialized MCP client to issue `list_tools` / `call_tool` against.
pub fn HttpConnection::client(self : HttpConnection) -> @mcp.McpClient {
  self.client
}

///|
/// What discovery or legacy initialization reported.
pub fn HttpConnection::init(self : HttpConnection) -> @mcp.InitializeResult {
  self.init
}

///|
/// Tear the connection down eagerly: close the client and its transport
/// (cancelling any in-flight exchange); the reader/writer tasks end on their
/// own once their queues close. Idempotent.
pub fn HttpConnection::shutdown(self : HttpConnection) -> Unit {
  self.client.close()
}

///|
/// Wire a Streamable HTTP transport for the MCP endpoint at `url` to a JSON-RPC
/// client (reader and writer tasks on `group`), prefer stateless discovery and
/// fall back only when the endpoint identifies itself as legacy, under
/// `handshake_timeout_ms`, and return the initialized connection. Raises when
/// the endpoint is unreachable, answers with an error, or the handshake fails
/// or times out (`@async.TimeoutError`), closing the transport in every failure
/// case. `headers` (e.g. `Authorization`) go on every request.
pub async fn connect(
  group : @async.TaskGroup,
  url~ : String,
  requester~ : Requester = default_request,
  headers~ : Map[String, String] = Map([]),
  client_name~ : String,
  client_version~ : String,
  handshake_timeout_ms~ : Int32 = DefaultHandshakeTimeoutMs,
) -> HttpConnection {
  let transport = HttpTransport::HttpTransport(
    url,
    spawn=exchange => group.spawn(exchange, no_wait=true, allow_failure=true),
    requester~,
    extra_headers=headers,
  )
  let client = @jsonrpc.Client(transport)
  group.spawn_bg(
    () => client.run_message_pump(),
    no_wait=true,
    allow_failure=true,
  )
  group.spawn_bg(() => client.run_writer(), no_wait=true, allow_failure=true)
  let mcp_client = @mcp.McpClient(client, list_before_call=true)
  errdefer mcp_client.close()
  let init = @async.with_timeout(handshake_timeout_ms, () => {
    mcp_client.discover(client_name~, client_version~) catch {
      @jsonrpc.Failed(..) as error => {
        if !transport.legacy_probe {
          raise error
        }
        mcp_client.initialize(client_name~, client_version~)
      }
      @mcp.LegacyOnly(_) => mcp_client.initialize(client_name~, client_version~)
      error => raise error
    }
  })
  { client: mcp_client, init, }
}

///|
/// Opens a request for the given method, endpoint and fresh per-request headers.
/// The caller owns the returned connection, writes the body and reads the response.
/// Check the destination before adding credentials. Raise on setup failure.
pub type Requester = async (
  @core_http.RequestMethod,
  String,
  @core_http.Headers,
) -> @core_http.ClientConnection

///|
async fn default_request(
  method_ : @core_http.RequestMethod,
  url : String,
  headers : @core_http.Headers,
) -> @core_http.ClientConnection {
  @core_http.request_stream(method_, url, headers~)
}
