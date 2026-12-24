///|
test "content sources format labels only when they carry an identity" {
  inspect(
    @agent_loop.image_label(
      @agent_loop.ContentSource::File(path="/tmp/chart.png"),
      mime_type="image/png",
    ).unwrap_or("<none>"),
    content=(
      #|Image /tmp/chart.png [image/png]
    ),
  )
  inspect(
    @agent_loop.image_label(
      @agent_loop.ContentSource::Resource(
        uri="file:///tmp/chart.png",
        name=Some("chart.png"),
      ),
      mime_type="image/png",
    ).unwrap_or("<none>"),
    content=(
      #|Image chart.png (file:///tmp/chart.png) [image/png]
    ),
  )
  inspect(
    @agent_loop.image_label(
      @agent_loop.ContentSource::Resource(uri="", name=Some("chart.png")),
      mime_type="image/png",
    ).unwrap_or("<none>"),
    content=(
      #|Image chart.png [image/png]
    ),
  )
  inspect(
    @agent_loop.image_label(
      @agent_loop.ContentSource::Resource(uri="", name=Some("  ")),
      mime_type="image/png",
    ).unwrap_or("<none>"),
    content=(
      #|<none>
    ),
  )
  inspect(
    @agent_loop.image_label(
      @agent_loop.ContentSource::Named(name="server/tool"),
      mime_type="image/png",
    ).unwrap_or("<none>"),
    content=(
      #|Image server/tool [image/png]
    ),
  )
}

///|
test "sourced images omit labels without a source identity" {
  json_inspect(
    @agent_loop.sourced_image(
      source=Some(@agent_loop.ContentSource::File(path="/tmp/a.png")),
      data="AQID",
      mime_type="image/png",
    ),
    content=[
      { "type": "text", "text": "Image /tmp/a.png [image/png]" },
      { "type": "image", "data": "AQID", "mimeType": "image/png" },
    ],
  )
  json_inspect(
    @agent_loop.sourced_image(
      source=Some(@agent_loop.ContentSource::File(path="")),
      data="AQID",
      mime_type="image/png",
    ),
    content=[{ "type": "image", "data": "AQID", "mimeType": "image/png" }],
  )
  json_inspect(@agent_loop.sourced_image(data="AQID", mime_type="image/png"), content=[
    { "type": "image", "data": "AQID", "mimeType": "image/png" },
  ])
}

///|
test "content source labels escape line breaks" {
  inspect(
    @agent_loop.image_label(
      @agent_loop.ContentSource::File(path="/tmp/a\nb.png"),
      mime_type="image/png",
    ).unwrap_or("<none>"),
    content=(
      #|Image /tmp/a\nb.png [image/png]
    ),
  )
}
