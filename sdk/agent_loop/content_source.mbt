///|
/// Where a model-visible content block came from.
#derive(Eq, Debug)
pub(all) enum ContentSource {
  File(path~ : String)
  Resource(uri~ : String, name~ : String?)
  Named(name~ : String)
}

///|
/// Formats `source` as a single-line model-visible reference.
///
/// Returns `None` when the source has no non-empty path, URI, or name.
pub fn source_ref_text(source : ContentSource) -> String? {
  match source {
    File(path~) => non_empty_source(path)
    Resource(uri~, name~) => {
      let uri_text = non_empty_source(uri)
      let name_text = match name {
        Some(name) => non_empty_source(name)
        None => None
      }
      match (name_text, uri_text) {
        (Some(name), Some(uri)) => Some("\{name} (\{uri})")
        (Some(name), None) => Some(name)
        (None, Some(uri)) => Some(uri)
        (None, None) => None
      }
    }
    Named(name~) => non_empty_source(name)
  }
}

///|
/// Formats an image label for `source` and `mime_type`.
///
/// Returns `None` when the source has no usable path, URI, or name.
pub fn image_label(source : ContentSource, mime_type~ : String) -> String? {
  match source_ref_text(source) {
    Some(reference) => {
      let mime = mime_type.trim()
      if mime.is_empty() {
        Some("Image \{reference}")
      } else {
        Some("Image \{reference} [\{mime}]")
      }
    }
    None => None
  }
}

///|
/// Builds model content for an image, prefixing its label only when `source`
/// carries a non-empty path, URI, or name.
pub fn sourced_image(
  data~ : String,
  mime_type~ : String,
  source~ : ContentSource? = None,
) -> Array[InputMessageContent] {
  let content : Array[InputMessageContent] = []
  match source {
    Some(source) =>
      match image_label(source, mime_type~) {
        Some(label) => content.push(Text(label))
        None => ()
      }
    None => ()
  }
  content.push(Image(data~, mime_type~))
  content
}

///|
/// Appends a sourced image to `out`, with the same label rules as `sourced_image`.
pub fn append_sourced_image(
  out : Array[InputMessageContent],
  data~ : String,
  mime_type~ : String,
  source~ : ContentSource? = None,
) -> Unit {
  for item in sourced_image(source~, data~, mime_type~) {
    out.push(item)
  }
}

///|
fn non_empty_source(text : String) -> String? {
  if text.trim().is_empty() {
    None
  } else {
    Some(single_line_source(text))
  }
}

///|
fn single_line_source(text : String) -> String {
  let out = StringBuilder()
  for c in text.iter() {
    match c {
      '\n' => out.write_string("\\n")
      '\r' => out.write_string("\\r")
      _ => out.write_char(c)
    }
  }
  out.to_string()
}
