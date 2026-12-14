///|
#external
priv type JsTimer

///|
extern "js" fn set_timeout(callback : () -> Unit, ms : Int32) -> JsTimer =
  #| (callback, ms) => setTimeout(callback, ms)

///|
extern "js" fn clear_timeout(timer : JsTimer) -> Unit =
  #| (timer) => clearTimeout(timer)
