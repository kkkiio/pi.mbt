///|
/// https://api-docs.deepseek.com/guides/responses_api/
const BASE_URL = "https://api.deepseek.com"

///|
fn deepseek_base_url() -> String {
  match @env.get_env_var("DEEPSEEK_BASE_URL") {
    Some(url) if !url.trim().is_empty() =>
      url.trim().trim_end(chars="/").to_owned()
    _ => BASE_URL
  }
}

///|
/// Total attempts for the provider-level retry window (connection through the
/// first SSE event): 1 initial attempt + 2 retries.
const RETRY_ATTEMPTS : Int32 = 3

///|
/// Base exponential-backoff delay in milliseconds (doubling per retry, capped
/// at `MAX_BACKOFF_MS`).
const RETRY_BACKOFF_MS : Int32 = 500

///|
/// Ceiling on a single backoff sleep, so a generous budget cannot accumulate
/// minutes-long sleeps between attempts.
const MAX_BACKOFF_MS : Int32 = 60_000

///|
/// A response status worth retrying: rate limiting or a server-side failure.
/// Other 4xx are caller errors (bad key, malformed request) that a retry
/// cannot fix.
fn retryable_status(code : Int32) -> Bool {
  code == 429 || (code >= 500 && code < 600)
}

///|
///
/// The key is injected by the caller instead of being read from the
/// environment here, so credential resolution lives in `cmd/pim` (and, later,
/// wherever `auth.json` is read). Temporary shape: once the stream-facing auth
/// seam exists this field likely moves to per-request options.
struct DeepSeekProvider {
  api_key : String
  base_url : String
}

///|
/// Creates a DeepSeek provider.
/// - `api_key`: bearer token for the provider.
/// - `base_url`: optional endpoint override; when absent the constructor
///   resolves `DEEPSEEK_BASE_URL` and then the public DeepSeek API.
pub fn DeepSeekProvider::DeepSeekProvider(
  api_key~ : String,
  base_url? : String,
) -> DeepSeekProvider {
  let base_url = match base_url {
    Some(url) if !url.trim().is_empty() =>
      url.trim().trim_end(chars="/").to_owned()
    _ => deepseek_base_url()
  }
  { api_key, base_url, }
}

///|
pub impl @providers.LLMProvider for DeepSeekProvider with fn new_llm(
  self,
  model_id,
  thinking~ : String = "high",
) {
  DeepSeekResponsesAPILLM(
    self.api_key,
    model_id~,
    thinking~,
    supports_images=match model_id {
      "deepseek-v4-flash" | "deepseek-flash" => true
      _ => false
    },
    base_url=self.base_url,
  )
}

///|
pub extend DeepSeekProvider with @providers.LLMProvider::{new_llm}

///|
struct DeepSeekResponsesAPILLM {
  api_key : String
  model_id : String
  /// DeepSeek thinking effort: low / high / max.
  thinking : String
  /// Whether the model accepts image input; for text-input models the
  /// transcript's image blocks are downgraded to placeholder text before
  /// encoding (see `transform_messages`).
  supports_images : Bool
  base_url : String
}

///|
/// Creates a DeepSeek Responses LLM with an explicit endpoint.
/// - `base_url`: endpoint base URL; the LLM never reads environment variables.
///   Use `DeepSeekProvider` when `DEEPSEEK_BASE_URL` resolution is wanted.
pub fn DeepSeekResponsesAPILLM::DeepSeekResponsesAPILLM(
  api_key : String,
  model_id~ : String = "deepseek-v4-flash",
  thinking~ : String = "high",
  supports_images~ : Bool = false,
  base_url~ : String,
) -> DeepSeekResponsesAPILLM {
  let base_url = base_url.trim().trim_end(chars="/").to_owned()
  { api_key, model_id, thinking, supports_images, base_url, }
}

///|
pub extend DeepSeekResponsesAPILLM with @agent_loop.LLM::{generate, model_info}

///|
/// Reports the 1M context window shared by the DeepSeek V4 family; unknown
/// model ids stay empty rather than borrowing a default.
pub impl @agent_loop.LLM for DeepSeekResponsesAPILLM with fn model_info(
  self : DeepSeekResponsesAPILLM,
) -> @agent_loop.ModelInfo {
  match self.model_id {
    "deepseek-flash" | "deepseek-v4-flash" | "deepseek-v4-pro" =>
      @agent_loop.ModelInfo::ModelInfo(context_window=1_000_000)
    _ => @agent_loop.ModelInfo::ModelInfo()
  }
}

///|
pub impl @agent_loop.LLM for DeepSeekResponsesAPILLM with fn generate(
  self : DeepSeekResponsesAPILLM,
  context : @agent_loop.Context,
  sink~ : async (@agent_loop.GenerationEvent) -> Unit,
) -> @agent_loop.GenerationMessage {
  let input = @providers.encode_responses_input(
    context,
    supports_images=self.supports_images,
    provider="deepseek",
  )
  let custom_tool_input_properties = Map([])
  let hosted_search = context.hosted_tools.contains(WebSearch)
  let hosted_fetch = context.hosted_tools.contains(WebFetch)
  let flash = match self.model_id {
    "deepseek-flash" | "deepseek-v4-flash" => true
    _ => false
  }
  let tools : Array[Json] = []
  if hosted_search {
    if flash {
      tools.push({ "type": "deepseek_web_search" })
    } else if self.model_id == "deepseek-v4-pro" {
      tools.push({ "type": "web_search" })
    } else {
      fail(
        "Hosted web search is unsupported for DeepSeek model \{self.model_id}",
      )
    }
  }
  if hosted_fetch {
    if !flash {
      fail(
        "Hosted web fetch is unsupported for DeepSeek model \{self.model_id}",
      )
    }
    tools.push({ "type": "deepseek_read_url" })
  }
  for tool in context.tools {
    match tool.constrained_sampling {
      JsonSchema(strict~) =>
        tools.push({
          "type": "function",
          "name": tool.name,
          "description": tool.description,
          "parameters": tool.parameters,
          "strict": strict,
        })
      Grammar(format~, definition=grammar_definition, input_property~) => {
        custom_tool_input_properties[tool.name] = input_property
        tools.push({
          "type": "custom",
          "name": tool.name,
          "description": tool.description,
          "format": {
            "type": "grammar",
            "syntax": match format {
              Lark => "lark"
              Regex => "regex"
            },
            "definition": grammar_definition,
          },
        })
      }
    }
  }
  if flash &&
    (hosted_search || hosted_fetch) &&
    !custom_tool_input_properties.is_empty() {
    fail(
      "DeepSeek Flash hosted web tools cannot be combined with custom grammar tools",
    )
  }
  let fields : Map[String, Json] = {
    "model": self.model_id,
    "instructions": context.system_prompt,
    "stream": true,
    "reasoning": { "effort": self.thinking },
    "tools": tools,
    "input": input,
  }
  if !(hosted_search || hosted_fetch) {
    fields["tool_choice"] = "auto"
  }
  let body = Json::object(fields)
  @async.pause()
  let mut produced = false
  let attempt_sink = (event : @agent_loop.GenerationEvent) => {
    produced = true
    sink(event)
  }
  @async.retry(
    @async.ExponentialDelay(
      initial=RETRY_BACKOFF_MS,
      factor=2.0,
      maximum=MAX_BACKOFF_MS,
    ),
    max_retry=RETRY_ATTEMPTS - 1,
    // Transport-shaped errors and `RetryableApiError` are retried within
    // the budget; anything else is a final verdict that must not be
    // replayed: plain failures (4xx, malformed payloads, truncated
    // streams) or an attempt that already produced output. Cancellation is
    // a control-flow signal rather than an error, so `retry` propagates it
    // on its own and it never reaches this predicate.
    fatal_error=error => produced || error is Failure::Failure(_),
    () => {
      // Each attempt is a fresh request and a fresh SSE stream.
      let client = @http.post_stream("\{self.base_url}/v1/responses", headers={
        "Content-Type": "application/json",
        "Authorization": "Bearer \{self.api_key}",
        "Accept-Encoding": "identity", // disable gzip for streaming
      })
      defer client.close()
      client.text.write(body.stringify())
      let resp = client.end_request()
      guard resp.code >= 200 && resp.code < 300 else {
        let detail = client.text.read_all() catch { _ => "" }
        let message = "DeepSeek API error \{resp.code}: \{detail}"
        if retryable_status(resp.code) {
          raise @providers.RetryableApiError(message)
        }
        fail(message)
      }
      @providers.read_responses_sse_stream(
        client,
        sink=attempt_sink,
        api="openai-responses",
        provider="deepseek",
        model=self.model_id,
        custom_tool_input_properties~,
      )
    },
  ) catch {
    // Budget exhausted (or bailed): surface the same message a non-retrying
    // call would have produced, via plain failure so the marker never escapes.
    @providers.RetryableApiError(message) => fail(message)
    error => raise error
  }
}
