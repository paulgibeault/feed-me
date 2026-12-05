// Injected by the Feed Me app at document start, main frame only. The page checks window.native.caps and
// falls back to plain web behaviour for anything missing. __INFO__ is replaced by the app.
(() => {
  if (window.native) return;
  const handler = window.webkit.messageHandlers.feedme;
  const listeners = {};
  window.native = Object.freeze({
    ...__INFO__,
    // resolves with the app's answer, rejects with its error message
    call: (method, args = {}) => handler.postMessage({ method, args }),
    on(event, fn) { (listeners[event] ||= []).push(fn); },
    _emit(event, data) {
      for (const fn of listeners[event] || []) { try { fn(data); } catch (e) { console.error(e); } }
    },
  });
})();
