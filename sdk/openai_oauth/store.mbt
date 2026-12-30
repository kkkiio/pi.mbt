///|
/// Refresh tokens when less than five minutes remain, matching pi.
const RefreshMarginMs : Int64 = 300_000L

///|
/// Resolves pim's config directory: `PIM_CONFIG_DIR` when set and non-blank,
/// otherwise `~/.pim`.
fn config_dir() -> String {
  match @env.get_env_var(ConfigDirEnv) {
    Some(dir) if !dir.is_blank() => dir.trim().to_owned()
    _ => "\{@xfs.home_dir()}/.pim"
  }
}

///|
/// Returns the path of pim's `auth.json` (`PIM_CONFIG_DIR/auth.json`, default
/// `~/.pim/auth.json`), where the `openai-codex` OAuth entry is stored.
pub fn default_store_path() -> String {
  "\{config_dir()}/auth.json"
}

///|
fn not_an_oauth_credential_message(path : String) -> String {
  "\{path}: \"\{ProviderId}\" is not an oauth credential (expected {\"type\": \"oauth\", \"access\": \"...\", \"refresh\": \"...\", \"expires\": ..., \"accountId\": \"...\"})"
}

///|
fn encode_credentials(creds : Credentials) -> Json {
  Json::object({
    "type": Json("oauth"),
    "access": Json(creds.access_token),
    "refresh": Json(creds.refresh_token),
    "expires": Json(creds.expires_at_ms.to_double()),
    "accountId": Json(creds.account_id),
  })
}

///|
fn decode_credentials(
  json : Json,
  path : String,
) -> Credentials raise OAuthError {
  guard json
    is {
      "type": String("oauth"),
      "access": String(access),
      "refresh": String(refresh),
      "expires": Number(expires, ..),
      "accountId": String(account_id),
      ..
    } &&
    !access.is_blank() &&
    !refresh.is_blank() &&
    !account_id.is_blank() else {
    raise OAuthError(not_an_oauth_credential_message(path))
  }
  let claims : JwtClaims? = Some(parse_jwt_claims(access)) catch { _ => None }
  let email = match claims {
    Some(c) => c.email
    None => None
  }
  let plan_type = match claims {
    Some(c) => c.plan_type
    None => None
  }
  {
    access_token: access,
    refresh_token: refresh,
    expires_at_ms: expires.to_int64(),
    account_id,
    email,
    plan_type,
  }
}

///|
/// Reads `auth.json` as a provider-id keyed object; a missing file is empty.
/// - `path`: auth.json path.
/// - Raises `OAuthError` on unreadable, non-JSON, or non-object content.
fn read_auth_object(path : String) -> Map[String, Json] raise OAuthError {
  guard @xfs.path_exists(path) else { return Map([]) }
  let text = @xfs.read_text_file(path) catch {
    err => raise OAuthError("cannot read \{path}: \{err}")
  }
  let json = @json.parse(text) catch {
    err => raise OAuthError("\{path} is not valid JSON: \{err}")
  }
  match json {
    Object(entries) => entries
    _ => raise OAuthError("\{path} must be a JSON object keyed by provider id")
  }
}

///|
fn ensure_parent_dir(path : String) -> Unit raise OAuthError {
  let parent = @path.Path(path).dirname().to_string()
  if !parent.is_empty() && parent != "." {
    @xfs.create_dir(parent) catch {
      error =>
        raise OAuthError("cannot create config directory \{parent}: \{error}")
    }
  }
}

///|
/// Reads the `openai-codex` entry from `auth.json`; returns `None` when the
/// file or the entry is absent.
fn read_credentials_unlocked(path : String) -> Credentials? raise OAuthError {
  let entries = read_auth_object(path)
  match entries.get(ProviderId) {
    None => None
    Some(entry) => Some(decode_credentials(entry, path))
  }
}

///|
/// Writes the `openai-codex` entry back into `auth.json`, preserving other
/// provider entries, atomically with 0600 permissions.
async fn write_credentials_unlocked(
  path : String,
  creds : Credentials,
) -> Unit raise OAuthError {
  let entries = read_auth_object(path)
  let previous : Credentials? = match entries.get(ProviderId) {
    Some(entry) => Some(decode_credentials(entry, path)) catch { _ => None }
    None => None
  }
  entries[ProviderId] = encode_credentials(creds)
  ensure_parent_dir(path)
  let encoded = Json::object(entries).stringify(indent=2) + "\n"
  @xfs.write_text_file_atomic(path, encoded, permission=0o600) catch {
    error =>
      raise OAuthError(
        "cannot save OpenAI OAuth credentials to \{path}: \{error}",
      )
  }
  if previous is Some(prev) && prev.account_id != creds.account_id {
    remove_models_cache(path)
  }
}

///|
let store_mutex : @async.Mutex = @async.Mutex()

///|
priv struct StoreLock {
  file : @fs.File
}

///|
fn StoreLock::release(self : StoreLock) -> Unit {
  self.file.unlock()
  self.file.close()
  store_mutex.release()
}

///|
/// Serializes credential mutations in-process and across processes via a lock
/// file beside `auth.json`.
async fn lock_store(path : String) -> StoreLock raise OAuthError {
  store_mutex.acquire()
  errdefer store_mutex.release()
  ensure_parent_dir(path)
  let file = @fs.open(
    path + ".lock",
    mode=ReadWrite,
    create_mode=OpenOrCreate,
    permission=0o600,
  ) catch {
    error => raise OAuthError("cannot open auth lock file: \{error}")
  }
  errdefer file.close()
  file.lock(Exclusive) catch {
    error => raise OAuthError("cannot lock auth store: \{error}")
  }
  { file, }
}

///|
/// Loads stored `openai-codex` credentials from `auth.json`, returning `None`
/// when absent.
pub fn load_credentials(path~ : String) -> Credentials? raise OAuthError {
  read_credentials_unlocked(path)
}

///|
/// Returns non-secret account status for `path` without touching the network.
pub fn status(path~ : String) -> AccountStatus raise OAuthError {
  match load_credentials(path~) {
    Some(creds) => creds.status()
    None => AccountStatus::signed_out()
  }
}

///|
/// Persists `openai-codex` credentials into `auth.json` atomically with 0600
/// permissions under the store lock, preserving other provider entries.
pub async fn save_credentials(path~ : String, creds : Credentials) -> Unit {
  let lock = lock_store(path)
  defer lock.release()
  write_credentials_unlocked(path, creds)
}

///|
/// Saves credentials only when `is_cancelled` is still false under the store
/// lock, so a cancelled login never resurrects credentials.
async fn save_credentials_unless_cancelled(
  path~ : String,
  creds : Credentials,
  is_cancelled : () -> Bool,
) -> Unit {
  let lock = lock_store(path)
  defer lock.release()
  if is_cancelled() {
    raise OAuthError("OpenAI sign-in was cancelled")
  }
  write_credentials_unlocked(path, creds)
}

///|
/// Removes the `openai-codex` entry from `auth.json` and the cached model
/// catalog, leaving other provider entries intact.
pub async fn clear_credentials(path~ : String) -> Unit {
  let lock = lock_store(path)
  defer lock.release()
  let entries = read_auth_object(path)
  if entries.contains(ProviderId) {
    entries.remove(ProviderId)
    ensure_parent_dir(path)
    let encoded = Json::object(entries).stringify(indent=2) + "\n"
    @xfs.write_text_file_atomic(path, encoded, permission=0o600) catch {
      error =>
        raise OAuthError(
          "cannot remove OpenAI OAuth credentials from \{path}: \{error}",
        )
    }
  }
  remove_models_cache(path)
}

///|
fn Credentials::needs_refresh(self : Credentials, now_ms : Int64) -> Bool {
  now_ms + RefreshMarginMs >= self.expires_at_ms
}

///|
const NotSignedInMessage : String = "not signed in to OpenAI; run `pim login openai-codex`"

///|
/// Reads usable `openai-codex` credentials, refreshing them under the store
/// lock when within five minutes of expiry or when `force_refresh=true`
/// (e.g. after HTTP 401).
/// - `path`: auth.json path.
/// - `config`: OAuth endpoint and client settings used for refresh.
/// - `force_refresh`: refresh even when the token is still valid, unless another
///   process already rotated `failed_access_token`.
/// - `failed_access_token`: the access token that triggered a forced refresh.
/// - Raises `OAuthError` when signed out or refresh fails.
pub async fn resolve_valid_credentials(
  path~ : String,
  config~ : Config = Config::default(),
  force_refresh~ : Bool = false,
  failed_access_token? : String,
) -> Credentials {
  let now_ms = @env.now().reinterpret_as_int64()
  guard read_credentials_unlocked(path) is Some(initial) else {
    raise OAuthError(NotSignedInMessage)
  }
  if !force_refresh && !initial.needs_refresh(now_ms) {
    return initial
  }
  let lock = lock_store(path)
  defer lock.release()
  guard read_credentials_unlocked(path) is Some(current) else {
    raise OAuthError(NotSignedInMessage)
  }
  let now_locked = @env.now().reinterpret_as_int64()
  let already_rotated = current.access_token !=
    failed_access_token.unwrap_or(initial.access_token)
  if !current.needs_refresh(now_locked) && (!force_refresh || already_rotated) {
    return current
  }
  let refreshed : Ref[Credentials?] = Ref(None)
  @async.protect_from_cancel(() => {
    @async.with_task_group(group => {
      let task = group.spawn(() => {
        refresh_tokens(
          config~,
          refresh_token=current.refresh_token,
          fallback_account_id=current.account_id,
          fallback_email?=current.email,
          fallback_plan_type?=current.plan_type,
        )
      })
      let fresh = task.wait()
      write_credentials_unlocked(path, fresh)
      refreshed.val = Some(fresh)
    })
  })
  match refreshed.val {
    Some(fresh) => fresh
    None => raise OAuthError("OpenAI token refresh returned no credentials")
  }
}
