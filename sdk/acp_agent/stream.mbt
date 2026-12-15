///|
priv struct DeltaStream {
  group : @async.TaskGroup
  context : @acp.AgentContext
  id : String
  lock : @async.Mutex
  text : StringBuilder
  mut size : Int32
  mut thought : Bool
  mut timer : @async.Task[Unit]?
  mut delay : Int32
}

///|
fn DeltaStream::new(
  group : @async.TaskGroup,
  context : @acp.AgentContext,
  id : String,
) -> DeltaStream {
  {
    group,
    context,
    id,
    lock: @async.Mutex(),
    text: StringBuilder(),
    size: 0,
    thought: false,
    timer: None,
    delay: 100,
  }
}

///|
async fn DeltaStream::deliver(self : DeltaStream) -> Unit {
  guard self.size > 0 else { return }
  let chunk = content_chunk(text_block(self.text.to_string()))
  self.text.reset()
  self.size = 0
  let start = @async.now()
  send_update(
    self.context,
    self.id,
    if self.thought {
      @acp.SessionUpdate::AgentThoughtChunk(chunk)
    } else {
      @acp.SessionUpdate::AgentMessageChunk(chunk)
    },
  )
  let elapsed = @async.now() - start
  self.delay = if elapsed > 50 { 250 } else { 100 }
}

///|
async fn DeltaStream::flush(self : DeltaStream) -> Unit {
  self.lock.acquire()
  defer self.lock.release()
  if self.timer is Some(timer) {
    timer.cancel()
    self.timer = None
  }
  self.deliver()
}

///|
async fn DeltaStream::push(
  self : DeltaStream,
  delta : String,
  thought~ : Bool,
) -> Unit {
  guard !delta.is_empty() else { return }
  self.lock.acquire()
  defer self.lock.release()
  if self.thought != thought {
    self.deliver()
    self.thought = thought
  }
  self.text.write_string(delta)
  self.size += delta.length()
  if self.timer is None || self.size >= 16 * 1024 {
    self.deliver()
  }
  if self.timer is None {
    self.timer = Some(
      self.group.spawn(
        () => {
          @async.sleep(self.delay)
          self.lock.acquire()
          defer self.lock.release()
          self.timer = None
          self.deliver()
        },
        no_wait=true,
      ),
    )
  }
}
