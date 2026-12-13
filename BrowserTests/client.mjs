import assert from "node:assert/strict";

// Small protocol/DOM cases run in the same real browser and use the actual
// bundled client and Idiomorph. The HTTP acceptance lives in live.mjs.
export async function checkClientDOM(page) {
  await page.route("**/_live/dom-probe/event", route => route.fulfill({ status: 403, contentType: "text/html", body: "<h1>Forbidden</h1>" }));
  const result = await page.evaluate(async () => {
    const { LiveClient } = await import("/_live/assets/esw-live.js");
    const root = document.createElement("div");
    root.dataset.eswLive = "";
    root.dataset.eswStream = "/_live/dom-probe/stream";
    root.dataset.eswEvent = "/_live/dom-probe/event";
    document.body.append(root);
    const client = new LiveClient(root);
    client.source.close();
    client.status("disconnected");
    const markup = `<form id="probe-form"><input id="probe-name" name="name" value="server"><textarea id="probe-notes" name="notes">saved</textarea><input id="probe-checked" name="checked" type="checkbox"><select id="probe-select" name="selection" multiple><option value="a" selected>A</option><option value="b">B</option></select><input name="elements" value="field"><button type="submit" name="action" value="save">Save</button></form><div id="probe-ignore" esw-ignore>initial</div>`;
    const snapshot = (revision, html) => ({ revision, render: { statics: [html], dynamics: {} } });
    client.apply(snapshot(1, markup));
    const field = id => root.querySelector(`#probe-${id}`);
    const input = field("name"), notes = field("notes"), checked = field("checked"), select = field("select");
    const edit = element => element.dispatchEvent(new Event("input", { bubbles: true }));
    input.value = "draft"; edit(input);
    notes.value = "local notes"; edit(notes);
    checked.checked = true; edit(checked);
    select.options[0].selected = false; select.options[1].selected = true; edit(select);
    field("ignore").textContent = "widget state";
    client.apply(snapshot(2, markup.replace("server", "normalized")));
    const preserved = [input.value, notes.value, checked.checked, [...select.selectedOptions].map(x => x.value), field("ignore").textContent];

    // A field called elements must not shadow serialization; retain submitter.
    const form = field("form");
    client.formEvent(form, "save", form.querySelector("button"));
    const serialized = client.queue.pop().event.values;

    // A late acknowledgement must not erase an edit made after submission.
    client.pending = { event: { id: "ack" }, edits: [[input, client.dirty.get(input)]] };
    input.value = "newer draft"; edit(input);
    client.apply({ revision: 2, eventID: "ack", render: { dynamics: {} } });
    const newer = input.value;
    client.pending = null;
    form.reset();
    const reset = [input.value, notes.value, checked.checked, [...select.selectedOptions].map(x => x.value)];
    const terminal = new Promise((resolve, reject) => {
      const timeout = setTimeout(() => reject(new Error("HTML authorization failure did not stop retries")), 2000);
      root.addEventListener("esw:status", event => {
        if (event.detail.state === "expired") { clearTimeout(timeout); resolve(); }
      });
    });
    let reloadEvents = 0;
    root.addEventListener("esw:reload", event => { reloadEvents++; event.preventDefault(); });
    client.status("connected");
    client.push("denied");
    await terminal;
    const expired = [root.dataset.eswState, client.queue.length, root.getAttribute("aria-busy"), reloadEvents];
    client.dispose();
    root.remove();
    return { preserved, serialized, newer, reset, expired };
  });
  await page.unroute("**/_live/dom-probe/event");
  assert.deepEqual(result.preserved, ["draft", "local notes", true, ["b"], "widget state"]);
  assert.equal(result.serialized.action[0], "save");
  assert.equal(result.serialized.elements[0], "field");
  assert.equal(result.newer, "newer draft");
  assert.deepEqual(result.reset, ["normalized", "saved", false, ["a"]]);
  assert.deepEqual(result.expired, ["expired", 0, "false", 1]);
  console.log("PASS: checkbox/select/textarea drafts, ignored DOM, submitter, field-name collisions, newer edits, form reset");
}

// A change event names the fields the user has not changed yet, so that a view can
// keep validation errors off them.
export async function checkUnusedFields(page) {
  const result = await page.evaluate(async () => {
    const { LiveClient } = await import("/_live/assets/esw-live.js");
    const root = document.createElement("div");
    root.dataset.eswLive = "";
    root.dataset.eswStream = "/_live/unused-probe/stream";
    root.dataset.eswEvent = "/_live/unused-probe/event";
    document.body.append(root);
    const client = new LiveClient(root);
    client.source.close();
    client.status("disconnected"); // Events stay in the queue, where the test reads them.
    const markup = (name, url) => `<form id="unused-form" esw-change="validate" esw-submit="save" esw-debounce="0">`
      + `<input type="hidden" name="token" value="t"><input id="unused-name" name="name" value="${name}">`
      + `<input id="unused-url" name="url" value="${url}"><input id="unused-terms" name="terms" type="checkbox">`
      + `<button id="unused-save" type="submit" name="action" value="save">Save</button></form>`;
    let revision = 0;
    const render = (name, url, eventID) => client.apply({ revision: ++revision, eventID, render: { statics: [markup(name, url)], dynamics: {} } });
    const field = id => root.querySelector(`#unused-${id}`);
    const unused = event => event.unused ? [...event.unused].sort() : null;
    const type = async (id, value) => {
      field(id).value = value;
      field(id).dispatchEvent(new Event("input", { bubbles: true }));
      await new Promise(resolve => setTimeout(resolve, 20));
      return unused(client.queue.pop().event);
    };
    const submit = (name, url) => {
      field("form").requestSubmit(field("save"));
      const item = client.queue.pop();
      client.pending = item;
      render(name, url, item.event.id);
      client.pending = null;
      return unused(item.event);
    };
    render("", "");
    const first = await type("name", "a");
    const second = await type("url", "h");
    // The server answers a rejected submit with the same values: errors must stay visible.
    const submitted = submit("a", "h");
    const afterRejectedSubmit = await type("name", "ab");
    // The server answers an accepted submit with an empty form: its fields start over.
    submit("", "");
    const afterAcceptedSubmit = await type("name", "b");
    field("form").reset();
    const afterReset = await type("name", "c");
    client.dispose();
    root.remove();
    return { first, second, submitted, afterRejectedSubmit, afterAcceptedSubmit, afterReset };
  });
  assert.deepEqual(result.first, ["terms", "url"], "Hidden fields and buttons are never reported; an unchecked box is");
  assert.deepEqual(result.second, ["terms"]);
  assert.equal(result.submitted, null, "A submit uses every field");
  assert.equal(result.afterRejectedSubmit, null, "Fields stay used after a submit the server answered with the same values");
  assert.deepEqual(result.afterAcceptedSubmit, ["url"], "A field the server emptied after a submit is unused again");
  assert.deepEqual(result.afterReset, ["terms", "url"]);
  console.log("PASS: unused fields on change, none on submit, kept after a rejected submit, cleared by an accepted submit and by reset");
}

// Each case gets a fresh page, so sessionStorage (the reload-loop guard) starts empty.
// Stream URLs answer 204 like a missing instance; `close` detaches them first so the
// case expires the root itself.
export async function checkExpiryReload(browser, url) {
  const errors = [];
  const open = async () => {
    const page = await browser.newPage();
    page.on("pageerror", error => errors.push(error.message));
    await page.addInitScript(() => {
      window.mountLive = async (count, close) => {
        const { LiveClient } = await import("/_live/assets/esw-live.js");
        return Array.from({ length: count }, (_, index) => {
          const root = document.createElement("div");
          root.dataset.eswLive = "";
          root.dataset.eswStream = `/_live/expiry-${index}/stream`;
          root.dataset.eswEvent = `/_live/expiry-${index}/event`;
          root.innerHTML = `<input id="draft-${index}" name="draft">`;
          document.body.append(root);
          const client = new LiveClient(root);
          if (close) { client.source.close(); client.status("disconnected"); }
          return client;
        });
      };
      window.expiredState = () => new Promise(resolve => {
        const check = () => [...document.querySelectorAll("[data-esw-live]")].every(root => root.dataset.eswState === "expired") ? resolve() : setTimeout(check, 20);
        check();
      });
      window.setVisibility = state => {
        Object.defineProperty(document, "visibilityState", { configurable: true, get: () => state });
        document.dispatchEvent(new Event("visibilitychange"));
      };
    });
    await page.goto(url);
    return page;
  };
  // Resolves true if the page reloads within the window after `script` runs.
  const run = async (page, script) => {
    const reloaded = page.waitForEvent("load", { timeout: 1500 }).then(() => true, () => false);
    await page.evaluate(script).catch(error => { if (!/context was destroyed|navigat/i.test(error.message)) throw error; });
    return reloaded;
  };

  // A missing instance's 204 reloads the page once; expiring again right after
  // that automatic reload stays expired instead of looping.
  let page = await open();
  assert.equal(await run(page, () => window.mountLive(1, false)), true, "clean expiry must reload");
  assert.equal(await run(page, async () => { await window.mountLive(1, false); await window.expiredState(); }), false, "second expiry must not reload");
  assert.equal(await page.evaluate(() => document.querySelector("[data-esw-live]").dataset.eswState), "expired");
  await page.close();

  // An unacknowledged edit in any live root blocks the reload; esw:status still fires.
  page = await open();
  assert.equal(await run(page, async () => {
    const [client, other] = await window.mountLive(2, true);
    const input = other.root.querySelector("input");
    input.value = "draft"; input.dispatchEvent(new Event("input", { bubbles: true }));
    client.root.addEventListener("esw:status", event => { window.statusEvent = event.detail.state; });
    client.status("expired");
  }), false, "dirty control must block the reload");
  assert.deepEqual(await page.evaluate(() => [window.statusEvent, document.querySelector("#draft-1").value]), ["expired", "draft"]);
  await page.close();

  // A hidden page defers until visible; page teardown cancels a deferred reload.
  page = await open();
  assert.equal(await run(page, async () => {
    window.setVisibility("hidden");
    (await window.mountLive(1, true))[0].status("expired");
  }), false, "hidden page must not reload");
  assert.equal(await run(page, () => window.setVisibility("visible")), true, "visible page must reload");
  await page.close();
  page = await open();
  assert.equal(await run(page, async () => {
    window.setVisibility("hidden");
    (await window.mountLive(1, true))[0].status("expired");
    window.dispatchEvent(new PageTransitionEvent("pagehide"));
    window.setVisibility("visible");
  }), false, "disposed clients must not reload");
  await page.close();

  // preventDefault() on the cancelable esw:reload event keeps the page.
  page = await open();
  assert.equal(await run(page, async () => {
    const [client] = await window.mountLive(1, true);
    client.root.addEventListener("esw:reload", event => { window.reloadEvent = event.cancelable; event.preventDefault(); });
    client.status("expired");
  }), false, "preventDefault must cancel the reload");
  assert.equal(await page.evaluate(() => window.reloadEvent), true);
  await page.close();

  // Without sessionStorage the loop guard cannot work, so the page stays expired.
  page = await open();
  assert.equal(await run(page, async () => {
    Object.defineProperty(window, "sessionStorage", { configurable: true, get() { throw new DOMException("denied", "SecurityError"); } });
    (await window.mountLive(1, true))[0].status("expired");
  }), false, "unavailable storage must not reload");
  await page.close();

  // Two expiring roots cause one reload.
  page = await open();
  let loads = 0;
  page.on("load", () => loads++);
  assert.equal(await run(page, () => window.mountLive(2, false)), true, "two roots must reload");
  await page.waitForTimeout(1000);
  assert.equal(loads, 1, "two roots must reload once");
  await page.close();
  assert.deepEqual(errors, []);
  console.log("PASS: expiry reloads once, keeps dirty drafts, avoids loops, waits while hidden, honours preventDefault and teardown, one reload for two roots");
}

// An update's title becomes the document's; an update without one keeps it.
export async function checkTitle(page) {
  const titles = await page.evaluate(async () => {
    const { LiveClient } = await import("/_live/assets/esw-live.js");
    const root = document.createElement("div");
    root.dataset.eswLive = "";
    root.dataset.eswStream = "/_live/title-probe/stream";
    root.dataset.eswEvent = "/_live/title-probe/event";
    document.body.append(root);
    const client = new LiveClient(root);
    client.source.close();
    const original = document.title;
    document.title = "Served";
    client.apply({ revision: 1, render: { statics: ["<p>0</p>"], dynamics: {} }, title: "0 items" });
    const snapshot = document.title;
    client.apply({ revision: 2, baseRevision: 1, render: { dynamics: {} }, title: "1 items" });
    const patched = document.title;
    client.apply({ revision: 3, baseRevision: 2, render: { dynamics: {} } });
    const untitled = document.title;
    client.dispose();
    root.remove();
    document.title = original;
    return [snapshot, patched, untitled];
  });
  assert.deepEqual(titles, ["0 items", "1 items", "1 items"]);
  console.log("PASS: an update's title sets the document's, one without keeps it");
}

// esw-patch links and back/forward change the URL and send it to the server without
// loading a page; a navigation in an update changes the URL as the server asks.
export async function checkNavigation(page) {
  const redirected = page.waitForRequest("**/done?from=live", { timeout: 5000 }).then(() => true, () => false);
  const result = await page.evaluate(async () => {
    const { LiveClient } = await import("/_live/assets/esw-live.js");
    const root = document.createElement("div");
    root.dataset.eswLive = "";
    root.dataset.eswStream = "/_live/nav-probe/stream";
    root.dataset.eswEvent = "/_live/nav-probe/event";
    document.body.append(root);
    const client = new LiveClient(root);
    client.source.close();
    client.status("disconnected"); // Events stay in the queue, where the test reads them.
    const errors = [];
    root.addEventListener("esw:error", event => errors.push(event.detail.message));
    client.apply({ revision: 1, render: { statics: ['<a id="nav-next" href="/items?page=2" esw-patch>Next</a>'
      + '<a id="nav-first" href="/items?page=1" esw-patch="replace">First</a>'
      + '<a id="nav-foreign" href="https://example.com/x" esw-patch>Away</a>'], dynamics: {} } });
    // Records whether the client took over each click, then stops any real navigation.
    let prevented;
    const stop = event => { prevented = event.defaultPrevented; event.preventDefault(); };
    document.addEventListener("click", stop);
    const click = (id, options = {}) => {
      root.querySelector(`#nav-${id}`).dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, button: 0, ...options }));
      return prevented;
    };
    const here = () => location.pathname + location.search;
    const sent = () => client.queue.splice(0).map(item => [item.event.name, item.event.values.url?.[0]]);
    const settle = () => new Promise(resolve => setTimeout(resolve, 50));
    const start = history.length;

    const next = [click("next"), here(), history.length - start, sent()];
    const first = [click("first"), here(), history.length - start, sent()];
    const modified = [click("next", { metaKey: true }), here(), sent()];
    const foreign = [click("foreign"), here(), sent()];
    history.back(); await settle();
    const back = [here(), sent()];
    history.forward(); await settle();
    const forward = [here(), sent()];
    location.hash = "top"; await settle();
    const hash = sent();

    client.apply({ revision: 2, render: { dynamics: {} }, navigation: { kind: "patch", url: "/items?page=9" } });
    const pushed = [here(), history.length - start, sent()];
    client.apply({ revision: 2, render: { dynamics: {} }, navigation: { kind: "patch", url: "/items?page=10" } });
    const duplicate = [here(), history.length - start];
    client.apply({ revision: 3, render: { dynamics: {} }, navigation: { kind: "replace", url: "/items?page=8" } });
    const replaced = [here(), history.length - start];
    client.apply({ revision: 4, render: { dynamics: {} }, navigation: { kind: "patch", url: "https://example.com/x" } });
    const refused = [here(), errors.length];
    // A retried event: the resync snapshot came first, so its reply is an old revision.
    client.apply({ revision: 6, render: { statics: [""], dynamics: {} } });
    client.pending = { event: { id: "retried" }, edits: [] };
    client.apply({ revision: 6, eventID: "retried", render: { dynamics: {} }, navigation: { kind: "patch", url: "/items?page=6" } });
    client.pending = null;
    const retried = [here(), history.length - start];
    // The stream delivered the update before the reply: the reply does not navigate again.
    client.apply({ revision: 7, baseRevision: 6, render: { dynamics: {} }, navigation: { kind: "patch", url: "/items?page=7" } });
    client.pending = { event: { id: "twice" }, edits: [] };
    client.apply({ revision: 7, eventID: "twice", render: { dynamics: {} }, navigation: { kind: "patch", url: "/items?page=7" } });
    client.pending = null;
    const once = [here(), history.length - start];
    document.removeEventListener("click", stop);
    client.apply({ revision: 8, baseRevision: 7, render: { dynamics: {} }, navigation: { kind: "redirect", url: "/done?from=live" } });
    client.dispose();
    root.remove();
    history.replaceState(null, "", "/");
    return { next, first, modified, foreign, back, forward, hash, pushed, duplicate, replaced, refused, retried, once };
  });
  assert(await redirected, "a server redirect loads the URL");
  assert.deepEqual(result.next, [true, "/items?page=2", 1, [["esw:params", "/items?page=2"]]]);
  assert.deepEqual(result.first, [true, "/items?page=1", 1, [["esw:params", "/items?page=1"]]], "replace keeps the history length");
  assert.deepEqual(result.modified, [false, "/items?page=1", []], "a modified click keeps the browser's behaviour");
  assert.deepEqual(result.foreign, [false, "/items?page=1", []], "a link to another site is not patched");
  assert.deepEqual(result.back, ["/", [["esw:params", "/"]]], "back past the replaced entry reaches the first URL");
  assert.deepEqual(result.forward, ["/items?page=1", [["esw:params", "/items?page=1"]]]);
  assert.deepEqual(result.hash, [], "a fragment change sends nothing");
  assert.deepEqual(result.pushed, ["/items?page=9", 3, []], "a server patch adds an entry and sends nothing back");
  assert.deepEqual(result.duplicate, ["/items?page=9", 3], "a duplicate update does not navigate again");
  assert.deepEqual(result.replaced, ["/items?page=8", 3]);
  assert.deepEqual(result.refused, ["/items?page=8", 1], "a URL on another site is refused");
  assert.deepEqual(result.retried, ["/items?page=6", 4], "the reply to a retried event still navigates");
  assert.deepEqual(result.once, ["/items?page=7", 5], "an update and its reply navigate once");
  console.log("PASS: esw-patch push and replace, modified and foreign clicks, back/forward, fragments, server patch, replace, redirect");
}

// With two live roots, back and forward reach the root that changed the URL, not the other one.
export async function checkNavigationWithTwoRoots(page) {
  const result = await page.evaluate(async () => {
    const { LiveClient } = await import("/_live/assets/esw-live.js");
    const open = (id, markup) => {
      const root = document.createElement("div");
      root.dataset.eswLive = "";
      root.dataset.eswStream = `/_live/${id}/stream`;
      root.dataset.eswEvent = `/_live/${id}/event`;
      document.body.append(root);
      const client = new LiveClient(root);
      client.source.close();
      client.status("disconnected");
      client.apply({ revision: 1, render: { statics: [markup], dynamics: {} } });
      return client;
    };
    const a = open("roots-a", '<a id="roots-link" href="/list?page=2" esw-patch>2</a>');
    const b = open("roots-b", "<p>side panel</p>");
    const sent = client => client.queue.splice(0).map(item => item.event.values.url?.[0]);
    const settle = () => new Promise(resolve => setTimeout(resolve, 50));
    document.querySelector("#roots-link").click();
    const clicked = [sent(a), sent(b)];
    history.back(); await settle();
    const back = [sent(a), sent(b)];
    b.status("expired");
    let errors = 0;
    b.root.addEventListener("esw:error", () => errors++);
    history.forward(); await settle();
    const expired = [sent(a), errors];
    for (const client of [a, b]) { client.dispose(); client.root.remove(); }
    history.replaceState(null, "", "/");
    return { clicked, back, expired };
  });
  assert.deepEqual(result.clicked, [["/list?page=2"], []]);
  assert.deepEqual(result.back, [["/"], []], "a root that never changed the URL is left alone");
  assert.deepEqual(result.expired, [["/list?page=2"], 0], "an expired root ignores back and forward");
  console.log("PASS: back and forward reach only the root that changed the URL; expired roots stay quiet");
}

// Opens a live root on a client whose events stay in its queue, where a test reads them.
async function queuedClient(page, id, markup) {
  await page.evaluate(async ([id, markup]) => {
    const { LiveClient } = await import("/_live/assets/esw-live.js");
    const root = document.createElement("div");
    root.dataset.eswLive = "";
    root.dataset.eswStream = `/_live/${id}/stream`;
    root.dataset.eswEvent = `/_live/${id}/event`;
    document.body.append(root);
    const client = new LiveClient(root);
    client.source.close();
    client.status("disconnected");
    client.apply({ revision: 1, render: { statics: [markup], dynamics: {} } });
    window.probe = client;
    window.sent = () => client.queue.splice(0).map(item => [item.event.name, item.event.values]);
  }, [id, markup]);
}

async function closeProbe(page) {
  await page.evaluate(() => { const root = window.probe.root; window.probe.dispose(); root.remove(); });
}

// Keys, focus, the window's keys, and throttled bindings.
export async function checkKeyboardAndFocus(page) {
  await queuedClient(page, "keys-probe", '<input id="k-search" name="q" value="swift" esw-keydown="search" esw-key="Enter" esw-value-scope="all">'
    + '<div esw-keyup="typed"><input id="k-inner" value="x"></div>'
    + '<span esw-window-keydown="shortcut" esw-key="k"></span>'
    + '<input id="k-focus" name="f" value="v" esw-focus="focused" esw-blur="blurred">'
    + '<button id="k-tick" esw-click="tick" esw-throttle="200">Tick</button>');
  const result = await page.evaluate(async () => {
    const key = (target, type, key) => target.dispatchEvent(new KeyboardEvent(type, { key, bubbles: true }));
    const search = document.querySelector("#k-search");
    key(search, "keydown", "a");
    key(search, "keydown", "Enter");
    const keys = window.sent();
    key(document.querySelector("#k-inner"), "keyup", "b");
    const nested = window.sent();
    key(document.body, "keydown", "j");
    key(document.body, "keydown", "K");
    const windowKeys = window.sent();
    // Autofill sends a keydown without a key; an input method composes text with keys.
    document.querySelector("#k-inner").dispatchEvent(new Event("keyup", { bubbles: true }));
    key(document.querySelector("#k-inner"), "keyup", "a");
    document.querySelector("#k-inner").dispatchEvent(new KeyboardEvent("keyup", { key: "a", isComposing: true, bubbles: true }));
    const keyless = window.sent().length;
    const focus = document.querySelector("#k-focus");
    focus.focus();
    focus.blur();
    const focusing = window.sent();
    const tick = document.querySelector("#k-tick");
    for (let i = 0; i < 3; i++) tick.click();
    const burst = window.sent().length;
    await new Promise(resolve => setTimeout(resolve, 250));
    tick.click();
    const later = window.sent().length;
    // A root removed without dispose, as when an outer render drops it, stops listening.
    const root = window.probe.root;
    root.remove();
    key(document.body, "keydown", "k");
    const detached = window.probe.queue.length;
    document.body.append(root);
    return { keys, nested, windowKeys, keyless, focusing, burst, later, detached };
  });
  // A disposed client that still listened to the window would report a refused event.
  const afterClose = await page.evaluate(() => {
    let errors = 0;
    const root = window.probe.root;
    root.addEventListener("esw:error", () => errors++);
    window.probe.dispose();
    document.body.dispatchEvent(new KeyboardEvent("keydown", { key: "k", bubbles: true }));
    root.remove();
    return errors;
  });
  assert.deepEqual(result.keys, [["search", { key: ["Enter"], value: ["swift"], scope: ["all"] }]], "esw-key filters the key");
  assert.deepEqual(result.nested, [["typed", { key: ["b"], value: ["x"] }]]);
  assert.deepEqual(result.windowKeys, [["shortcut", { key: ["K"] }]], "esw-key ignores case; the window's keys reach the binding");
  assert.equal(result.keyless, 1, "a key event without a key, or during composition, sends nothing");
  assert.equal(result.detached, 0, "a detached root stops listening to the window");
  assert.deepEqual(result.focusing, [["focused", { value: ["v"] }], ["blurred", { value: ["v"] }]]);
  assert.equal(result.burst, 1, "esw-throttle sends the first click and drops the next ones within the interval");
  assert.equal(result.later, 1);
  assert.equal(afterClose, 0, "a disposed client stops listening to the window");
  console.log("PASS: esw-keydown/keyup with esw-key, window keys, focus and blur, throttle, teardown");
}

// Loading classes and esw-disable-with last until the event completes, across renders.
export async function checkLoading(page) {
  const held = [];
  await page.route("**/_live/loading-probe/event", route => held.push(route));
  await queuedClient(page, "loading-probe", '<form id="l-form" esw-submit="save"><input name="n" value="a">'
    + '<button id="l-save" type="submit" esw-disable-with="Saving…">Save</button></form>'
    + '<button id="l-go" esw-click="go">Go</button>');
  const look = () => page.evaluate(() => {
    const save = document.querySelector("#l-save"), form = document.querySelector("#l-form"), go = document.querySelector("#l-go");
    return [form.className, save.disabled, save.textContent, go.className, window.probe.root.getAttribute("aria-busy"), Boolean(save.querySelector("i"))];
  });
  await page.evaluate(() => {
    window.probe.root.addEventListener("esw:reload", event => event.preventDefault());
    window.probe.status("connected");
    document.querySelector("#l-form").requestSubmit(document.querySelector("#l-save"));
  });
  await new Promise(resolve => { const wait = () => held.length ? resolve() : setTimeout(wait, 10); wait(); });
  const pending = await look();
  // A render while the event is pending keeps the loading look, and its content comes back after.
  await page.evaluate(() => window.probe.apply({ revision: 2, baseRevision: 1, render: { statics: [
    '<form id="l-form" esw-submit="save"><input name="n" value="a"><button id="l-save" type="submit" esw-disable-with="Saving…"><i>✓</i> Save again</button></form>'
    + '<button id="l-go" esw-click="go">Go</button>'], dynamics: {} } }));
  const rendered = await look();
  const event = held[0].request().postDataJSON();
  await held.shift().fulfill({ contentType: "application/json", body: JSON.stringify({ revision: 3, baseRevision: 2, eventID: event.id, render: { dynamics: {} } }) });
  await page.waitForFunction(() => window.probe.root.getAttribute("aria-busy") === "false");
  const done = await look();
  await page.evaluate(() => document.querySelector("#l-go").click());
  await new Promise(resolve => { const wait = () => held.length ? resolve() : setTimeout(wait, 10); wait(); });
  const clicking = await look();
  await page.evaluate(() => window.probe.status("expired"));
  const expired = await look();
  for (const route of held.splice(0)) await route.abort().catch(() => {});
  await page.unroute("**/_live/loading-probe/event");
  await closeProbe(page);
  assert.deepEqual(pending, ["esw-submit-loading", true, "Saving…", "", "true", false]);
  assert.deepEqual(rendered, ["esw-submit-loading", true, "Saving…", "", "true", false], "a render keeps the loading look");
  assert.deepEqual(done, ["", false, "✓ Save again", "", "false", true], "completion restores the latest rendered content, markup included");
  assert.deepEqual(clicking, ["", false, "✓ Save again", "esw-click-loading", "true", true]);
  assert.deepEqual(expired, ["", false, "✓ Save again", "", "false", true], "an expired view drops its loading look");
  console.log("PASS: loading classes and esw-disable-with until completion, kept across a render, cleared on expiry");
}

// Hooks run JavaScript when their element appears, changes, and leaves.
export async function checkHooks(page) {
  await page.evaluate(() => { window.hookLog = []; });
  await queuedClient(page, "hooks-probe", '<div id="h-late" esw-hook="Late">late</div>');
  const result = await page.evaluate(async () => {
    const { registerHooks } = await import("/_live/assets/esw-live.js");
    const log = window.hookLog;
    const errors = [];
    window.probe.root.addEventListener("esw:error", event => errors.push(event.detail.message));
    const recorder = name => ({
      mounted() {
        log.push(["mounted", this.el.id]);
        if (name !== "Probe") return;
        this.pushEvent("hooked", { id: this.el.id });
        // Draws later, as a chart library does, in a child the renders leave alone.
        setTimeout(() => this.el.querySelector("canvas")?.setAttribute("width", "300"));
      },
      updated() { log.push(["updated", this.el.id]); },
      destroyed() { log.push(["destroyed", this.el.id]); },
    });
    registerHooks({ Late: recorder("Late"), Probe: recorder("Probe"), Broken: { mounted() { throw new Error("broken hook"); } } });
    const late = log.splice(0);
    const render = (revision, html) => window.probe.apply({ revision, render: { statics: [html], dynamics: {} } });
    render(2, '<div id="h-1" esw-hook="Probe">1</div><div id="h-2" esw-hook="Probe">2<canvas esw-ignore></canvas></div><div id="h-bad" esw-hook="Broken"></div>');
    const mounted = log.splice(0);
    const pushed = window.sent();
    await new Promise(resolve => setTimeout(resolve, 20));
    render(3, '<div id="h-1" esw-hook="Probe">one</div><div id="h-2" esw-hook="Probe">2<canvas esw-ignore></canvas></div><div id="h-bad" esw-hook="Broken"></div>');
    const updated = log.splice(0);
    render(4, '<div id="h-1" esw-hook="Probe">one</div><div id="h-bad" esw-hook="Broken"></div>');
    const removed = log.splice(0);
    window.probe.dispose();
    const disposed = log.splice(0);
    window.probe.root.remove();
    return { late, mounted, pushed, updated, removed, disposed, errors };
  });
  assert.deepEqual(result.late, [["mounted", "h-late"]], "registering a hook mounts it on elements already on the page");
  assert.deepEqual(result.mounted, [["destroyed", "h-late"], ["mounted", "h-1"], ["mounted", "h-2"]]);
  assert.deepEqual(result.pushed, [["hooked", { id: ["h-1"] }], ["hooked", { id: ["h-2"] }]]);
  assert.deepEqual(result.updated, [["updated", "h-1"]], "only an element the render changed is updated, not one its hook drew in");
  assert.deepEqual(result.removed, [["destroyed", "h-2"]]);
  assert.deepEqual(result.disposed, [["destroyed", "h-1"]]);
  assert.deepEqual(result.errors, ["broken hook"], "a failing hook reports an error and spares the others");
  console.log("PASS: hooks mount when registered late, mount, push events, update on change only, destroy on removal and teardown, contain errors");
}

// Copies of the client loaded from different URLs share one registry, so a hooks file can
// import registerHooks from any of them, or use window.ESW.
export async function checkSharedHooks(page) {
  await queuedClient(page, "shared-probe", '<div id="s-1" esw-hook="Shared">1</div>');
  const result = await page.evaluate(async () => {
    const log = [];
    const copy = await import("/_live/assets/esw-live.js?copy=1");
    copy.registerHooks({ Shared: { mounted() { log.push(this.el.id); } } });
    const reused = copy.connectLiveViews(document).includes(window.probe);
    window.ESW.registerHooks({ Global: { mounted() { log.push(this.el.id); } } });
    window.probe.apply({ revision: 2, render: { statics: ['<div id="s-1" esw-hook="Shared">1</div><div id="s-2" esw-hook="Global">2</div>'], dynamics: {} } });
    return { log, reused, api: typeof window.ESW.connectLiveViews };
  });
  await closeProbe(page);
  assert.deepEqual(result.log, ["s-1", "s-2"], "a hook registered through another copy or window.ESW mounts");
  assert.equal(result.reused, true, "another copy reuses the clients already connected");
  assert.equal(result.api, "function");
  console.log("PASS: copies of the client share hooks and clients; window.ESW registers hooks");
}

// esw-confirm asks before a click, a submit or a patch link sends anything.
export async function checkConfirm(page) {
  await queuedClient(page, "confirm-probe", '<button id="c-delete" esw-click="delete" esw-confirm="Delete it?">Delete</button>'
    + '<form id="c-form" esw-submit="save" esw-confirm="Save?"><input name="title" value="x"><button id="c-save">Save</button></form>'
    + '<a id="c-patch" href="/items?page=3" esw-patch esw-confirm="Leave?">Page 3</a>');
  const result = await page.evaluate(async () => {
    const asked = [];
    let answer = false;
    window.confirm = message => { asked.push(message); return answer; };
    const click = id => document.getElementById(id).dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, button: 0 }));
    const start = location.pathname + location.search;
    click("c-delete"); document.getElementById("c-form").requestSubmit(); click("c-patch");
    const refused = [window.sent(), location.pathname + location.search === start];
    answer = true;
    click("c-delete"); document.getElementById("c-form").requestSubmit();
    const accepted = window.sent().map(([name]) => name);
    history.replaceState(null, "", "/");
    return { asked, refused, accepted };
  });
  await closeProbe(page);
  assert.deepEqual(result.asked, ["Delete it?", "Save?", "Leave?", "Delete it?", "Save?"]);
  assert.deepEqual(result.refused, [[], true], "a refused confirmation sends nothing and keeps the URL");
  assert.deepEqual(result.accepted, ["delete", "save"]);
  console.log("PASS: esw-confirm on clicks, submits and patch links");
}

// esw-click-away sends its event when a click lands outside the visible element.
export async function checkClickAway(page) {
  await queuedClient(page, "away-probe", '<div id="a-menu" esw-click-away="close" esw-value-id="menu">Menu <button id="a-inside">Item</button></div>'
    + '<div id="a-hidden" esw-click-away="hidden" hidden>Hidden</div><p id="a-outside">Outside</p>');
  const result = await page.evaluate(async () => {
    const click = element => element.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true, button: 0 }));
    click(document.getElementById("a-inside"));
    const inside = window.sent();
    click(document.getElementById("a-outside"));
    const outside = window.sent();
    click(document.body);
    const page = window.sent();
    return { inside, outside, page };
  });
  await closeProbe(page);
  assert.deepEqual(result.inside, [], "a click inside the element sends nothing");
  assert.deepEqual(result.outside, [["close", { id: ["menu"] }]], "a hidden element does not react");
  assert.deepEqual(result.page, [["close", { id: ["menu"] }]], "a click outside the root counts too");
  console.log("PASS: esw-click-away inside, outside, outside the root, hidden elements");
}

// esw-navigate links and server navigations swap in the next page without a full load,
// back and forward return, and anything the swap cannot keep loads in full.
export async function checkPageNavigation(browser, url) {
  const page = await browser.newPage();
  const errors = [];
  page.on("pageerror", error => errors.push(error.message));
  const text = () => page.locator("#page").textContent();
  const until = async (check, message) => {
    const end = Date.now() + 5000;
    // A full load in progress destroys the page's context: try again once the next page is there.
    while (Date.now() < end) { if (await check().catch(() => false)) return; await new Promise(resolve => setTimeout(resolve, 25)); }
    throw new Error(message);
  };
  const state = () => page.evaluate(() => [document.title, location.pathname + location.hash, window.marker, window.loading.join(",")]);
  const language = () => page.evaluate(() => ["lang", "dir"].map(name => document.documentElement.getAttribute(name)));
  const arm = () => page.evaluate(() => {
    window.marker = "kept";
    window.loading = [];
    for (const name of ["esw:page-loading-start", "esw:page-loading-stop"]) window.addEventListener(name, () => window.loading.push(name.slice(17)));
    window.oldRoot = document.querySelector("[data-esw-live]");
  });

  await page.goto(`${url}/nav/a`);
  await arm();
  await page.click("#to-b");
  await until(async () => await text() === "b", "an esw-navigate link swaps in the next page");
  assert.deepEqual(await state(), ["B", "/nav/b", "kept", "start,stop"]);
  assert.deepEqual(await language(), ["ar", "rtl"]);
  assert.deepEqual(await page.evaluate(() => [window.oldRoot.dataset.eswState, document.querySelector("[data-esw-live]").dataset.eswState]), ["closed", "connecting"],
    "the old page's views close and the new ones connect");
  await page.goBack();
  await until(async () => await text() === "a", "back returns to the previous page");
  assert.deepEqual((await state()).slice(0, 3), ["A", "/nav/a", "kept"]);
  assert.deepEqual(await language(), ["fr", "ltr"]);
  await page.goForward();
  await until(async () => await text() === "b", "forward returns to the next page");
  // A patched URL of a page that comes back: back to its first URL reaches its view again.
  await page.goBack();
  await until(async () => await text() === "a", "back returns to the first page");
  await page.click("#patch-a");
  await page.click("#to-b");
  await until(async () => await text() === "b", "the next page opens after a patch");
  await page.goBack();
  await until(async () => await text() === "a" && await page.evaluate(() => location.search === "?x=1"), "back returns to the patched URL");
  await page.goBack();
  await until(async () => await page.evaluate(() => location.search === ""), "back reaches the page's first URL");
  assert.deepEqual(await page.evaluate(() => window.ESW.connectLiveViews()[0].queue.map(item => item.event.values.url?.[0])), ["/nav/a"],
    "the view of a page that came back hears back and forward between its URLs");
  // Back and forward while the previous page loads: the page that ends up shown matches the URL and is live.
  await page.goForward();
  await until(async () => await page.evaluate(() => location.search === "?x=1"), "forward to the patched URL");
  await page.goForward();
  await until(async () => await text() === "b", "forward to the next page");
  await page.evaluate(() => { history.back(); setTimeout(() => history.forward(), 30); });
  await new Promise(resolve => setTimeout(resolve, 400));
  assert.deepEqual(await page.evaluate(() => [location.pathname, document.querySelector("#page").textContent, document.querySelector("[data-esw-live]").dataset.eswState]),
    ["/nav/b", "b", "connecting"], "a back pressed during a load gives way to the forward that follows");
  // Scroll comes back with the page, and what a library adds to the head stays.
  await page.goBack();
  await until(async () => await page.evaluate(() => location.search === "?x=1" && document.querySelector("#page").textContent === "a"), "back to the patched page");
  await page.evaluate(() => {
    const style = document.createElement("style"); style.id = "library"; document.head.append(style);
    const link = document.createElement("link"); link.rel = "stylesheet"; link.href = "/nav/runtime.css"; document.head.append(link);
    window.scrollTo(0, 1000);
  });
  await new Promise(resolve => setTimeout(resolve, 50));
  await page.click("#to-b");
  await until(async () => await text() === "b", "a page whose head a library changed still swaps");
  assert.deepEqual(await page.evaluate(() => [window.marker, Boolean(document.getElementById("library")), window.scrollY]), ["kept", true, 0]);
  await page.goBack();
  await until(async () => await text() === "a", "back after a scroll");
  await until(async () => await page.evaluate(() => window.scrollY === 1000), "back restores the page's scroll position");
  await page.goForward();
  await until(async () => await text() === "b", "forward again");
  await page.evaluate(() => window.ESW.connectLiveViews()[0].apply({ revision: 1, render: { statics: ['<p id="page">b</p>'], dynamics: {} }, navigation: { kind: "navigate", url: "/nav/a#end" } }));
  await until(async () => await text() === "a", "a server navigation swaps in the page");
  assert.deepEqual((await state()).slice(0, 3), ["A", "/nav/a#end", "kept"]);
  await page.click("#to-neutral");
  await until(async () => await text() === "neutral", "the page without lang or dir opens");
  assert.deepEqual(await language(), [null, null]);
  const length = await page.evaluate(() => history.length);
  await page.click("#replace-plain");
  await until(async () => await text() === "plain", "replace loads the plain page in full");
  assert.equal(await page.evaluate(() => history.length), length);
  await page.goBack();
  await until(async () => await text() === "a", "back skips the replaced page");
  for (const id of ["to-plain", "to-styled", "to-missing"]) {
    await page.goto(`${url}/nav/a`);
    await arm();
    await page.click(`#${id}`);
    await until(async () => await page.evaluate(() => window.marker === undefined), `${id} loads the page in full`);
  }
  assert.deepEqual(errors, []);
  await page.close();
  console.log("PASS: esw-navigate and server navigation swap pages, back/forward across pages and patches, back during a load, scroll, library head changes, loading events; plain, restyled and failed pages load in full");
}

// A modal is opened by the browser. The server continues to own the form and its errors.
export async function checkDialogs(page) {
  await page.evaluate(async () => {
    const { LiveClient } = await import("/_live/assets/esw-live.js");
    const root = document.createElement("main");
    Object.assign(root.dataset, { eswLive: "", eswStream: "/_live/dom-probe/stream", eswEvent: "/_live/dom-probe/event" });
    document.body.append(root);
    const client = new LiveClient(root);
    client.source.close();
    client.status("disconnected");
    window.dialogProbe = { client, root, update(revision, error = "", id = "edit") {
      const markup = '<button id="dialog-open">Edit</button><output>' + revision + '</output>' +
        (id ? '<dialog id="' + id + '"><input id="dialog-name" autofocus><small role="alert">' + error + '</small></dialog>' : '');
      client.apply({ revision, render: { statics: [markup], dynamics: {} } });
    }};
    window.dialogProbe.update(1);
    root.querySelector("button").focus();
    root.querySelector("dialog").showModal();
  });
  const input = page.locator("#dialog-name");
  await input.fill("draft");
  await page.evaluate(() => {
    window.dialogProbe.update(2);
    window.dialogProbe.update(3, "Too short");
  });
  assert(await page.locator("#edit[open]:modal").isVisible());
  assert.equal(await input.inputValue(), "draft");
  assert.equal(await page.evaluate(() => document.activeElement.id), "dialog-name");
  assert.equal(await page.locator("#edit small").textContent(), "Too short");
  await page.keyboard.press("Escape");
  await page.locator("#edit").waitFor({ state: "hidden" });
  assert.equal(await page.evaluate(() => document.activeElement.id), "dialog-open");
  const closed = await page.evaluate(() => {
    const { client, root, update } = window.dialogProbe;
    // A client without native dialogs must still patch ordinary elements.
    const Dialog = window.HTMLDialogElement;
    try {
      delete window.HTMLDialogElement;
      update(4);
    } finally {
      window.HTMLDialogElement = Dialog;
    }
    const stayedClosed = !root.querySelector("dialog").open && root.querySelector("output").textContent === "4";
    root.querySelector("dialog").show();
    update(5);
    const nonModalClosed = !root.querySelector("dialog").open;
    root.querySelector("dialog").showModal();
    update(6, "", "replacement");
    const replaced = !root.querySelector("dialog").open;
    root.querySelector("dialog").showModal();
    update(7, "", null);
    const removed = !root.querySelector("dialog");
    client.dispose();
    root.remove();
    delete window.dialogProbe;
    return { stayedClosed, nonModalClosed, replaced, removed };
  });
  assert.deepEqual(closed, { stayedClosed: true, nonModalClosed: true, replaced: true, removed: true });
  console.log("PASS: modal focus, draft and validation across updates, Escape, replacement and removal");
}

// A POST can stay pending while EventSource has already come back online.
export async function checkInterruptedEvent(page) {
  await page.evaluate(async () => {
    const { LiveClient } = await import("/_live/assets/esw-live.js");
    const root = document.createElement("div");
    root.dataset.eswLive = "";
    root.dataset.eswStream = "/_live/interrupted/stream";
    root.dataset.eswEvent = "/_live/interrupted/event";
    document.body.append(root);
    window.interrupted = new LiveClient(root);
    window.sentEvents = [];
    window.savedFetch = window.fetch;
    window.fetch = (url, options) => {
      if (url !== interrupted.eventURL) return savedFetch(url, options);
      const event = JSON.parse(options.body);
      sentEvents.push(event);
      if (sentEvents.length === 1) return new Promise((_, reject) => {
        options.signal.addEventListener("abort", () => reject(options.signal.reason));
      });
      return Promise.resolve(Response.json({
        revision: 2, baseRevision: 1, eventID: event.id, render: { dynamics: {} },
      }));
    };
  });
  try {
    await page.waitForFunction(() => interrupted.revision === 1);
    await page.evaluate(() => {
      interrupted.push("save");
      const previous = interrupted.source;
      interrupted.offline();
      previous.onerror(); // A queued notification from the now closed connection.
    });
    await page.waitForFunction(() => !interrupted.sending, null, { timeout: 2000 });
    assert.deepEqual(await page.evaluate(() => [interrupted.root.dataset.eswState, interrupted.queue.length]),
      ["disconnected", 1]);
    await page.evaluate(() => interrupted.online());
    await page.waitForFunction(() => interrupted.revision === 2 && !interrupted.sending);
    const events = await page.evaluate(() => sentEvents);
    assert.equal(events.length, 2);
    assert.deepEqual(events[1], events[0]);
    assert.equal(await page.evaluate(() => interrupted.queue.length), 0);
  } finally {
    await page.evaluate(() => {
      interrupted.dispose();
      interrupted.root.remove();
      window.fetch = savedFetch;
      delete window.interrupted;
      delete window.savedFetch;
      delete window.sentEvents;
    });
  }
  console.log("PASS: an interrupted POST retries its original ID and revision on reconnect");
}
