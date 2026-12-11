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
    document.removeEventListener("click", stop);
    client.apply({ revision: 5, render: { dynamics: {} }, navigation: { kind: "redirect", url: "/done?from=live" } });
    client.dispose();
    root.remove();
    history.replaceState(null, "", "/");
    return { next, first, modified, foreign, back, forward, hash, pushed, duplicate, replaced, refused };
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
  console.log("PASS: esw-patch push and replace, modified and foreign clicks, back/forward, fragments, server patch, replace, redirect");
}
