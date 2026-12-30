///|
/// OpenAI Codex (ChatGPT subscription) provider using OAuth credentials from
/// pim's `auth.json` and the ChatGPT Codex Responses backend.
pub(all) struct OpenAICodexProvider {
  store_path : String
  config : @openai_oauth.Config
}

///|
/// Creates an OpenAI Codex provider.
/// - `store_path`: `auth.json` path holding the `openai-codex` OAuth entry;
///   defaults to pim's configured `auth.json`.
/// - `config`: OAuth endpoint, model catalog, and Responses URL settings.
pub fn OpenAICodexProvider::OpenAICodexProvider(
  store_path? : String,
  config~ : @openai_oauth.Config = @openai_oauth.Config::default(),
) -> OpenAICodexProvider {
  let store_path = match store_path {
    Some(path) if !path.is_blank() => path.trim().to_owned()
    _ => @openai_oauth.default_store_path()
  }
  { store_path, config, }
}

///|
/// Creates an `LLM` for one Codex model; supported reasoning efforts are
/// `low`, `medium`, `high`, `xhigh`, and `max`.
pub impl @providers.LLMProvider for OpenAICodexProvider with fn new_llm(
  self,
  model_id,
  thinking~ = "high",
) {
  guard !model_id.is_blank() else {
    fail("OpenAI Codex model id must not be blank")
  }
  guard thinking is ("low" | "medium" | "high" | "xhigh" | "max") else {
    fail("Unsupported OpenAI Codex reasoning effort: \{thinking}")
  }
  OpenAICodexLLM::{
    store_path: self.store_path,
    config: self.config,
    model_id,
    thinking,
  }
}

///|
pub extend OpenAICodexProvider with @providers.LLMProvider::{new_llm}

///|
struct OpenAICodexLLM {
  store_path : String
  config : @openai_oauth.Config
  model_id : String
  thinking : String
}

///|
priv suberror CodexRetryableError {
  CodexRetryableError(String)
}

///|
priv suberror CodexUnauthorizedError {
  CodexUnauthorizedError(String)
}

///|
const RETRY_ATTEMPTS : Int32 = 3

///|
const RETRY_BACKOFF_MS : Int32 = 500

///|
const MAX_BACKOFF_MS : Int32 = 60_000

///|
fn retryable_status(code : Int32) -> Bool {
  code == 429 || (code >= 500 && code < 600)
}

///|
fn resolve_codex_reasoning_effort(
  store_path : String,
  model_id : String,
  thinking : String,
) -> String {
  let models = @openai_oauth.load_cached_models(path=store_path) catch {
    _ => []
  }
  match @openai_oauth.find_model(models, model_id) {
    Some(model) => {
      let levels = model.supported_reasoning_levels
      if levels.is_empty() || levels.contains(thinking) {
        thinking
      } else if model.default_reasoning_level is Some(default) &&
        levels.contains(default) {
        default
      } else {
        levels[0]
      }
    }
    None => thinking
  }
}

///|
fn codex_request_headers(config : @openai_oauth.Config) -> Map[String, String] {
  {
    "Content-Type": "application/json",
    "OpenAI-Beta": "responses=experimental",
    "originator": config.originator,
    "User-Agent": config.user_agent(),
    "version": config.client_version,
    "Accept": "text/event-stream",
    "Accept-Encoding": "identity",
  }
}

///|
async fn codex_post_attempt(
  url : String,
  config : @openai_oauth.Config,
  body : Json,
  creds : @openai_oauth.Credentials,
  model_id : String,
  custom_tool_input_properties : Map[String, String],
  sink : async (@agent_loop.GenerationEvent) -> Unit,
) -> @agent_loop.GenerationMessage {
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  for key, value in codex_request_headers(config) {
    headers[@http.CaseInsensitiveString(key)] = value
  }
  headers["Authorization"] = "Bearer \{creds.access_token}"
  headers["chatgpt-account-id"] = creds.account_id
  let client = @http.post_stream(url, headers~)
  defer client.close()
  client.text.write(body.stringify())
  let resp = client.end_request()
  guard resp.code >= 200 && resp.code < 300 else {
    let detail = client.text.read_all() catch { _ => "" }
    if resp.code == 401 {
      raise CodexUnauthorizedError(detail)
    }
    let message = "OpenAI Codex API error \{resp.code}: \{detail}"
    if retryable_status(resp.code) {
      raise CodexRetryableError(message)
    }
    fail(message)
  }
  @providers.read_responses_sse_stream(
    client,
    sink~,
    api="openai-responses",
    provider="openai-codex",
    model=model_id,
    custom_tool_input_properties~,
  )
}

///|
/// Encodes the OpenAI Codex request body: a leading `developer` system item
/// (GPT-6.2+ cache alignment), optional hosted `web_search`, local function or
/// grammar tools, and reasoning replay fields.
fn encode_codex_request(
  self : OpenAICodexLLM,
  context : @agent_loop.Context,
) -> (Json, Map[String, String]) raise {
  guard !context.hosted_tools.contains(WebFetch) else {
    fail(
      "Hosted web fetch is unsupported for OpenAI Codex model \{self.model_id}",
    )
  }
  let custom_tool_input_properties : Map[String, String] = Map([])
  let tools : Array[Json] = []
  if context.hosted_tools.contains(WebSearch) {
    tools.push({
      "type": "web_search",
      "external_web_access": true,
      "search_content_types": ["text", "image"],
    })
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
  let input : Array[Json] = []
  if !context.system_prompt.is_empty() {
    input.push({ "role": "developer", "content": context.system_prompt })
  }
  for
    item in @providers.encode_responses_input(
      context,
      supports_images=true,
      provider="openai-codex",
    ) {
    input.push(item)
  }
  let effort = resolve_codex_reasoning_effort(
    self.store_path,
    self.model_id,
    self.thinking,
  )
  let fields : Map[String, Json] = {
    "model": self.model_id,
    "store": false,
    "stream": true,
    "input": input,
    "tool_choice": "auto",
    "parallel_tool_calls": true,
    "text": { "verbosity": "low" },
    "include": ["reasoning.encrypted_content"],
    "reasoning": { "effort": effort, "summary": "auto" },
  }
  if !tools.is_empty() {
    fields["tools"] = Json::array(tools)
  }
  (Json::object(fields), custom_tool_input_properties)
}

///|
pub impl @agent_loop.LLM for OpenAICodexLLM with fn generate(
  self : OpenAICodexLLM,
  context : @agent_loop.Context,
  sink~ : async (@agent_loop.GenerationEvent) -> Unit,
) -> @agent_loop.GenerationMessage {
  let (body, custom_tool_input_properties) = encode_codex_request(self, context)
  let url = self.config.responses_url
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
    fatal_error=error => {
      produced ||
      error is Failure::Failure(_) ||
      error is CodexUnauthorizedError(_) ||
      error is @openai_oauth.OAuthError(_)
    },
    () => {
      let creds = @openai_oauth.resolve_valid_credentials(
        path=self.store_path,
        config=self.config,
      )
      codex_post_attempt(
        url,
        self.config,
        body,
        creds,
        self.model_id,
        custom_tool_input_properties,
        attempt_sink,
      ) catch {
        CodexUnauthorizedError(_) => {
          let refreshed = @openai_oauth.resolve_valid_credentials(
            path=self.store_path,
            config=self.config,
            force_refresh=true,
            failed_access_token=creds.access_token,
          )
          codex_post_attempt(
            url,
            self.config,
            body,
            refreshed,
            self.model_id,
            custom_tool_input_properties,
            attempt_sink,
          ) catch {
            CodexUnauthorizedError(detail) =>
              fail("OpenAI Codex API error 401: \{detail}")
            err => raise err
          }
        }
        err => raise err
      }
    },
  ) catch {
    CodexRetryableError(message) => fail(message)
    err => raise err
  }
}

///|
/// Reports the cached model catalog's context window; unknown models stay empty
/// instead of borrowing a default.
pub impl @agent_loop.LLM for OpenAICodexLLM with fn model_info(
  self : OpenAICodexLLM,
) -> @agent_loop.ModelInfo {
  let models = @openai_oauth.load_cached_models(path=self.store_path) catch {
    _ => []
  }
  match @openai_oauth.find_model(models, self.model_id) {
    Some(info) =>
      match info.context_window {
        Some(window) => @agent_loop.ModelInfo::ModelInfo(context_window=window)
        None => @agent_loop.ModelInfo::ModelInfo()
      }
    None => @agent_loop.ModelInfo::ModelInfo()
  }
}
