///|
/// Public OAuth client ID shared by Codex CLI, pi, and pim for ChatGPT PKCE login.
pub const DefaultClientId : String = "app_EMoamEEZ73f0CkXaXp7hrann"

///|
/// OpenAI OAuth authorization endpoint.
pub const DefaultAuthorizeUrl : String = "https://auth.openai.com/oauth/authorize"

///|
/// OpenAI OAuth token exchange and refresh endpoint.
pub const DefaultTokenUrl : String = "https://auth.openai.com/oauth/token"

///|
/// Loopback callback URI registered for the local PKCE login listener.
pub const DefaultRedirectUri : String = "http://localhost:1455/auth/callback"

///|
/// Default TCP port for the loopback OAuth callback listener.
pub const DefaultCallbackPort : Int32 = 1455

///|
/// OAuth scopes requested during ChatGPT login.
pub const DefaultScope : String = "openid profile email offline_access"

///|
/// Client originator sent with OAuth, model catalog, and Responses requests.
pub const DefaultOriginator : String = "codex_cli_rs"

///|
/// Default ChatGPT backend Codex Responses endpoint.
pub const DefaultResponsesUrl : String = "https://chatgpt.com/backend-api/codex/responses"

///|
/// Default ChatGPT backend Codex models catalog endpoint.
pub const DefaultModelsUrl : String = "https://chatgpt.com/backend-api/codex/models"

///|
/// Default client version sent to the Codex models catalog and Responses endpoint;
/// satisfies `gpt-6.3-astra`'s minimum client version.
pub const DefaultClientVersion : String = "0.177.0"

///|
/// Provider id of the ChatGPT OAuth entry in pim's `auth.json`.
pub const ProviderId : String = "openai-codex"

///|
/// Environment variable overriding pim's config directory.
pub const ConfigDirEnv : String = "PIM_CONFIG_DIR"

///|
/// Configuration for OpenAI OAuth PKCE login, token refresh, and model catalog requests.
#derive(Debug, Eq)
pub(all) struct Config {
  client_id : String
  authorize_url : String
  token_url : String
  redirect_uri : String
  callback_port : Int32
  scope : String
  originator : String
  models_url : String
  responses_url : String
  client_version : String
}

///|
/// Returns the default Codex-compatible OpenAI OAuth configuration.
pub fn Config::default() -> Config {
  {
    client_id: DefaultClientId,
    authorize_url: DefaultAuthorizeUrl,
    token_url: DefaultTokenUrl,
    redirect_uri: DefaultRedirectUri,
    callback_port: DefaultCallbackPort,
    scope: DefaultScope,
    originator: DefaultOriginator,
    models_url: DefaultModelsUrl,
    responses_url: DefaultResponsesUrl,
    client_version: DefaultClientVersion,
  }
}

///|
/// User-Agent header matching the Codex client identity and version.
pub fn Config::user_agent(self : Config) -> String {
  "\{self.originator}/\{self.client_version}"
}

///|
/// Error raised by OpenAI OAuth authentication, parsing, or credential storage;
/// transient errors mark rate-limit and server failures worth retrying.
#derive(Debug, Eq)
pub(all) suberror OAuthError {
  OAuthError(String)
  OAuthTransientError(String)
}

///|
pub impl Show for OAuthError with fn output(self, logger) {
  match self {
    OAuthError(message) | OAuthTransientError(message) =>
      logger.write_string(message)
  }
}
