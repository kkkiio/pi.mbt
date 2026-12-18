///|
#derive(Debug)
pub struct ProjectContextFile {
  path : String
  content : String
}

///|
pub extend ProjectContextFile with @debug.Debug::{to_repr}

///|
#derive(Debug)
pub struct Skill {
  name : String
  description : String
  path : String
  /// Whether `disable-model-invocation: true` is set in `SKILL.md` frontmatter.
  disable_model_invocation : Bool
}

///|
pub extend Skill with @debug.Debug::{to_repr}

///|
fn Skill::Skill(
  name~ : String,
  description~ : String,
  path~ : String,
  disable_model_invocation~ : Bool,
) -> Skill {
  { name, description, path, disable_model_invocation, }
}

///|
fn agents_file_names() -> Array[String] {
  ["AGENTS.override.md", "AGENTS.md", "AGENTS.MD", "CLAUDE.md", "CLAUDE.MD"]
}

///|
/// Returns the default global AGENTS.md path.
///
/// Uses `$XDG_CONFIG_HOME/agents/AGENTS.md` when `XDG_CONFIG_HOME` is set to an
/// absolute path, otherwise `~/.config/agents/AGENTS.md`.
pub fn default_global_agents_path() -> String {
  let config_home = match @env.get_env_var("XDG_CONFIG_HOME") {
    Some(dir) if !dir.is_empty() && dir.has_prefix("/") => dir
    _ => "\{@xfs.home_dir()}/.config"
  }
  "\{config_home}/agents/AGENTS.md"
}

///|
/// Loads a single context file at `path`.
///
/// Returns `None` when the path is missing, not a regular file, or unreadable.
pub fn load_agents_file(path : String) -> ProjectContextFile? {
  if !@xfs.path_exists(path) || !@xfs.is_regular_file(path) {
    return None
  }
  let content = @xfs.read_text_file(path) catch { _ => return None }
  Some({ path, content, })
}

///|
/// Walk upward from `cwd` looking for AGENTS.md / AGENTS.override.md /
/// CLAUDE.md. Returns files from the repository root toward `cwd`.
pub fn load_agents_files(cwd : String) -> Array[ProjectContextFile] {
  let files : Array[ProjectContextFile] = []
  let mut current = cwd
  let visited = Set::from_array([current])
  while true {
    match try_load_context_file(current) {
      Some(file) => files.insert(0, file)
      None => ()
    }
    let parent = parent_dir(current)
    if parent == current || visited.contains(parent) {
      break
    }
    visited.insert(parent)
    current = parent
  }
  files
}

///|
fn parent_dir(path : String) -> String {
  match path.rev_split_once("/") {
    Some(("", _)) => "/"
    Some((parent, _)) => "\{parent}"
    None => "/"
  }
}

///|
fn try_load_context_file(dir : String) -> ProjectContextFile? {
  for name in agents_file_names() {
    let path = "\{dir}/\{name}"
    if !@xfs.path_exists(path) {
      continue
    }
    if !@xfs.is_regular_file(path) {
      continue
    }
    let content = @xfs.read_text_file(path) catch { _ => continue }
    return Some({ path, content, })
  }
  None
}

///|
/// Discovers skills under `dir` (`<dir>/<name>.md` and `<dir>/<name>/SKILL.md`), sorted by name.
/// Returns an empty array if `dir` is missing or unreadable.
pub fn discover_skills(dir : String) -> Array[Skill] {
  let skills : Array[Skill] = []
  let entries = @xfs.read_dir(dir) catch { _ => return skills }
  for entry in entries {
    if entry.has_prefix(".") {
      continue
    }
    let entry_path = "\{dir}/\{entry}"
    if entry.has_suffix(".md") {
      add_skill_file(skills, entry_path)
    } else {
      let nested = "\{entry_path}/SKILL.md"
      let has_nested = @xfs.path_exists(nested)
      if has_nested {
        add_skill_file(skills, nested)
      }
    }
  }
  skills.sort_by((a, b) => a.name.compare(b.name))
  skills
}

///|
fn add_skill_file(skills : Array[Skill], path : String) -> Unit {
  let text = @xfs.read_text_file(path) catch { _ => return }
  let fallback = match skill_fallback_name(path) {
    "SKILL" => {
      let parent = match path.rev_split_once("/") {
        Some((parent, _)) => parent
        None => path
      }
      match parent.rev_split_once("/") {
        Some((_, name)) => "\{name}"
        None => "\{parent}"
      }
    }
    stem => stem
  }
  let frontmatter = parse_frontmatter(text, fallback)
  skills.push(
    Skill(
      name=frontmatter.name,
      description=frontmatter.description,
      path~,
      disable_model_invocation=frontmatter.disable_model_invocation,
    ),
  )
}

///|
fn skill_fallback_name(path : String) -> String {
  let base = match path.rev_split_once("/") {
    Some((_, base)) => "\{base}"
    None => path
  }
  match base.rev_split_once(".") {
    Some((stem, _)) => "\{stem}"
    None => base
  }
}

///|
/// The `SKILL.md` frontmatter fields pim understands. Unknown keys are ignored.
#derive(Debug)
pub struct SkillFrontmatter {
  name : String
  description : String
  disable_model_invocation : Bool
}

///|
pub extend SkillFrontmatter with @debug.Debug::{to_repr}

///|
/// Parse `name:`, `description:`, and `disable-model-invocation:` from a
/// markdown frontmatter block. Missing fields fall back to `fallback_name`,
/// an empty description, and `false`.
pub fn parse_frontmatter(
  text : String,
  fallback_name : String,
) -> SkillFrontmatter {
  let mut name = fallback_name
  let mut description = ""
  let mut disable_model_invocation = false
  let lines = [..text.split("\n")]
  guard lines is [first, .. rest] && first.trim() == "---" else {
    return { name, description, disable_model_invocation, }
  }
  for line in rest {
    if line.trim() == "---" {
      break
    }
    if line.split_once(":") is Some((key, value)) {
      let key = key.trim()
      let value = value.trim()
      match key {
        "name" => if value != "" { name = "\{value}" }
        "description" => description = "\{value}"
        "disable-model-invocation" =>
          disable_model_invocation = value.to_lower() == "true"
        _ => ()
      }
    }
  }
  { name, description, disable_model_invocation, }
}

///|
fn strip_frontmatter(text : String) -> String {
  let lines = [..text.split("\n")]
  guard lines is [first, .. rest] && first.trim() == "---" else { return text }
  let mut end = 0
  while end < rest.length() && rest[end].trim() != "---" {
    end = end + 1
  }
  guard end < rest.length() else { return text }
  rest[end + 1:].to_owned().join("\n")
}

///|
/// Expands a `/skill:<name> [args]` command into a `<skill>` XML block, or returns `text` unchanged if it does not match an installed skill.
pub fn expand_skill_command(text : String, cwd~ : String) -> String {
  guard text.has_prefix("/skill:") else { return text }
  let rest = text[7:]
  let (name, args) = match rest.split_once(" ") {
    Some((name, args)) => (name.trim().to_owned(), args.trim().to_owned())
    None => (rest.trim().to_owned(), "")
  }
  let mut found : Skill? = None
  for skill in discover_skills("\{cwd}/.agents/skills") {
    if skill.name == name {
      found = Some(skill)
      break
    }
  }
  guard found is Some(skill) else { return text }
  let content = @xfs.read_text_file(skill.path) catch { _ => return text }
  let body = strip_frontmatter(content).trim()
  let block = "<skill name=\"\{skill.name}\" location=\"\{skill.path}\">\nReferences are relative to \{parent_dir(skill.path)}.\n\n\{body}\n</skill>"
  if args == "" {
    block
  } else {
    "\{block}\n\n\{args}"
  }
}

///|
/// Parsed `<skill>` block produced by `expand_skill_command`.
#derive(Debug)
pub struct SkillInvocation {
  name : String
  location : String
  references : String
  body : String
  args : String
}

///|
pub extend SkillInvocation with @debug.Debug::{to_repr}

///|
/// Parses a `<skill ...>` block into a `SkillInvocation`, or returns `None` if `text` is not a skill block.
pub fn parse_skill_block(text : String) -> SkillInvocation? {
  let prefix = "<skill name=\""
  guard text.has_prefix(prefix) else { return None }
  let rest = text[prefix.length():]
  guard rest.split_once("\" location=\"") is Some((name, rest)) else {
    return None
  }
  guard rest.split_once("\">\n") is Some((location, rest)) else { return None }
  guard rest.split_once("\n\n") is Some((references, rest)) else { return None }
  guard rest.split_once("\n</skill>") is Some((body, tail)) else { return None }
  Some({
    name: name.to_owned(),
    location: location.to_owned(),
    references: references.to_owned(),
    body: body.to_owned(),
    args: tail.trim().to_owned(),
  })
}

///|
/// Formats the `SkillInvocation` back into a `<skill ...>` XML block.
pub fn SkillInvocation::block_text(self : SkillInvocation) -> String {
  let block = "<skill name=\"\{self.name}\" location=\"\{self.location}\">\n\{self.references}\n\n\{self.body}\n</skill>"
  if self.args == "" {
    block
  } else {
    "\{block}\n\n\{self.args}"
  }
}

///|
/// Returns a copy of `self` with its `body` replaced.
pub fn SkillInvocation::with_body(
  self : SkillInvocation,
  body : String,
) -> SkillInvocation {
  {
    name: self.name,
    location: self.location,
    references: self.references,
    body,
    args: self.args,
  }
}
