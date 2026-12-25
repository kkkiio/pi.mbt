///|
/// Starts one in-process QuickJS VM execution behind the codemode wire protocol.
/// The returned channel starts the VM when it receives the start frame, raises
/// for malformed frames or unsupported deterministic execution, and must be
/// closed when the execution is no longer needed; close is idempotent.
pub async fn launch_vm() -> &@codemode.VmChannel {
  @async.pause()
  EmbeddedVmChannel::{ vm: None, reader: None, pending: [], closed: false, }
}

///|
const DEFAULT_INTERRUPT_BUDGET : Int64 = 100000

///|
priv struct EmbeddedVmChannel {
  mut vm : NativeVm?
  mut reader : @raw_fd.RawFd?
  pending : Array[Json]
  mut closed : Bool
}

///|
impl @codemode.VmChannel for EmbeddedVmChannel with fn send(self, data : Json) -> Unit {
  guard !self.closed else { fail("embedded codemode VM is closed") }
  match self.vm {
    None => self.start(data)
    Some(vm) => post_result(vm, data)
  }
}

///|
impl @codemode.VmChannel for EmbeddedVmChannel with fn recv(self) -> Json {
  guard !self.closed else { fail("embedded codemode VM is closed") }
  guard self.reader is Some(reader) && self.vm is Some(_) else {
    fail("embedded codemode VM has not started")
  }
  let wake = FixedArray::make(64, b'\x00')
  for ;; {
    self.drain_wire_messages()
    if !self.pending.is_empty() {
      return self.pending.remove(0)
    }
    let n = reader.read_into_once(wake.mut_view())
    self.drain_wire_messages()
    if !self.pending.is_empty() {
      return self.pending.remove(0)
    }
    if n == 0 {
      fail("embedded codemode VM ended without a terminal message")
    }
  }
}

///|
impl @codemode.VmChannel for EmbeddedVmChannel with fn close(self) {
  if self.closed {
    return
  }
  self.closed = true
  if self.vm is Some(vm) {
    vm_stop(vm)
    self.vm = None
  }
  if self.reader is Some(reader) {
    reader.close()
    self.reader = None
  }
  self.pending.clear()
}

///|
async fn EmbeddedVmChannel::start(
  self : EmbeddedVmChannel,
  frame : Json,
) -> Unit {
  let request : @codemode.StartVmRequest = @json.from_json(frame) catch {
    error =>
      fail("embedded codemode received a malformed start frame: \{error}")
  }
  if request.data.deterministic is Some(_) {
    fail("embedded codemode does not support deterministic execution")
  }
  let data_json = Json(request.data)
  guard data_json
    is { "tools": tools_json, "globals": globals_json, "store": store_json, .. } else {
    fail("embedded codemode received incomplete VM start data")
  }
  let rescode : Ref[Int32] = Ref(0)
  let memory_limit = match request.data.memory_limit_bytes {
    Some(limit) => limit.to_int64()
    None => -1L
  }
  let requested_budget = match request.interrupt_budget {
    Some(budget) => budget.to_int64()
    None => DEFAULT_INTERRUPT_BUDGET
  }
  let interrupt_budget = if requested_budget > DEFAULT_INTERRUPT_BUDGET {
    DEFAULT_INTERRUPT_BUDGET
  } else {
    requested_budget
  }
  let vm = vm_spawn(
    @utf8.encode(request.data.code),
    @utf8.encode(prelude_source),
    @utf8.encode(tools_json.stringify()),
    @utf8.encode(globals_json.stringify()),
    @utf8.encode(store_json.stringify()),
    memory_limit,
    interrupt_budget,
    rescode,
  )
  if rescode.val != 0 {
    fail("embedded codemode VM spawn failed (code \{rescode.val})")
  }
  errdefer vm_stop(vm)
  let reader = @raw_fd.RawFd(vm_read_fd(vm))
  self.vm = Some(vm)
  self.reader = Some(reader)
}

///|
fn post_result(vm : NativeVm, frame : Json) -> Unit raise {
  let message : @codemode.HostToVmMessage = @json.from_json(frame) catch {
    error =>
      fail("embedded codemode received a malformed result frame: \{error}")
  }
  let response = match message {
    @codemode.HostToVmMessage::CallResult(response) => response
  }
  match response.outcome {
    @codemode.CallOutcome::Resolve(value~) =>
      match value {
        Some(value) =>
          vm_post(
            vm,
            response.id,
            1,
            @utf8.encode(value.stringify()),
            1,
            b"",
            0,
          )
        None => vm_post(vm, response.id, 1, b"", 0, b"", 0)
      }
    @codemode.CallOutcome::Reject(message~, properties~) => {
      let (properties_bytes, has_properties) = match properties {
        Some(properties) =>
          (@utf8.encode(Json::object(properties).stringify()), 1)
        None => (b"", 0)
      }
      vm_post(
        vm,
        response.id,
        0,
        @utf8.encode(message),
        1,
        properties_bytes,
        has_properties,
      )
    }
  }
}

///|
fn EmbeddedVmChannel::drain_wire_messages(
  self : EmbeddedVmChannel,
) -> Unit raise {
  guard self.vm is Some(vm) else { return }
  for ;; {
    let bytes = vm_next_message(vm)
    if bytes.length() == 0 {
      break
    }
    self.pending.push(@json.parse(@utf8.decode_lossy(bytes[:])))
  }
}

///|
#external
priv type NativeVm

///|
#borrow(code, prelude, tools, globals, store, rescode)
extern "C" fn vm_spawn(
  code : Bytes,
  prelude : Bytes,
  tools : Bytes,
  globals : Bytes,
  store : Bytes,
  memory_limit : Int64,
  interrupt_budget : Int64,
  rescode : Ref[Int32],
) -> NativeVm = "pim_codemode_vm_spawn"

///|
extern "C" fn vm_read_fd(vm : NativeVm) -> @types.Fd = "pim_codemode_vm_read_fd"

///|
#borrow(payload, properties)
extern "C" fn vm_post(
  vm : NativeVm,
  id : Int32,
  ok : Int32,
  payload : Bytes,
  has_payload : Int32,
  properties : Bytes,
  has_properties : Int32,
) -> Unit = "pim_codemode_vm_post"

///|
extern "C" fn vm_next_message(vm : NativeVm) -> Bytes = "pim_codemode_vm_next_message"

///|
extern "C" fn vm_stop(vm : NativeVm) -> Unit = "pim_codemode_vm_stop"
