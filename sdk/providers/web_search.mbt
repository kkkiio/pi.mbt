///|
/// Decode a provider hosted-tool item: `kind == "read_link"` marks URL
/// reading, everything else is search activity.
///
/// - `item`: one `web_search_call` output item.
/// - Returns: the matching hosted-tool content block, or `None` when the item
///   has no `id` to key it by.
fn decode_hosted_tool_call(item : Json) -> @agent_loop.AssistantMessageContent? {
  let kind = match item {
    { "kind": String(kind), .. } => kind
    _ => ""
  }
  if kind == "read_link" {
    decode_web_fetch_call(item)
  } else {
    decode_web_search_call(item)
  }
}

///|
/// Decode a URL-reading item, whose page text is carried encrypted in the
/// item's `signature` and only replayed by passing the item back unchanged.
///
/// - `item`: one `web_search_call` output item with `kind == "read_link"`.
/// - Returns: the hosted web-fetch block, or `None` when the item has no `id`.
fn decode_web_fetch_call(item : Json) -> @agent_loop.AssistantMessageContent? {
  guard item is { "id": String(id), .. } else { return None }
  let status = match item {
    { "status": String(status), .. } => status
    _ => "unknown"
  }
  let error_code = match item {
    { "error": { "code": String(code), .. }, .. } => Some(code)
    _ => None
  }
  let page_field = key => {
    match item {
      { "page": Json::Object(fields), .. } =>
        match fields.get(key) {
          Some(String(value)) => Some(value)
          _ => None
        }
      _ => None
    }
  }
  let url = match item {
    { "action": { "url": String(url), .. }, .. } => url
    _ => page_field("url").unwrap_or("")
  }
  Some(
    @agent_loop.AssistantMessageContent::HostedToolCall(
      WebFetch({
        id,
        status,
        url,
        title: page_field("title"),
        published_at: page_field("published_at"),
        error_code,
      }),
      signature=item,
    ),
  )
}

///|
/// Decode a search item, including the pages a deep thinking search opens.
///
/// - `item`: one `web_search_call` output item that is not URL reading.
/// - Returns: the hosted web-search block, or `None` when the item has no `id`.
fn decode_web_search_call(item : Json) -> @agent_loop.AssistantMessageContent? {
  guard item is { "id": String(id), .. } else { return None }
  let status = match item {
    { "status": String(status), .. } => status
    _ => "unknown"
  }
  let error_code = match item {
    { "error": { "code": String(code), .. }, .. } => Some(code)
    _ => None
  }
  let action : @agent_loop.WebSearchAction = match item {
    { "action": { "type": "search", .. } as action, .. } => {
      let queries = match action {
        { "queries": Array(queries), .. } =>
          queries.filter_map(query => {
            match query {
              String(text) => Some(text)
              _ => None
            }
          })
        { "query": String(query), .. } => [query]
        _ => []
      }
      let sources = match action {
        { "sources": Array(sources), .. } =>
          Some(sources.filter_map(decode_web_search_source))
        _ => None
      }
      Search(queries~, sources~)
    }
    { "action": { "type": "open_page", "url": String(url), .. }, .. } =>
      OpenPage(url~)
    {
      "action": {
        "type": "find_in_page",
        "url": String(url),
        "pattern": String(pattern),
        ..
      },
      ..
    } => FindInPage(url~, pattern~)
    _ => Unknown
  }
  Some(
    @agent_loop.AssistantMessageContent::HostedToolCall(
      WebSearch({ id, status, action, error_code, }),
      signature=item,
    ),
  )
}

///|
/// Decode one search result. Entries without a URL are dropped.
fn decode_web_search_source(source : Json) -> @agent_loop.WebSearchSource? {
  guard source is { "url": String(url), .. } else { return None }
  let title = match source {
    { "title": String(value), .. } => Some(value)
    _ => None
  }
  let snippet = match source {
    { "snippet": String(value), .. } => Some(value)
    _ => None
  }
  let published_at = match source {
    { "published_at": String(value), .. } => Some(value)
    _ => None
  }
  Some({ url, title, snippet, published_at, })
}
