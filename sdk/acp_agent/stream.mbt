///|
priv struct DeltaStream {
  group : @async.TaskGroup
  context : @acp_v2.SessionContext
  lock : @async.Mutex
  text : StringBuilder
  mut size : Int32
  mut thought : Bool
  mut message_id : String
  mut timer : @async.Task[Unit]?
  mut delay : Int32
}

///|
fn DeltaStream::new(
  group : @async.TaskGroup,
  context : @acp_v2.SessionContext,
) -> DeltaStream {
  {
    group,
    context,
    lock: @async.Mutex(),
    text: StringBuilder(),
    size: 0,
    thought: false,
    message_id: "",
    timer: None,
    delay: 100,
  }
}

///|
async fn DeltaStream::deliver(self : DeltaStream) -> Unit {
  guard self.size > 0 else { return }
  let content = @acp_v2.ContentBlock::TextBlock(text=self.text.to_string())
  self.text.reset()
  self.size = 0
  let start = @async.now()
  let update = if self.thought {
    @acp_v2.SessionUpdate::AgentThoughtChunk(
      message_id=self.message_id,
      content~,
    )
  } else {
    @acp_v2.SessionUpdate::AgentMessageChunk(
      message_id=self.message_id,
      content~,
    )
  }
  self.context.session_update(update)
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
  message_id~ : String,
) -> Unit {
  guard !delta.is_empty() else { return }
  self.lock.acquire()
  defer self.lock.release()
  if self.size > 0 && (self.thought != thought || self.message_id != message_id) {
    self.deliver()
  }
  self.thought = thought
  self.message_id = message_id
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
