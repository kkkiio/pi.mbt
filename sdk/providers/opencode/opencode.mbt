///|
pub(all) struct OpenCodeProvider {
  api_key : String
  session_id : String
  go : Bool
}

///|
fn env_base_url(name : String, fallback : String) -> String {
  match @env.get_env_var(name) {
    Some(url) if !url.trim().is_empty() =>
      url.trim().trim_end(chars="/").to_owned()
    _ => fallback
  }
}

///|
fn opencode_endpoint(go : Bool) -> String {
  if go {
    env_base_url(
      "OPENCODE_GO_BASE_URL", "https://opencode.ai/inference/go/openai/v1",
    ) +
    "/chat/completions"
  } else {
    env_base_url("OPENCODE_BASE_URL", "https://opencode.ai/inference/openai/v1") +
    "/chat/completions"
  }
}

///|
pub impl @providers.LLMProvider for OpenCodeProvider with fn new_llm(
  self,
  model,
  thinking~ = "high",
) {
  guard model == "glm-5.3" && thinking is ("low" | "high" | "max") else {
    fail("Unsupported OpenCode model or reasoning effort")
  }
  guard !self.api_key.is_empty() && !self.session_id.is_empty() else {
    fail("Missing OpenCode credentials or session")
  }
  @openai_completions.Chat::{
    endpoint: opencode_endpoint(self.go),
    provider: if self.go {
      "opencode-go"
    } else {
      "opencode"
    },
    model,
    headers: {
      "Authorization": "Bearer " + self.api_key,
      "x-opencode-session": self.session_id,
    },
    reasoning_effort: Some(thinking),
  }
}

///|
pub extend OpenCodeProvider with @providers.LLMProvider::{new_llm}
