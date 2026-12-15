///|
pub(all) struct OpenCodeProvider {
  api_key : String
  session_id : String
  go : Bool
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
    endpoint: if self.go {
      "https://opencode.ai/inference/go/openai/v1/chat/completions"
    } else {
      "https://opencode.ai/inference/openai/v1/chat/completions"
    },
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
