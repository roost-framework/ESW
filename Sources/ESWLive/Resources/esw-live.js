import { Idiomorph } from "./idiomorph.js";
import { applyRenderPatch, renderHTML } from "./live-render.js";

// Copies of this module loaded from different URLs, such as the page's own script and a
// hooks file that imports it from another path, share one set of clients and hooks.
const shared = globalThis.__eswLive ??= {
  clients: new WeakMap(), hooks: new Map(), started: false,
  // For each page id: the positions of the roots that changed the URL, and the scroll position.
  patched: new Map(), scrolls: new Map(),
};
const clients = shared.clients;
const reloadKey = "esw:live-reload";
// The event that carries a new URL to the view's handleParams.
const paramsEvent = "esw:params";
// Hook definitions by name, which registerHooks fills.
const hookDefinitions = shared.hooks;

/** One live root, one ordered event queue, and one revisioned render cache. */
export class LiveClient {
  constructor(root) {
    this.root = root;
    clients.set(root, this);
    this.revision = null;
    // The revision of the last navigation followed, so that an update and its reply navigate once.
    this.navigated = -1;
    this.statics = null;
    this.dynamics = [];
    this.keyed = Object.create(null);
    this.queue = [];
    this.dirty = new WeakMap();
    // For each form, the names of the fields its user has changed or submitted.
    this.used = new WeakMap();
    this.editVersion = 0;
    this.timers = new Map();
    // When each esw-throttle element last sent an event.
    this.sent = new WeakMap();
    // Elements that show an event in progress: how many events, their classes, and what to restore.
    this.loading = new Map();
    // Elements with a hook: its name, instance, the element as the server last rendered it, and whether that changed.
    this.hooks = new Map();
    this.disposed = false;
    this.sending = false;
    this.pending = null;
    this.streamURL = this.localURL(root.dataset.eswStream);
    this.eventURL = this.localURL(root.dataset.eswEvent);
    this.handlers = {
      click: event => this.click(event),
      input: event => this.input(event),
      change: event => this.input(event),
      submit: event => this.submit(event),
      keydown: event => this.key(event),
      keyup: event => this.key(event),
      focusin: event => this.focus(event, "esw-focus"),
      focusout: event => this.focus(event, "esw-blur"),
      reset: event => {
        if (event.target instanceof HTMLFormElement && event.target.closest("[data-esw-live]") === this.root) {
          event.preventDefault();
          this.resetForm(event.target);
        }
      },
    };
    for (const [name, handler] of Object.entries(this.handlers)) root.addEventListener(name, handler);
    this.offline = () => {
      if (this.expired) return;
      this.source?.close();
      this.source = null; // Ignore queued callbacks from the stream we closed.
      this.request?.abort();
      clearTimeout(this.retryTimer);
      this.status("disconnected");
    };
    this.online = () => this.resync();
    // Back and forward to a URL of this page: the view gets the URL, the page stays. Only a
    // root that changed the URL itself takes part, so a side panel on the same page is left alone.
    this.location = here();
    // A page that comes back with back or forward remembers which of its roots changed the URL.
    this.navigates = shared.patched.get(shared.page)?.has(rootPosition(root)) ?? false;
    this.popstate = () => {
      if (this.detached() || !this.navigates || this.disposed || this.expired) return;
      if (here() === this.location) return; // Only the fragment changed.
      this.location = here();
      this.push(paramsEvent, { url: [this.location] });
    };
    window.addEventListener("offline", this.offline);
    window.addEventListener("online", this.online);
    window.addEventListener("popstate", this.popstate);
    this.windowKey = event => this.key(event, true);
    window.addEventListener("keydown", this.windowKey);
    window.addEventListener("keyup", this.windowKey);
    this.clickAway = event => this.away(event);
    document.addEventListener("click", this.clickAway);
    this.connect();
    this.syncHooks();
  }

  localURL(value) {
    const url = new URL(value, location.href);
    if (url.origin !== location.origin) throw new Error("Live endpoints must be same-origin");
    return url.href;
  }

  status(value) {
    if (value === "expired") {
      this.expired = true;
      for (const item of this.queue) this.finishLoading(item.loading);
      this.source?.close();
      this.request?.abort();
      clearTimeout(this.retryTimer);
      for (const timer of this.timers.values()) clearTimeout(timer);
      this.timers.clear();
      this.queue.length = 0;
      this.pending = null;
      this.root.setAttribute("aria-busy", "false");
    }
    this.root.dataset.eswState = value;
    this.root.dispatchEvent(new CustomEvent("esw:status", { detail: { state: value } }));
    if (value === "expired") reloadExpired();
  }

  /** Whether a control inside this root holds an edit the server has not acknowledged. */
  hasUnsentEdits() {
    return [...this.root.querySelectorAll("*")].some(element => this.dirty.has(element));
  }

  connect() {
    if (this.disposed || this.expired) return;
    clearTimeout(this.retryTimer);
    this.source?.close();
    if (!navigator.onLine) { this.status("disconnected"); return; }
    this.status("connecting");
    const source = new EventSource(this.streamURL);
    this.source = source;
    source.addEventListener("update", event => {
      if (source !== this.source || this.disposed || this.expired) return;
      try {
        if (this.apply(JSON.parse(event.data))) {
          this.resyncDelay = 250;
          this.status("connected");
          this.drain();
        }
      } catch (error) { this.fail(error); this.resync(); }
    });
    source.onerror = () => {
      if (source === this.source && !this.disposed && !this.expired) {
        this.status(source.readyState === EventSource.CLOSED ? "expired" : "disconnected");
      }
    };
  }

  resync() {
    if (this.disposed || this.expired) return;
    this.source?.close();
    this.source = null;
    this.status("resyncing");
    clearTimeout(this.retryTimer);
    this.resyncDelay = Math.min((this.resyncDelay ?? 125) * 2, 5000);
    this.retryTimer = setTimeout(() => this.connect(), this.resyncDelay);
  }

  apply(update) {
    if (!Number.isSafeInteger(update.revision) || update.revision < 0 || !update.render) throw new Error("Invalid live update");
    const snapshot = update.baseRevision == null;
    const acknowledged = this.pending && this.pending.event.id === update.eventID
      ? this.acknowledge(this.pending) : false;
    if (this.revision != null && update.revision <= this.revision) {
      // A reconnect may have already cached the result while protecting dirty
      // fields. Reconcile that CURRENT render when its acknowledgement arrives.
      if (acknowledged) this.morph(this.statics, this.dynamics);
      // The reply to a retried event may come after a snapshot that skipped its navigation.
      this.follow(update);
      return true;
    }
    if (!snapshot && update.baseRevision !== this.revision) { this.resync(); return false; }
    const patch = update.render;
    const { statics, dynamics, keyed } = applyRenderPatch(this, patch);
    if (acknowledged || patch.statics || Object.keys(patch.dynamics ?? {}).length || Object.keys(patch.keyed ?? {}).length) this.morph(statics, dynamics, keyed);
    this.statics = statics;
    this.dynamics = dynamics;
    this.keyed = keyed;
    this.revision = update.revision;
    this.root.dataset.eswRevision = String(this.revision);
    if (typeof update.title === "string" && document.title !== update.title) document.title = update.title;
    this.root.dispatchEvent(new CustomEvent("esw:update", { detail: update }));
    this.follow(update);
    return true;
  }

  follow(update) {
    if (!update.navigation || update.revision <= this.navigated) return;
    this.navigated = update.revision;
    this.navigate(update.navigation);
  }

  /** Changes the URL as the server asks: patch and replace keep the page, redirect loads the URL. */
  navigate({ kind, url }) {
    const target = new URL(url, location.href);
    if (target.origin !== location.origin) { this.fail(new Error("Live navigation must stay on this site")); return; }
    if (kind === "redirect") location.assign(target.href);
    else if (kind === "navigate") visit(target.href);
    else if (kind === "patch" || kind === "replace") this.patch(target.href, kind === "replace");
  }

  patch(url, replace) {
    history[replace ? "replaceState" : "pushState"]({ eswPage: shared.page }, "", url);
    this.location = here();
    shared.path = here();
    this.navigates = true;
    if (!shared.patched.has(shared.page)) shared.patched.set(shared.page, new Set());
    shared.patched.get(shared.page).add(rootPosition(this.root));
  }

  morph(statics, dynamics, keyed = this.keyed) {
    const html = renderHTML({ statics, dynamics, keyed });
    Idiomorph.morph(this.root, html, {
      morphStyle: "innerHTML", restoreFocus: true, ignoreActiveValue: false,
      callbacks: {
        beforeNodeMorphed: (oldNode, newNode) => {
          if (oldNode instanceof Element && oldNode.hasAttribute("esw-ignore")) return false;
          // showModal() owns the top layer and focus. Preserve its open attribute
          // on the same dialog while still updating the form and its errors.
          if (oldNode.localName === "dialog" && oldNode.open && newNode?.localName === "dialog"
              && oldNode.id === newNode.id && CSS.supports("selector(:modal)") && oldNode.matches(":modal")) {
            newNode.open = true;
          }
          // A hook is updated when the server renders its element differently, not when it draws.
          const hook = this.hooks.get(oldNode);
          if (hook && newNode instanceof Element && newNode.outerHTML !== hook.html) { hook.html = newNode.outerHTML; hook.changed = true; }
          // An event in progress keeps its look; the new content comes back when it completes.
          const loading = this.loading.get(oldNode);
          if (loading && newNode instanceof Element) {
            for (const name of loading.classes) newNode.classList.add(name);
            if (loading.restore) loading.restore = this.disable(newNode, oldNode.getAttribute("esw-disable-with"));
          }
          // A field whose value the server replaces starts over as unused.
          if (oldNode.form && oldNode.name && !this.dirty.has(oldNode) && newNode.constructor === oldNode.constructor
              && this.held(oldNode) !== this.held(newNode)) this.used.get(oldNode.form)?.delete(oldNode.name);
          if (this.dirty.has(oldNode) && "value" in oldNode) {
            if (oldNode instanceof HTMLInputElement && oldNode.type === "file") return false;
            newNode.value = oldNode.value;
            if (oldNode instanceof HTMLInputElement) {
              newNode.setAttribute("value", oldNode.value);
              newNode.checked = oldNode.checked;
              newNode.toggleAttribute("checked", oldNode.checked);
            } else if (oldNode instanceof HTMLTextAreaElement) newNode.textContent = oldNode.value;
            else if (oldNode instanceof HTMLSelectElement) {
              for (const option of newNode.options) {
                const selected = [...oldNode.selectedOptions].some(old => old.value === option.value);
                option.selected = selected;
                option.toggleAttribute("selected", selected);
              }
            }
          }
          return true;
        },
      },
    });
    this.syncHooks();
  }

  acknowledge(item) {
    let changed = false;
    for (const [element, version] of item.edits) {
      if (this.dirty.get(element) === version) { this.dirty.delete(element); changed = true; }
    }
    return changed;
  }

  binding(target, attribute) {
    const element = target instanceof Element ? target.closest(`[${attribute}]`) : null;
    return element && this.root.contains(element) && element.closest("[data-esw-live]") === this.root ? element : null;
  }

  click(event) {
    if (event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
    const link = this.binding(event.target, "esw-patch");
    if (link instanceof HTMLAnchorElement && link.href) {
      const target = new URL(link.href);
      if (target.origin !== location.origin) return;
      event.preventDefault();
      if (!confirmed(link)) return;
      this.patch(target.href, link.getAttribute("esw-patch") === "replace");
      this.push(paramsEvent, { url: [this.location] });
      return;
    }
    const element = this.binding(event.target, "esw-click");
    if (!element || element.disabled) return;
    event.preventDefault();
    if (!confirmed(element) || this.throttled(element)) return;
    this.push(element.getAttribute("esw-click"), this.bindingValues(element), [], [], [[element, "esw-click-loading"]]);
  }

  /** The esw-value-* attributes of a binding, as event values. */
  bindingValues(element) {
    const values = Object.create(null);
    for (const attribute of element.attributes) {
      if (attribute.name.startsWith("esw-value-")) values[attribute.name.slice(10)] = [attribute.value];
    }
    return values;
  }

  /** esw-click-away: a click anywhere outside a visible element sends its event. */
  away(event) {
    if (this.detached() || this.disposed || this.expired) return;
    for (const element of this.root.querySelectorAll("[esw-click-away]")) {
      if (element.closest("[data-esw-live]") !== this.root || element.contains(event.target)) continue;
      if (!element.getClientRects().length || this.throttled(element)) continue;
      this.push(element.getAttribute("esw-click-away"), this.bindingValues(element), [], [], [[element, "esw-click-away-loading"]]);
    }
  }

  /** A root removed without dispose, as when an outer render drops it, stops listening to the window. */
  detached() {
    if (this.root.isConnected || this.disposed) return false;
    this.dispose();
    return true;
  }

  /** esw-keydown / esw-keyup on an element or one of its children, and esw-window-keydown / -keyup anywhere. */
  key(event, onWindow = false) {
    if (this.detached()) return;
    // Autofill sends key events without a key, and an input method composes text with keys.
    if (this.disposed || this.expired || typeof event.key !== "string" || event.isComposing) return;
    const attribute = onWindow ? `esw-window-${event.type}` : `esw-${event.type}`;
    const elements = onWindow
      ? [...this.root.querySelectorAll(`[${attribute}]`)].filter(element => element.closest("[data-esw-live]") === this.root)
      : [this.binding(event.target, attribute)].filter(Boolean);
    for (const element of elements) {
      const wanted = element.getAttribute("esw-key");
      if (wanted != null && wanted.toLowerCase() !== String(event.key).toLowerCase()) continue;
      if (this.throttled(element)) continue;
      const values = this.bindingValues(element);
      values.key = [event.key];
      if (element.contains(event.target) && isControl(event.target)) values.value = [event.target.value];
      this.push(element.getAttribute(attribute), values, [], [], [[element, `${attribute}-loading`]]);
    }
  }

  focus(event, attribute) {
    if (this.disposed || this.expired) return;
    const element = this.binding(event.target, attribute);
    if (!element || this.throttled(element)) return;
    const values = this.bindingValues(element);
    if (isControl(event.target)) values.value = [event.target.value];
    this.push(element.getAttribute(attribute), values, [], [], [[element, `${attribute}-loading`]]);
  }

  /** Whether an esw-throttle element sent an event less than its interval ago; the first one always goes. */
  throttled(element) {
    if (!element.hasAttribute("esw-throttle")) return false;
    const parsed = Number(element.getAttribute("esw-throttle"));
    const interval = Number.isFinite(parsed) ? Math.max(0, Math.min(5000, parsed)) : 0;
    const now = performance.now();
    if (this.sent.has(element) && now - this.sent.get(element) < interval) return true;
    this.sent.set(element, now);
    return false;
  }

  /** Shows an event in progress: adds each class, and disables the esw-disable-with elements with their text. */
  startLoading(entries) {
    for (const [element, name] of entries) {
      const state = this.loading.get(element) ?? { count: 0, classes: new Set(), restore: null };
      state.count++;
      if (name) { state.classes.add(name); element.classList.add(name); }
      if (!state.restore && element.hasAttribute("esw-disable-with")) state.restore = this.disable(element, element.getAttribute("esw-disable-with"));
      this.loading.set(element, state);
    }
  }

  finishLoading(entries = []) {
    for (const [element] of entries) {
      const state = this.loading.get(element);
      if (!state || --state.count > 0) continue;
      this.loading.delete(element);
      for (const name of state.classes) element.classList.remove(name);
      if (!element.classList.length) element.removeAttribute("class");
      if (state.restore) {
        element.disabled = state.restore.disabled;
        // The label is the element's own rendered markup, such as an icon, never event data.
        if (element instanceof HTMLInputElement) element.value = state.restore.label;
        else element.innerHTML = state.restore.label;
      }
    }
  }

  /** Disables an element and shows `text` in it. Returns what to restore. */
  disable(element, text) {
    const input = element instanceof HTMLInputElement;
    const restore = { disabled: element.disabled, label: input ? element.value : element.innerHTML };
    element.disabled = true;
    if (input) { element.value = text; element.setAttribute("value", text); } else element.textContent = text;
    return restore;
  }

  /** Mounts, updates and destroys the hooks of this root's elements. */
  syncHooks() {
    if (this.disposed) return;
    for (const [element, hook] of this.hooks) {
      if (this.root.contains(element) && element.getAttribute("esw-hook") === hook.name) continue;
      this.hooks.delete(element);
      this.callHook(hook.instance, "destroyed");
    }
    for (const element of this.root.querySelectorAll("[esw-hook]")) {
      if (element.closest("[data-esw-live]") !== this.root) continue;
      const hook = this.hooks.get(element);
      if (hook) {
        if (!hook.changed) continue;
        hook.changed = false;
        this.callHook(hook.instance, "updated");
        continue;
      }
      const name = element.getAttribute("esw-hook");
      const definition = hookDefinitions.get(name);
      if (!definition) continue;
      const client = this;
      const instance = Object.assign(Object.create(definition), {
        el: element,
        pushEvent(event, values = {}) {
          const normalized = Object.create(null);
          for (const [key, value] of Object.entries(values)) normalized[key] = (Array.isArray(value) ? value : [value]).map(String);
          client.push(event, normalized);
        },
      });
      this.hooks.set(element, { name, instance, html: element.outerHTML, changed: false });
      this.callHook(instance, "mounted");
    }
  }

  callHook(instance, callback) {
    try { instance[callback]?.call(instance); } catch (error) { this.fail(error); }
  }

  input(event) {
    const target = event.target;
    if (!(target instanceof Element) || target.closest("[data-esw-live]") !== this.root) return;
    this.dirty.set(target, ++this.editVersion);
    if (target.form && target.name) this.usedNames(target.form).add(target.name);
    const element = this.binding(target, "esw-change");
    if (!element) return;
    clearTimeout(this.timers.get(element));
    const parsed = Number(element.getAttribute("esw-debounce") ?? 150);
    const delay = Number.isFinite(parsed) ? Math.max(0, Math.min(5000, parsed)) : 150;
    this.timers.set(element, setTimeout(() => {
      this.timers.delete(element);
      this.formEvent(element, element.getAttribute("esw-change"));
    }, delay));
  }

  submit(event) {
    const form = this.binding(event.target, "esw-submit");
    if (!(form instanceof HTMLFormElement)) return;
    event.preventDefault();
    if (!confirmed(event.submitter?.hasAttribute("esw-confirm") ? event.submitter : form)) return;
    clearTimeout(this.timers.get(form));
    this.timers.delete(form);
    for (const name of this.editable(form)) this.usedNames(form).add(name);
    const loading = [[form, "esw-submit-loading"],
      ...this.fields(form).filter(field => field.hasAttribute("esw-disable-with")).map(field => [field, null])];
    this.formEvent(form, form.getAttribute("esw-submit"), event.submitter, loading);
  }

  formEvent(element, name, submitter, loading = [[element, "esw-change-loading"]]) {
    const form = element instanceof HTMLFormElement ? element : element.form;
    const values = Object.create(null);
    // A legitimate field named "elements" can shadow form.elements.
    const fields = form ? this.fields(form) : [element];
    const data = form ? new FormData(form, submitter) : [[element.name, element.value]];
    for (const [key, value] of data) {
      if (typeof value !== "string") { this.fail(new Error("Live file uploads are not supported")); return; }
      (values[key] ??= []).push(value);
    }
    const edits = fields.filter(field => this.dirty.has(field)).map(field => [field, this.dirty.get(field)]);
    // Lets the server keep validation errors off the fields nobody has filled in yet.
    const unused = form ? this.editable(form).filter(field => !this.usedNames(form).has(field)) : [];
    this.push(name, values, edits, unused, loading);
  }

  fields(form) {
    return [...Object.getOwnPropertyDescriptor(HTMLFormElement.prototype, "elements").get.call(form)];
  }

  /** Names of the controls a user fills in: no hidden fields and no buttons. */
  editable(form) {
    const controls = this.fields(form).filter(field => field.name && field.matches("input, select, textarea")
      && !["hidden", "submit", "button", "reset", "image"].includes(field.type));
    return [...new Set(controls.map(field => field.name))];
  }

  usedNames(form) {
    if (!this.used.has(form)) this.used.set(form, new Set());
    return this.used.get(form);
  }

  /** What a control holds, as one comparable string. */
  held(control) {
    if (control instanceof HTMLSelectElement) return [...control.selectedOptions].map(option => option.value).join("\n");
    return control.type === "checkbox" || control.type === "radio" ? String(control.checked) : control.value;
  }

  /** Discard unsubmitted edits and restore the latest committed server values. */
  resetForm(form) {
    if (form.closest("[data-esw-live]") !== this.root) return;
    this.used.delete(form);
    for (const element of [form, ...this.fields(form)]) {
      this.dirty.delete(element);
      clearTimeout(this.timers.get(element));
      this.timers.delete(element);
    }
    if (this.statics) this.morph(this.statics, this.dynamics);
  }

  push(name, values = {}, edits = [], unused = [], loading = []) {
    if (this.disposed || this.expired || this.queue.length >= 64) { this.fail(new Error("Live event queue is full or closed; expired views require a reload")); return; }
    this.queue.push({ event: { id: crypto.randomUUID(), name, values, ...(unused.length ? { unused } : {}) }, edits, loading });
    this.startLoading(loading);
    this.root.setAttribute("aria-busy", "true");
    this.drain();
  }

  async drain() {
    if (this.sending || this.disposed || this.root.dataset.eswState !== "connected") return;
    this.sending = true;
    try {
      while (this.queue.length && !this.disposed && this.root.dataset.eswState === "connected") {
        const item = this.queue[0];
        this.pending = item;
        item.event.baseRevision ??= this.revision;
        let response, reply;
        // A half-open POST can otherwise block every subsequent event, even
        // after the stream has reconnected. Retry the original ID and revision.
        const request = this.request = new AbortController();
        const timeout = setTimeout(() => request.abort(), 15_000);
        try {
          response = await fetch(this.eventURL, {
            method: "POST", credentials: "same-origin",
            signal: request.signal,
            headers: { "Content-Type": "application/json", "X-CSRF-Token": this.root.dataset.eswCsrf },
            body: JSON.stringify(item.event),
          });
          try { reply = await response.json(); }
          catch (error) {
            if (response.ok || request.signal.aborted) throw error;
            // Middleware may return an HTML error before the adapter runs.
            reply = { error: `Live event failed (${response.status})` };
          }
        } catch (error) {
          if (this.disposed || this.expired || this.root.dataset.eswState === "disconnected") break;
          // Keep the same event ID: the server may already have committed it.
          this.fail(error);
          this.status("retrying");
          clearTimeout(this.retryTimer);
          this.retryTimer = setTimeout(() => this.resync(), 1000);
          break;
        } finally {
          clearTimeout(timeout);
          this.request = null;
        }
        if (this.disposed || this.expired) break;
        if (response.ok) {
          try { if (!this.apply(reply)) break; }
          catch (error) { this.fail(error); this.resync(); break; }
        } else {
          this.fail(new Error(reply.error ?? `Live event failed (${response.status})`));
          if (response.status === 401 || response.status === 403 || response.status === 404) {
            this.source?.close();
            this.status("expired");
          } else this.resync(); // Rejected handlers may have consumed a revision.
        }
        this.finishLoading(this.queue.shift()?.loading);
        this.pending = null;
      }
    } finally {
      this.sending = false;
      this.root.setAttribute("aria-busy", String(this.queue.length > 0));
    }
  }

  fail(error) { this.root.dispatchEvent(new CustomEvent("esw:error", { detail: { message: error.message } })); }

  dispose() {
    this.disposed = true;
    this.source?.close();
    this.request?.abort();
    clearTimeout(this.retryTimer);
    for (const timer of this.timers.values()) clearTimeout(timer);
    this.timers.clear();
    for (const [name, handler] of Object.entries(this.handlers)) this.root.removeEventListener(name, handler);
    window.removeEventListener("offline", this.offline);
    window.removeEventListener("online", this.online);
    window.removeEventListener("popstate", this.popstate);
    window.removeEventListener("keydown", this.windowKey);
    window.removeEventListener("keyup", this.windowKey);
    document.removeEventListener("click", this.clickAway);
    for (const item of this.queue) this.finishLoading(item.loading);
    this.queue.length = 0;
    for (const hook of this.hooks.values()) this.callHook(hook.instance, "destroyed");
    this.hooks.clear();
    this.status("closed");
  }
}

/**
 * Reloads the page once its expired live roots can be remounted safely: never
 * over unsent edits in any root, while hidden, within 10 seconds of the previous
 * automatic reload (remembered in sessionStorage; without it, never), or when a
 * cancelable `esw:reload` event on an expired root is prevented.
 */
function here() { return location.pathname + location.search; }

function isControl(element) { return element instanceof Element && element.matches("input, select, textarea"); }

/** Whether the user accepts the element's esw-confirm question; true without one. */
function confirmed(element) {
  const question = element.getAttribute("esw-confirm");
  return question == null || window.confirm(question);
}

/** Where a root stands among the page's live roots, the same each time the page is served. */
function rootPosition(root) { return [...document.querySelectorAll("[data-esw-live]")].indexOf(root); }

/** Closes the page's live views, as before a swap. */
function closeViews() {
  for (const root of document.querySelectorAll("[data-esw-live]")) clients.get(root)?.dispose();
  shared.closed = true;
}

/** The head's stylesheets and scripts: a page that needs others loads in full. */
function headAssets(page) {
  return [...page.head.querySelectorAll('link[rel~="stylesheet"][href], script[src]')]
    .map(element => element.getAttribute("href") ?? element.getAttribute("src")).sort().join("\n");
}

/**
 * Opens a page of this site without a full load, like Phoenix's live navigation: fetches
 * it, closes this page's live views, swaps in its <body>, title and head styles, and
 * connects its live views. A page without a live view, with other stylesheets or head
 * scripts, or that fails to load, loads in full instead. `mode` is "push" or "replace"
 * for a new history entry, or "none" when going back or forward to `page`.
 */
async function visit(url, mode = "push", page = null) {
  const target = new URL(url, location.href);
  const full = () => {
    if (mode === "replace") location.replace(target.href);
    else if (mode === "none") location.reload();
    else location.assign(target.href);
  };
  if (target.origin !== location.origin) { full(); return false; }
  shared.request?.abort();
  const request = shared.request = new AbortController();
  window.dispatchEvent(new CustomEvent("esw:page-loading-start", { detail: { url: target.href } }));
  let html, final;
  try {
    const response = await fetch(target.href, { credentials: "same-origin", signal: request.signal, headers: { Accept: "text/html" } });
    final = new URL(response.url || target.href);
    if (!response.ok || final.origin !== location.origin || !/text\/html/i.test(response.headers.get("Content-Type") ?? "")) throw new Error("Not a page");
    html = await response.text();
  } catch (error) {
    if (request.signal.aborted) return false;
    full();
    return false;
  }
  if (request !== shared.request) return false;
  shared.request = null;
  const next = new DOMParser().parseFromString(html, "text/html");
  // Compared with the head the server sent, not with what libraries added since.
  if (!next.querySelector("[data-esw-live]") || headAssets(next) !== shared.assets) { full(); return false; }
  final.hash = target.hash;
  closeViews();
  if (mode === "none") shared.page = page;
  else {
    shared.page = ++shared.pages;
    history[mode === "replace" ? "replaceState" : "pushState"]({ eswPage: shared.page }, "", final.href);
  }
  shared.path = here();
  shared.visited = true;
  document.title = next.title;
  for (const name of ["lang", "dir"]) {
    const value = next.documentElement.getAttribute(name);
    if (value === null) document.documentElement.removeAttribute(name);
    else document.documentElement.setAttribute(name, value);
  }
  // The page's own inline head styles, such as scoped component styles, follow the page;
  // those a library added at run time stay.
  for (const style of document.head.querySelectorAll("style[data-esw-page]")) style.remove();
  for (const style of next.head.querySelectorAll("style")) {
    style.setAttribute("data-esw-page", "");
    document.head.append(document.adoptNode(style));
  }
  document.body.replaceWith(document.adoptNode(next.body));
  connectLiveViews();
  shared.closed = false;
  const anchor = final.hash && document.getElementById(decodeURIComponent(final.hash.slice(1)));
  if (anchor) anchor.scrollIntoView();
  else window.scrollTo(0, mode === "none" ? shared.scrolls.get(page) ?? 0 : 0);
  document.body.querySelector("[autofocus]")?.focus();
  window.dispatchEvent(new CustomEvent("esw:page-loading-stop", { detail: { url: location.href } }));
  return true;
}

/** Follows an esw-navigate link anywhere on the page. */
function navigateLink(event) {
  if (event.defaultPrevented || event.button !== 0 || event.metaKey || event.ctrlKey || event.shiftKey || event.altKey) return;
  const link = event.target instanceof Element ? event.target.closest("a[esw-navigate]") : null;
  if (!link?.href || (link.target && link.target !== "_self") || link.hasAttribute("download")) return;
  const target = new URL(link.href);
  if (target.origin !== location.origin) return;
  // Another fragment of this URL stays the browser's.
  if (target.hash && target.pathname + target.search === here()) return;
  event.preventDefault();
  if (!confirmed(link)) return;
  visit(target.href, link.getAttribute("esw-navigate") === "replace" ? "replace" : "push");
}

/** Back and forward to an entry of another page swaps that page in again. */
function returnToPage(event) {
  // A page still loading gives way: the entry the user moved to now decides.
  shared.request?.abort();
  shared.request = null;
  const page = event.state?.eswPage;
  if (page === undefined || page === null) {
    // An entry the browser made for a fragment: only one of another URL needs its page.
    if (!shared.visited || (here() === shared.path && !shared.closed)) return;
    closeViews();
    const id = ++shared.pages;
    visit(location.href, "none", id).then(done => { if (done) history.replaceState({ eswPage: id }, ""); });
    return;
  }
  // The views on screen still belong to this entry's page: they follow its URL themselves.
  if (page === shared.page && !shared.closed) { shared.path = here(); return; }
  // Before the views of this page hear the same popstate and send it to the wrong view.
  closeViews();
  visit(location.href, "none", page);
}

/**
 * Registers hooks by name: `esw-hook="Chart"` on an element runs `Chart.mounted()` when it
 * appears, `updated()` when a render changes it, and `destroyed()` when it leaves. In each,
 * `this.el` is the element and `this.pushEvent(name, values)` sends an event to the view.
 * Hooks registered after the page connected mount on the elements already there.
 */
export function registerHooks(definitions) {
  for (const [name, definition] of Object.entries(definitions)) hookDefinitions.set(name, definition);
  for (const root of document.querySelectorAll("[data-esw-live]")) clients.get(root)?.syncHooks();
}

function reloadExpired() {
  const live = [...document.querySelectorAll("[data-esw-live]")].map(root => clients.get(root)).filter(client => client && !client.disposed);
  const expired = live.filter(client => client.expired);
  if (!expired.length || live.some(client => client.hasUnsentEdits()) || document.visibilityState !== "visible") return;
  try {
    if (Math.abs(Date.now() - Number(sessionStorage.getItem(reloadKey))) < 10000) return;
    const allowed = expired.map(client => client.root.dispatchEvent(new CustomEvent("esw:reload", { cancelable: true, detail: { reason: "expired" } })));
    if (allowed.includes(false)) return;
    sessionStorage.setItem(reloadKey, String(Date.now()));
  } catch { return; }
  location.reload();
}

export function connectLiveViews(scope = document) {
  return [...scope.querySelectorAll("[data-esw-live]")].map(root => {
    if (!clients.has(root) || clients.get(root).disposed) clients.set(root, new LiveClient(root));
    return clients.get(root);
  });
}

if (!shared.started) {
  shared.started = true;
  // Each history entry this page makes names its page, so that back and forward know when
  // to swap pages. A state the application set itself is kept.
  const state = history.state;
  shared.page = shared.pages = 0;
  if (typeof state?.eswPage === "number") shared.page = shared.pages = state.eswPage;
  else if (state === null || (typeof state === "object" && !Array.isArray(state))) history.replaceState({ ...state, eswPage: 0 }, "");
  shared.path = here();
  shared.closed = false;
  // The head as the server sent it: what libraries add later does not count against a swap.
  shared.assets = headAssets(document);
  for (const style of document.head.querySelectorAll("style")) style.setAttribute("data-esw-page", "");
  // The scroll position of each page, for back and forward. Scrolling the browser does
  // while a page is closed or loading belongs to no page.
  window.addEventListener("scroll", () => { if (!shared.closed && !shared.request) shared.scrolls.set(shared.page, window.scrollY); }, { passive: true });
  globalThis.ESW ??= { registerHooks, connectLiveViews, navigate: url => visit(url) };
  // Registered before any client, so that a page swap closes its views before they hear popstate.
  window.addEventListener("popstate", returnToPage);
  document.addEventListener("click", navigateLink);
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", () => connectLiveViews(), { once: true });
  else connectLiveViews();
  window.addEventListener("pagehide", () => {
    for (const root of document.querySelectorAll("[data-esw-live]")) clients.get(root)?.dispose();
  });
  document.addEventListener("visibilitychange", () => { if (document.visibilityState === "visible") reloadExpired(); });
  window.addEventListener("pageshow", event => { if (event.persisted) connectLiveViews(); });
}
