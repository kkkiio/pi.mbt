///|
fn sse_event_data(event_type : String, data : Json) -> Json {
  match data {
    Object(fields) => {
      fields.set("type", Json::string(event_type))
      Json::object(fields)
    }
    _ => data
  }
}

///|
/// Encodes (event type, data) pairs as an SSE body with the type merged into
/// each JSON payload.
fn sse_body(events : Array[(String, Json)]) -> String {
  let buf = StringBuilder()
  for event in events {
    let event_type = event.0
    let data = event.1
    buf.write_string("event: ")
    buf.write_string(event_type)
    buf.write_string("\ndata: ")
    buf.write_string(sse_event_data(event_type, data).stringify())
    buf.write_string("\n\n")
  }
  buf.to_string()
}

///|
fn usage_json(input : Int32, output : Int32) -> Json {
  {
    "input_tokens": input,
    "output_tokens": output,
    "total_tokens": input + output,
  }
}

///|
fn text_item(id : String, text : String) -> Json {
  {
    "type": "message",
    "id": "msg_" + id,
    "role": "assistant",
    "status": "completed",
    "content": [{ "type": "output_text", "text": text, "annotations": [] }],
  }
}

///|
fn text_item_in_progress(id : String) -> Json {
  {
    "type": "message",
    "id": "msg_" + id,
    "role": "assistant",
    "status": "in_progress",
    "content": [],
  }
}

///|
fn tool_call_item(id : String, name : String, args : Json) -> Json {
  {
    "type": "function_call",
    "id": "fc_" + id,
    "call_id": id,
    "name": name,
    "arguments": args.stringify(),
    "status": "completed",
  }
}

///|
fn tool_call_item_in_progress(id : String, name : String) -> Json {
  {
    "type": "function_call",
    "id": "fc_" + id,
    "call_id": id,
    "name": name,
    "arguments": "",
    "status": "in_progress",
  }
}

///|
fn ev_created() -> (String, Json) {
  ("response.created", { "response": { "status": "in_progress" } })
}

///|
fn ev_item_added(index : Int32, item : Json) -> (String, Json) {
  ("response.output_item.added", { "output_index": index, "item": item })
}

///|
fn ev_item_done(index : Int32, item : Json) -> (String, Json) {
  ("response.output_item.done", { "output_index": index, "item": item })
}

///|
fn ev_text_delta(index : Int32, delta : String) -> (String, Json) {
  ("response.output_text.delta", { "output_index": index, "delta": delta })
}

///|
fn ev_arg_delta(index : Int32, delta : String) -> (String, Json) {
  (
    "response.function_call_arguments.delta",
    { "output_index": index, "delta": delta },
  )
}

///|
/// response.completed with an optional usage object; usage is omitted when None.
fn ev_completed(output : Array[Json], usage? : Json) -> (String, Json) {
  let response : Map[String, Json] = {
    "status": Json::string("completed"),
    "output": Json::array(output),
    "error": Json::null(),
    "incomplete_details": Json::null(),
  }
  match usage {
    Some(usage) => response["usage"] = usage
    None => ()
  }
  ("response.completed", { "response": Json::object(response) })
}

///|
/// SSE events for one assistant text turn, one delta per character.
fn text_events(
  id : String,
  text : String,
  usage~ : Json = usage_json(10, 4),
) -> Array[(String, Json)] {
  let events : Array[(String, Json)] = [ev_created()]
  events.push(ev_item_added(0, text_item_in_progress(id)))
  for ch in text {
    events.push(ev_text_delta(0, ch.to_string()))
  }
  events.push(ev_item_done(0, text_item(id, text)))
  events.push(ev_completed([text_item(id, text)], usage~))
  events
}

///|
/// SSE events for one assistant tool-call turn.
fn tool_call_events(
  id : String,
  name : String,
  args : Json,
  usage~ : Json = usage_json(10, 4),
) -> Array[(String, Json)] {
  let item = tool_call_item(id, name, args)
  let events : Array[(String, Json)] = [ev_created()]
  events.push(ev_item_added(0, tool_call_item_in_progress(id, name)))
  events.push(ev_arg_delta(0, args.stringify()))
  events.push(ev_item_done(0, item))
  events.push(ev_completed([item], usage~))
  events
}

///|
/// SSE events for one assistant text turn with no usage object.
fn text_events_without_usage(
  id : String,
  text : String,
) -> Array[(String, Json)] {
  let events : Array[(String, Json)] = [ev_created()]
  events.push(ev_item_added(0, text_item_in_progress(id)))
  for ch in text {
    events.push(ev_text_delta(0, ch.to_string()))
  }
  events.push(ev_item_done(0, text_item(id, text)))
  events.push(ev_completed([text_item(id, text)]))
  events
}
