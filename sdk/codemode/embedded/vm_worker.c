#include <moonbit.h>
#include <stdint.h>

#ifdef _WIN32

MOONBIT_FFI_EXPORT
void *
pim_codemode_vm_spawn(
  moonbit_bytes_t code,
  moonbit_bytes_t prelude,
  moonbit_bytes_t tools,
  moonbit_bytes_t globals,
  moonbit_bytes_t store,
  int64_t mem_limit,
  int64_t interrupt_budget,
  int32_t *rescode
) {
  (void)code;
  (void)prelude;
  (void)tools;
  (void)globals;
  (void)store;
  (void)mem_limit;
  (void)interrupt_budget;
  *rescode = 38;
  return NULL;
}

MOONBIT_FFI_EXPORT
void *
pim_codemode_vm_read_fd(void *vm) {
  (void)vm;
  return NULL;
}

MOONBIT_FFI_EXPORT
void
pim_codemode_vm_post(
  void *vm,
  int32_t id,
  int32_t ok,
  moonbit_bytes_t payload,
  int32_t has_payload,
  moonbit_bytes_t properties,
  int32_t has_properties
) {
  (void)vm;
  (void)id;
  (void)ok;
  (void)payload;
  (void)has_payload;
  (void)properties;
  (void)has_properties;
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t
pim_codemode_vm_next_message(void *vm) {
  (void)vm;
  return moonbit_make_bytes(0, 0);
}

MOONBIT_FFI_EXPORT
void
pim_codemode_vm_stop(void *vm) {
  (void)vm;
}

#else

#include <pthread.h>
#include <stdatomic.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <signal.h>
#include <unistd.h>
#include <fcntl.h>
#include <errno.h>

#include "vendor/quickjs/quickjs.h"

#define PIM_VM_STACK_LIMIT (256 * 1024)

#define PIM_VM_JOBS_PER_POLL 50

#define PIM_VM_MAX_OUT_BYTES (64 * 1024 * 1024)

#define PIM_VM_MAX_OUT_MESSAGES 100000

typedef struct pim_vm_msg {
  struct pim_vm_msg *next;
  size_t len;
  char data[];
} pim_vm_msg_t;

typedef struct pim_vm_result {
  struct pim_vm_result *next;
  int32_t id;
  int32_t ok;
  size_t len;
  char *payload;
  size_t properties_len;
  char *properties;
} pim_vm_result_t;

typedef struct pim_codemode_vm {
  pthread_t thread;
  pthread_mutex_t mutex;
  pthread_cond_t inbound_cond;
  pthread_cond_t outbound_cond;

  pim_vm_msg_t *out_head, *out_tail;
  size_t out_bytes;
  size_t out_messages;

  pim_vm_result_t *in_head, *in_tail;
  int read_fd;
  int wake_fd;
  atomic_int interrupted;
  atomic_int finished;
  atomic_int exhausted;
  atomic_int interrupt_polls;
  int64_t interrupt_budget;


  char *code, *prelude, *tools, *globals, *store;
  size_t code_len, prelude_len, tools_len, globals_len, store_len;
  int64_t mem_limit;
} pim_codemode_vm_t;

static int
vm_out_push(pim_codemode_vm_t *vm, const char *data, size_t len) {
  pim_vm_msg_t *msg = malloc(sizeof(*msg) + len + 1);
  if (!msg) {
    return -1;
  }
  memcpy(msg->data, data, len);
  msg->data[len] = '\0';
  msg->len = len;
  msg->next = NULL;
  pthread_mutex_lock(&vm->mutex);
  while (!atomic_load(&vm->interrupted) && vm->out_head &&
         (vm->out_bytes >= PIM_VM_MAX_OUT_BYTES ||
          vm->out_messages >= PIM_VM_MAX_OUT_MESSAGES)) {
    pthread_cond_wait(&vm->outbound_cond, &vm->mutex);
  }
  if (atomic_load(&vm->interrupted)) {
    pthread_mutex_unlock(&vm->mutex);
    free(msg);
    return 0;
  }
  if (vm->out_tail) {
    vm->out_tail->next = msg;
  } else {
    vm->out_head = msg;
  }
  vm->out_tail = msg;
  vm->out_bytes += len;
  vm->out_messages++;
  pthread_mutex_unlock(&vm->mutex);
  int8_t byte = 0;
  (void)write(vm->wake_fd, &byte, 1);
  return 1;
}

static char *
vm_json_escape_string(const char *s) {
  size_t len = strlen(s);
  if (len > (SIZE_MAX - 1) / 6) {
    return NULL;
  }
  char *out = malloc(len * 6 + 1);
  if (!out) {
    return NULL;
  }
  char *w = out;
  for (const unsigned char *p = (const unsigned char *)s; *p; p++) {
    switch (*p) {
    case '"': *w++ = '\\'; *w++ = '"'; break;
    case '\\': *w++ = '\\'; *w++ = '\\'; break;
    case '\n': *w++ = '\\'; *w++ = 'n'; break;
    case '\r': *w++ = '\\'; *w++ = 'r'; break;
    case '\t': *w++ = '\\'; *w++ = 't'; break;
    default:
      if (*p < 0x20) {
        w += snprintf(w, 7, "\\u%04x", *p);
      } else {
        *w++ = (char)*p;
      }
    }
  }
  *w = '\0';
  return out;
}

static void
vm_post_failure_timeout(pim_codemode_vm_t *vm) {
  if (atomic_exchange(&vm->finished, 1)) {
    return;
  }
  char buf[160];
  int len = snprintf(
    buf,
    sizeof(buf),
    "{\"type\":\"failure\",\"error\":{\"kind\":\"timeout\",\"message\":\"Execution exceeded its interrupt budget of %lld\"}}",
    (long long)vm->interrupt_budget
  );
  if (len > 0) {
    vm_out_push(vm, buf, (size_t)len);
  }
}

static void
vm_post_crash(pim_codemode_vm_t *vm, const char *message) {
  if (atomic_load(&vm->exhausted)) {
    vm_post_failure_timeout(vm);
    return;
  }
  if (atomic_load(&vm->finished)) {
    return;
  }
  char *escaped = vm_json_escape_string(message);
  if (!escaped) {
    return;
  }
  static const char prefix[] = "{\"type\":\"crash\",\"message\":\"";
  size_t cap = sizeof(prefix) - 1 + strlen(escaped) + 2;
  char *buf = malloc(cap);
  if (!buf) {
    free(escaped);
    return;
  }
  size_t off = 0;
  memcpy(buf, prefix, sizeof(prefix) - 1);
  off += sizeof(prefix) - 1;
  size_t escaped_len = strlen(escaped);
  memcpy(buf + off, escaped, escaped_len);
  off += escaped_len;
  buf[off++] = '"';
  buf[off++] = '}';
  vm_out_push(vm, buf, off);
  free(buf);
  free(escaped);
  atomic_store(&vm->finished, 1);
}

static int
vm_should_interrupt(pim_codemode_vm_t *vm) {
  if (atomic_load(&vm->interrupted) || atomic_load(&vm->finished) ||
      atomic_load(&vm->exhausted)) {
    return 1;
  }
  int polls = atomic_fetch_add(&vm->interrupt_polls, 1) + 1;
  if (polls <= vm->interrupt_budget) {
    return 0;
  }
  atomic_store(&vm->exhausted, 1);
  return 1;
}

static int
pim_vm_interrupt(JSRuntime *rt, void *opaque) {
  (void)rt;
  return vm_should_interrupt((pim_codemode_vm_t *)opaque);
}

static char *
vm_exception_text(JSContext *ctx, JSValueConst exc) {
  const char *head = JS_ToCString(ctx, exc);
  const char *eff = head && *head ? head : "unknown error";
  char *text = strdup(eff);
  if (head) {
    JS_FreeCString(ctx, head);
  }
  return text;
}

static char *
vm_describe_exception(JSContext *ctx, JSValueConst exc) {
  JSValue name = JS_GetPropertyStr(ctx, exc, "name");
  JSValue message = JS_GetPropertyStr(ctx, exc, "message");
  JSValue stack = JS_GetPropertyStr(ctx, exc, "stack");


  const char *name_s = JS_IsUndefined(name) ? NULL : JS_ToCString(ctx, name);
  const char *msg_s = JS_IsUndefined(message) ? NULL : JS_ToCString(ctx, message);
  const char *stack_s = JS_IsUndefined(stack) ? NULL : JS_ToCString(ctx, stack);
  const char *eff_name = name_s ? name_s : "undefined";

  size_t head_len =
    msg_s ? strlen(eff_name) + 2 + strlen(msg_s) : strlen(eff_name);
  char *head = malloc(head_len + 1);
  if (head) {
    if (msg_s) {
      snprintf(head, head_len + 1, "%s: %s", eff_name, msg_s);
    } else {
      memcpy(head, eff_name, head_len + 1);
    }
  }

  size_t slen = stack_s ? strlen(stack_s) : 0;
  while (slen > 0 &&
         (stack_s[slen - 1] == ' ' || stack_s[slen - 1] == '\t' ||
          stack_s[slen - 1] == '\n' || stack_s[slen - 1] == '\r')) {
    slen--;
  }
  char *stack_text = NULL;
  if (head) {
    stack_text = malloc(head_len + slen + 2);
    if (stack_text) {
      memcpy(stack_text, head, head_len);
      size_t off = head_len;
      if (slen) {
        stack_text[off++] = '\n';
        memcpy(stack_text + off, stack_s, slen);
        off += slen;
      }
      stack_text[off] = '\0';
    }
  }
  JSValue obj = JS_NewObject(ctx);
  if (name_s) {
    JS_SetPropertyStr(ctx, obj, "name", JS_NewString(ctx, name_s));
  }
  if (msg_s) {
    JS_SetPropertyStr(ctx, obj, "message", JS_NewString(ctx, msg_s));
  }
  if (stack_text) {
    JS_SetPropertyStr(ctx, obj, "stack", JS_NewString(ctx, stack_text));
  }
  JSValue text = JS_JSONStringify(ctx, obj, JS_UNDEFINED, JS_UNDEFINED);
  JS_FreeValue(ctx, obj);
  JS_FreeValue(ctx, name);
  JS_FreeValue(ctx, message);
  JS_FreeValue(ctx, stack);
  if (name_s) {
    JS_FreeCString(ctx, name_s);
  }
  if (msg_s) {
    JS_FreeCString(ctx, msg_s);
  }
  if (stack_s) {
    JS_FreeCString(ctx, stack_s);
  }
  free(head);
  free(stack_text);
  if (JS_IsException(text)) {
    return NULL;
  }
  const char *json = JS_ToCString(ctx, text);
  JS_FreeValue(ctx, text);
  if (!json) {
    return NULL;
  }
  char *out = strdup(json);
  JS_FreeCString(ctx, json);
  return out;
}

static void
vm_post_done_error(pim_codemode_vm_t *vm, JSContext *ctx,
                   const char *error_json) {
  if (atomic_load(&vm->exhausted)) {
    vm_post_failure_timeout(vm);
    return;
  }
  JSValue msg = JS_NewObject(ctx);
  JS_SetPropertyStr(ctx, msg, "type", JS_NewString(ctx, "done"));
  JS_SetPropertyStr(ctx, msg, "ok", JS_NewBool(ctx, 0));
  JS_SetPropertyStr(ctx, msg, "error", JS_NewString(ctx, error_json));
  JSValue text = JS_JSONStringify(ctx, msg, JS_UNDEFINED, JS_UNDEFINED);
  JS_FreeValue(ctx, msg);
  int failed = 0;
  if (JS_IsException(text)) {
    failed = 1;
  } else {
    size_t len;
    const char *s = JS_ToCStringLen(ctx, &len, text);
    if (!s) {
      failed = 1;
    } else if (vm_out_push(vm, s, len) < 0) {
      failed = 1;
    }
    if (s) {
      JS_FreeCString(ctx, s);
    }
    JS_FreeValue(ctx, text);
  }
  if (failed) {
    JSValue exc = JS_GetException(ctx);
    JS_FreeValue(ctx, exc);
    if (!atomic_load(&vm->interrupted)) {
      vm_post_crash(
        vm, "Error: codemode transport failed to deliver a message");
    }
  }
  atomic_store(&vm->finished, 1);
}

#define PIM_ARG(i) (argc > (i) ? argv[i] : JS_UNDEFINED)

static JSValue
pim_vm_bridge(JSContext *ctx, JSValueConst this_val, int argc,
              JSValueConst *argv) {
  (void)this_val;
  pim_codemode_vm_t *vm = JS_GetContextOpaque(ctx);
  if (!vm || argc < 1) {
    return JS_UNDEFINED;
  }
  const char *kind = JS_ToCString(ctx, argv[0]);
  if (!kind) {
    return JS_EXCEPTION;
  }
  int is_call = !strcmp(kind, "call") || !strcmp(kind, "global");
  int is_output = !strcmp(kind, "output");
  int is_done = !strcmp(kind, "done");
  if (!is_call && !is_output && !is_done) {

    JS_FreeCString(ctx, kind);
    return JS_UNDEFINED;
  }
  JSValue msg = JS_NewObject(ctx);
  if (is_call) {

    int32_t id = 0;
    JS_ToInt32(ctx, &id, PIM_ARG(1));
    JS_SetPropertyStr(ctx, msg, "type", JS_NewString(ctx, "call"));
    JS_SetPropertyStr(ctx, msg, "id", JS_NewInt32(ctx, id));
    JS_SetPropertyStr(ctx, msg, "target",
                      JS_NewString(ctx, !strcmp(kind, "call") ? "tool"
                                                            : "global"));
    JS_SetPropertyStr(ctx, msg, "name", JS_DupValue(ctx, PIM_ARG(2)));
    if (!JS_IsUndefined(PIM_ARG(3))) {
      JS_SetPropertyStr(ctx, msg, "args", JS_DupValue(ctx, PIM_ARG(3)));
    }
  } else if (is_output) {

    JSValue item = JS_NewObject(ctx);
    const char *sub = JS_ToCString(ctx, PIM_ARG(1));
    if (sub && !strcmp(sub, "image")) {
      JS_SetPropertyStr(ctx, item, "type", JS_NewString(ctx, "image"));
      JS_SetPropertyStr(ctx, item, "data", JS_DupValue(ctx, PIM_ARG(2)));
      if (!JS_IsUndefined(PIM_ARG(3))) {
        JS_SetPropertyStr(ctx, item, "mimeType", JS_DupValue(ctx, PIM_ARG(3)));
      }
    } else {
      int is_console = sub && !strcmp(sub, "console");
      JS_SetPropertyStr(ctx, item, "type", JS_NewString(ctx, "text"));
      JS_SetPropertyStr(ctx, item, "text", JS_DupValue(ctx, PIM_ARG(2)));
      if (is_console) {
        JS_SetPropertyStr(ctx, item, "console", JS_NewBool(ctx, 1));
      }
    }
    if (sub) {
      JS_FreeCString(ctx, sub);
    }
    JS_SetPropertyStr(ctx, msg, "type", JS_NewString(ctx, "output"));
    JS_SetPropertyStr(ctx, msg, "item", item);
  } else if (is_done) {

    int ok = JS_ToBool(ctx, PIM_ARG(1));
    JS_SetPropertyStr(ctx, msg, "type", JS_NewString(ctx, "done"));
    JS_SetPropertyStr(ctx, msg, "ok", JS_NewBool(ctx, ok));
    if (ok) {
      if (!JS_IsUndefined(PIM_ARG(2))) {
        JS_SetPropertyStr(ctx, msg, "value", JS_DupValue(ctx, PIM_ARG(2)));
      }
      if (!JS_IsUndefined(PIM_ARG(3))) {
        JS_SetPropertyStr(ctx, msg, "writes", JS_DupValue(ctx, PIM_ARG(3)));
      }
    } else if (!JS_IsUndefined(PIM_ARG(2))) {
      JS_SetPropertyStr(ctx, msg, "error", JS_DupValue(ctx, PIM_ARG(2)));
    }
  }
  JS_FreeCString(ctx, kind);
  JSValue text = JS_JSONStringify(ctx, msg, JS_UNDEFINED, JS_UNDEFINED);
  JS_FreeValue(ctx, msg);
  int failed = 0;
  if (JS_IsException(text)) {
    failed = 1;
  } else {
    size_t len;
    const char *s = JS_ToCStringLen(ctx, &len, text);
    if (!s) {
      failed = 1;
    } else if (vm_out_push(vm, s, len) < 0) {
      failed = 1;
    }
    if (s) {
      JS_FreeCString(ctx, s);
    }
    JS_FreeValue(ctx, text);
  }
  if (failed) {
    JSValue exc = JS_GetException(ctx);
    JS_FreeValue(ctx, exc);
    if (!atomic_load(&vm->interrupted)) {
      vm_post_crash(
        vm, "Error: codemode transport failed to deliver a message");
    }
  }

  if (is_done) {
    atomic_store(&vm->finished, 1);
  }
  return JS_UNDEFINED;
}

static void
vm_drain(JSContext *ctx, pim_codemode_vm_t *vm, JSValue api, JSValue stalled) {
  JSRuntime *rt = JS_GetRuntime(ctx);
  int jobs = 0;
  while (JS_IsJobPending(rt)) {
    JSContext *job_ctx = NULL;
    if (JS_ExecutePendingJob(rt, &job_ctx) < 0) {

      JSValue exc = JS_GetException(job_ctx ? job_ctx : ctx);
      char *text = vm_exception_text(ctx, exc);
      JS_FreeValue(ctx, exc);
      vm_post_crash(vm, text ? text : "Error: Promise job failed");
      free(text);
      return;
    }
    if (++jobs % PIM_VM_JOBS_PER_POLL == 0 && vm_should_interrupt(vm)) {
      vm_post_crash(vm, "Error: Execution interrupted");
      return;
    }
  }
  JSValue ret = JS_Call(ctx, stalled, api, 0, NULL);
  if (JS_IsException(ret)) {
    JSValue exc = JS_GetException(ctx);
    char *text = vm_exception_text(ctx, exc);
    JS_FreeValue(ctx, exc);
    vm_post_crash(vm, text ? text : "Error: stalled check failed");
    free(text);
  }
  JS_FreeValue(ctx, ret);
}

static pim_vm_result_t *
vm_wait_inbound(pim_codemode_vm_t *vm) {
  pthread_mutex_lock(&vm->mutex);
  while (!vm->in_head && !atomic_load(&vm->interrupted)) {
    pthread_cond_wait(&vm->inbound_cond, &vm->mutex);
  }
  pim_vm_result_t *r = vm->in_head;
  if (r) {
    vm->in_head = r->next;
    if (!vm->in_head) {
      vm->in_tail = NULL;
    }
  }
  pthread_mutex_unlock(&vm->mutex);
  return r;
}

static void
vm_free_result(pim_vm_result_t *r) {
  free(r->payload);
  free(r->properties);
  free(r);
}

static void *
pim_vm_main(void *opaque) {
  pim_codemode_vm_t *vm = opaque;
  sigset_t sigpipe;
  sigemptyset(&sigpipe);
  sigaddset(&sigpipe, SIGPIPE);
  (void)pthread_sigmask(SIG_BLOCK, &sigpipe, NULL);
  JSRuntime *rt = NULL;
  JSContext *ctx = NULL;
  JSValue api = JS_UNDEFINED;
  JSValue settle = JS_UNDEFINED;
  JSValue run_fn = JS_UNDEFINED;
  JSValue stalled = JS_UNDEFINED;
  JSValue bridge = JS_UNDEFINED;
  JSValue fn = JS_UNDEFINED;

  rt = JS_NewRuntime();
  if (!rt) {
    vm_post_crash(vm, "Error: quickjs: failed to create runtime");
    goto done;
  }
  if (vm->mem_limit >= 0) {
    JS_SetMemoryLimit(rt, (size_t)vm->mem_limit);
  }
  JS_SetMaxStackSize(rt, PIM_VM_STACK_LIMIT);
  JS_SetInterruptHandler(rt, pim_vm_interrupt, vm);
  ctx = JS_NewContext(rt);
  if (!ctx) {
    vm_post_crash(vm, "Error: quickjs: failed to create context");
    goto done;
  }
  JS_SetContextOpaque(ctx, vm);

  {
    JSValue prelude_fn =
      JS_Eval(ctx, vm->prelude, vm->prelude_len, "codemode-prelude.js",
              JS_EVAL_TYPE_GLOBAL);
    if (JS_IsException(prelude_fn)) {
      JSValue exc = JS_GetException(ctx);
      char *text = vm_exception_text(ctx, exc);
      JS_FreeValue(ctx, exc);
      vm_post_crash(vm, text ? text : "Error: quickjs: prelude eval failed");
      free(text);
      goto done;
    }
    bridge = JS_NewCFunction(ctx, pim_vm_bridge, "bridge", 4);
    JSValue args[4] = {
      bridge,
      JS_NewStringLen(ctx, vm->tools, vm->tools_len),
      JS_NewStringLen(ctx, vm->globals, vm->globals_len),
      JS_NewStringLen(ctx, vm->store, vm->store_len),
    };
    api = JS_Call(ctx, prelude_fn, JS_UNDEFINED, 4, args);
    JS_FreeValue(ctx, args[1]);
    JS_FreeValue(ctx, args[2]);
    JS_FreeValue(ctx, args[3]);
    JS_FreeValue(ctx, prelude_fn);
    if (JS_IsException(api)) {
      JSValue exc = JS_GetException(ctx);
      char *text = vm_exception_text(ctx, exc);
      JS_FreeValue(ctx, exc);
      vm_post_crash(vm, text ? text : "Error: quickjs: prelude init failed");
      free(text);
      goto done;
    }
    settle = JS_GetPropertyStr(ctx, api, "settle");
    run_fn = JS_GetPropertyStr(ctx, api, "run");
    stalled = JS_GetPropertyStr(ctx, api, "stalled");
  }

  {


    const char wrap_pre[] = "(async (tools, console) => {";
    const char wrap_post[] = "\n})";
    size_t src_len =
      sizeof(wrap_pre) - 1 + vm->code_len + sizeof(wrap_post);
    char *src = malloc(src_len);
    if (!src) {
      vm_post_crash(vm, "Error: quickjs: out of memory");
      goto done;
    }
    memcpy(src, wrap_pre, sizeof(wrap_pre) - 1);
    memcpy(src + sizeof(wrap_pre) - 1, vm->code, vm->code_len);
    memcpy(src + sizeof(wrap_pre) - 1 + vm->code_len, wrap_post,
           sizeof(wrap_post));
    fn = JS_Eval(ctx, src, src_len - 1, "codemode.js", JS_EVAL_TYPE_GLOBAL);
    free(src);
    if (JS_IsException(fn)) {

      JSValue exc = JS_GetException(ctx);
      char *error_json = vm_describe_exception(ctx, exc);
      JS_FreeValue(ctx, exc);
      vm_post_done_error(vm, ctx,
                         error_json ? error_json
                                    : "{\"name\":\"Error\",\"message\":"
                                      "\"script eval failed\"}");
      free(error_json);
      goto done;
    }
    JSValue ret = JS_Call(ctx, run_fn, api, 1, &fn);
    if (JS_IsException(ret)) {
      JSValue exc = JS_GetException(ctx);
      char *text = vm_exception_text(ctx, exc);
      JS_FreeValue(ctx, exc);
      vm_post_crash(vm, text ? text : "Error: script execution failed");
      free(text);
      JS_FreeValue(ctx, ret);
      goto done;
    }
    JS_FreeValue(ctx, ret);
    JS_FreeValue(ctx, fn);
    fn = JS_UNDEFINED;
  }


  for (;;) {
    vm_drain(ctx, vm, api, stalled);
    if (atomic_load(&vm->finished) || atomic_load(&vm->interrupted)) {
      break;
    }
    pim_vm_result_t *result = vm_wait_inbound(vm);
    if (!result) {
      break;
    }
    JSValue sargs[4] = {
      JS_NewInt32(ctx, result->id),
      JS_NewBool(ctx, result->ok),
      result->payload ? JS_NewStringLen(ctx, result->payload, result->len)
                      : JS_UNDEFINED,
      result->properties
        ? JS_NewStringLen(ctx, result->properties, result->properties_len)
        : JS_UNDEFINED,
    };
    JSValue sret = JS_Call(ctx, settle, api, 4, sargs);
    if (JS_IsException(sret)) {
      JSValue exc = JS_GetException(ctx);
      char *text = vm_exception_text(ctx, exc);
      JS_FreeValue(ctx, exc);
      vm_post_crash(vm, text ? text : "Error: result delivery failed");
      free(text);
      JS_FreeValue(ctx, sret);
      JS_FreeValue(ctx, sargs[2]);
      JS_FreeValue(ctx, sargs[3]);
      vm_free_result(result);
      break;
    }
    JS_FreeValue(ctx, sret);
    JS_FreeValue(ctx, sargs[2]);
    JS_FreeValue(ctx, sargs[3]);
    vm_free_result(result);
  }

done:
  if (ctx) {
    JS_FreeValue(ctx, fn);
    JS_FreeValue(ctx, settle);
    JS_FreeValue(ctx, run_fn);
    JS_FreeValue(ctx, stalled);
    JS_FreeValue(ctx, api);
    JS_FreeValue(ctx, bridge);
    JS_FreeContext(ctx);
  }
  if (rt) {
    JS_FreeRuntime(rt);
  }
  free(vm->code);
  free(vm->prelude);
  free(vm->tools);
  free(vm->globals);
  free(vm->store);

  close(vm->wake_fd);
  return NULL;
}

static char *
vm_dup_bytes(moonbit_bytes_t bytes, size_t *len_out) {
  int32_t len = Moonbit_array_length(bytes);
  char *out = malloc((size_t)len + 1);
  if (!out) {
    *len_out = 0;
    return NULL;
  }
  memcpy(out, bytes, (size_t)len);
  out[len] = '\0';
  *len_out = (size_t)len;
  return out;
}

static int
vm_prepare_pipe_fd(int fd) {
  int fd_flags = fcntl(fd, F_GETFD);
  if (fd_flags < 0 || fcntl(fd, F_SETFD, fd_flags | FD_CLOEXEC) < 0) {
    return -1;
  }
  int status_flags = fcntl(fd, F_GETFL);
  if (status_flags < 0 ||
      fcntl(fd, F_SETFL, status_flags | O_NONBLOCK) < 0) {
    return -1;
  }
  return 0;
}

static int
vm_open_pipe(int fds[2]) {
  if (pipe(fds) < 0) {
    return -1;
  }
  if (vm_prepare_pipe_fd(fds[0]) < 0 || vm_prepare_pipe_fd(fds[1]) < 0) {
    int saved = errno;
    close(fds[0]);
    close(fds[1]);
    errno = saved;
    return -1;
  }
  return 0;
}

MOONBIT_FFI_EXPORT
void *
pim_codemode_vm_spawn(
  moonbit_bytes_t code,
  moonbit_bytes_t prelude,
  moonbit_bytes_t tools,
  moonbit_bytes_t globals,
  moonbit_bytes_t store,
  int64_t mem_limit,
  int64_t interrupt_budget,
  int32_t *rescode
) {
  *rescode = 0;
  pim_codemode_vm_t *vm = calloc(1, sizeof(*vm));
  if (!vm) {
    *rescode = ENOMEM;
    return NULL;
  }
  vm->read_fd = -1;
  vm->wake_fd = -1;
  vm->interrupt_budget = interrupt_budget;
  vm->code = vm_dup_bytes(code, &vm->code_len);
  vm->prelude = vm_dup_bytes(prelude, &vm->prelude_len);
  vm->tools = vm_dup_bytes(tools, &vm->tools_len);
  vm->globals = vm_dup_bytes(globals, &vm->globals_len);
  vm->store = vm_dup_bytes(store, &vm->store_len);
  vm->mem_limit = mem_limit;
  int fds[2];
  if (vm_open_pipe(fds) < 0) {
    *rescode = errno;
    goto fail;
  }
  vm->read_fd = fds[0];
  vm->wake_fd = fds[1];
  if (!vm->code || !vm->prelude || !vm->tools || !vm->globals || !vm->store) {
    *rescode = ENOMEM;
    goto fail;
  }
  int mutex_ok = pthread_mutex_init(&vm->mutex, NULL) == 0;
  int inbound_ok =
    mutex_ok && pthread_cond_init(&vm->inbound_cond, NULL) == 0;
  int outbound_ok =
    inbound_ok && pthread_cond_init(&vm->outbound_cond, NULL) == 0;
  if (!outbound_ok) {
    *rescode = EAGAIN;
    if (inbound_ok) {
      pthread_cond_destroy(&vm->inbound_cond);
    }
    if (mutex_ok) {
      pthread_mutex_destroy(&vm->mutex);
    }
    goto fail;
  }
  if (pthread_create(&vm->thread, NULL, pim_vm_main, vm) != 0) {
    *rescode = EAGAIN;
    pthread_cond_destroy(&vm->outbound_cond);
    pthread_cond_destroy(&vm->inbound_cond);
    pthread_mutex_destroy(&vm->mutex);
    goto fail;
  }
  return vm;

fail:
  if (vm->read_fd >= 0) {
    close(vm->read_fd);
  }
  if (vm->wake_fd >= 0) {
    close(vm->wake_fd);
  }
  free(vm->code);
  free(vm->prelude);
  free(vm->tools);
  free(vm->globals);
  free(vm->store);
  free(vm);
  return NULL;
}

MOONBIT_FFI_EXPORT
int32_t
pim_codemode_vm_read_fd(pim_codemode_vm_t *vm) {
  return vm ? vm->read_fd : -1;
}

static int
vm_copy_optional_bytes(
  moonbit_bytes_t bytes,
  int32_t present,
  char **out,
  size_t *len_out
) {
  *out = NULL;
  *len_out = 0;
  if (!present) {
    return 0;
  }
  size_t len = (size_t)Moonbit_array_length(bytes);
  char *copy = malloc(len + 1);
  if (!copy) {
    return -1;
  }
  memcpy(copy, bytes, len);
  copy[len] = '\0';
  *out = copy;
  *len_out = len;
  return 0;
}

MOONBIT_FFI_EXPORT
void
pim_codemode_vm_post(
  pim_codemode_vm_t *vm,
  int32_t id,
  int32_t ok,
  moonbit_bytes_t payload,
  int32_t has_payload,
  moonbit_bytes_t properties,
  int32_t has_properties
) {
  if (!vm) {
    return;
  }
  pim_vm_result_t *r = calloc(1, sizeof(*r));
  if (!r) {
    return;
  }
  r->id = id;
  r->ok = ok;
  if (vm_copy_optional_bytes(payload, has_payload, &r->payload, &r->len) < 0 ||
      vm_copy_optional_bytes(
        properties,
        has_properties,
        &r->properties,
        &r->properties_len
      ) < 0) {
    vm_free_result(r);
    return;
  }
  pthread_mutex_lock(&vm->mutex);
  if (atomic_load(&vm->finished) || atomic_load(&vm->interrupted)) {
    pthread_mutex_unlock(&vm->mutex);
    vm_free_result(r);
    return;
  }
  if (vm->in_tail) {
    vm->in_tail->next = r;
  } else {
    vm->in_head = r;
  }
  vm->in_tail = r;
  pthread_cond_signal(&vm->inbound_cond);
  pthread_mutex_unlock(&vm->mutex);
}

MOONBIT_FFI_EXPORT
moonbit_bytes_t
pim_codemode_vm_next_message(pim_codemode_vm_t *vm) {
  if (!vm) {
    return moonbit_make_bytes(0, 0);
  }
  pthread_mutex_lock(&vm->mutex);
  pim_vm_msg_t *msg = vm->out_head;
  if (msg) {
    vm->out_head = msg->next;
    if (!vm->out_head) {
      vm->out_tail = NULL;
    }
    vm->out_bytes -= msg->len;
    vm->out_messages--;
    pthread_cond_signal(&vm->outbound_cond);
  }
  pthread_mutex_unlock(&vm->mutex);
  if (!msg) {
    return moonbit_make_bytes(0, 0);
  }
  moonbit_bytes_t bytes = moonbit_make_bytes((int32_t)msg->len, 0);
  memcpy(bytes, msg->data, msg->len);
  free(msg);
  return bytes;
}

MOONBIT_FFI_EXPORT
void
pim_codemode_vm_stop(pim_codemode_vm_t *vm) {
  if (!vm) {
    return;
  }
  atomic_store(&vm->interrupted, 1);
  pthread_mutex_lock(&vm->mutex);
  pthread_cond_broadcast(&vm->inbound_cond);
  pthread_cond_broadcast(&vm->outbound_cond);
  pthread_mutex_unlock(&vm->mutex);
  pthread_join(vm->thread, NULL);
  while (vm->out_head) {
    pim_vm_msg_t *next = vm->out_head->next;
    free(vm->out_head);
    vm->out_head = next;
  }
  while (vm->in_head) {
    pim_vm_result_t *next = vm->in_head->next;
    vm_free_result(vm->in_head);
    vm->in_head = next;
  }
  pthread_cond_destroy(&vm->outbound_cond);
  pthread_cond_destroy(&vm->inbound_cond);
  pthread_mutex_destroy(&vm->mutex);
  free(vm);
}

#endif
