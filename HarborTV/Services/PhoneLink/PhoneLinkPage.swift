import Foundation

/// The page the phone opens. Self-contained: no fonts, scripts or images are loaded from anywhere but this string.
enum PhoneLinkPage {
    static func html() -> String {
        let keys = PhoneLinkKey.allCases.map { ["id": $0.id, "label": $0.label, "hint": $0.hint, "debrid": $0.isDebrid] as [String: Any] }
        let data = (try? JSONSerialization.data(withJSONObject: keys)) ?? Data("[]".utf8)
        // "</" never appears in the key list, but escape it anyway so the JSON can never close the script element.
        let json = (String(data: data, encoding: .utf8) ?? "[]").replacingOccurrences(of: "</", with: "<\\/")
        return template.replacingOccurrences(of: "__HARBOR_KEYS__", with: json)
    }

    private static let template = #"""
<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
<meta name="color-scheme" content="dark">
<meta name="theme-color" content="#111214">
<meta name="referrer" content="no-referrer">
<title>Harbor</title>
<style>
:root{--canvas:#111214;--surface:#1a1b1e;--elevated:#25262a;--raised:#313236;--ink:#f4f5f7;--muted:#abadb3;--subtle:#74767c;--edge:rgba(120,123,130,.35);--accent:#f0a24e;--accent-soft:rgba(240,162,78,.16);--danger:#e06a5c;--ok:#6fcf97}
*{box-sizing:border-box}
html{-webkit-text-size-adjust:100%}
body{margin:0;background:var(--canvas);color:var(--ink);font:16px/1.45 -apple-system,BlinkMacSystemFont,"Segoe UI",Roboto,system-ui,sans-serif;-webkit-tap-highlight-color:transparent}
main{max-width:560px;margin:0 auto;padding:max(18px,env(safe-area-inset-top)) max(16px,env(safe-area-inset-right)) calc(40px + env(safe-area-inset-bottom)) max(16px,env(safe-area-inset-left));display:flex;flex-direction:column;gap:14px}
header{display:flex;align-items:center;justify-content:space-between;padding:4px 2px 2px}
h1{font-size:24px;font-weight:800;letter-spacing:-.02em;margin:0}
h2{font-size:18px;font-weight:700;margin:0 0 4px}
p{margin:0 0 12px;color:var(--muted);font-size:14.5px}
.pill{display:inline-flex;align-items:center;gap:8px;font-size:13px;font-weight:600;color:var(--muted);background:var(--surface);border:1px solid var(--edge);border-radius:999px;padding:6px 12px}
.dot{width:8px;height:8px;border-radius:50%;background:var(--subtle)}
.pill.on .dot{background:var(--ok)}
.pill.off .dot{background:var(--danger)}
section{background:var(--surface);border:1px solid var(--edge);border-radius:18px;padding:18px 16px}
section.wanted{border-color:var(--accent);background:linear-gradient(var(--accent-soft),var(--accent-soft)),var(--surface);order:-1}
label{display:block;font-size:13px;font-weight:600;color:var(--muted);margin:10px 0 6px}
input,textarea{width:100%;background:var(--canvas);color:var(--ink);border:1px solid var(--edge);border-radius:12px;padding:13px 14px;font:inherit;font-size:16px;outline:none;-webkit-appearance:none;appearance:none}
textarea{min-height:76px;resize:vertical}
input:focus,textarea:focus{border-color:var(--accent)}
button{font:inherit;font-weight:700;font-size:16px;color:#17130c;background:var(--accent);border:0;border-radius:999px;padding:13px 20px;min-height:48px;cursor:pointer;touch-action:manipulation}
button.quiet{background:var(--raised);color:var(--ink)}
button:disabled{opacity:.5}
button:active{transform:scale(.98)}
.actions{display:flex;gap:10px;margin-top:14px}
.actions button{flex:1}
.tabs{display:flex;gap:8px;margin:4px 0 4px}
.tabs button{flex:1;min-height:40px;padding:8px 12px;font-size:14px;background:var(--raised);color:var(--muted)}
.tabs button.sel{background:var(--ink);color:var(--canvas)}
.note{font-size:13.5px;color:var(--muted);background:var(--canvas);border-radius:12px;padding:12px 14px;margin:0 0 4px}
.note ol{margin:6px 0 0;padding-left:20px}
.note li{margin:3px 0}
.msg{display:none;align-items:center;gap:12px;margin-top:14px;padding:12px 14px;border-radius:12px;font-size:14.5px;font-weight:600;background:var(--elevated);overflow-wrap:anywhere}
.msg.show{display:flex}
.msg.ok{color:var(--ok)}
.msg.bad{color:var(--danger)}
.msg.busy{color:var(--muted)}
.msg img{width:40px;height:40px;border-radius:9px;object-fit:contain;background:var(--canvas);flex:none}
.msg small{display:block;color:var(--muted);font-weight:500}
.keyrow{display:flex;gap:8px;align-items:center}
.keyrow input{flex:1;min-width:0}
.keyrow button{flex:none;padding:12px 16px}
.hint{font-size:12.5px;color:var(--subtle);margin:5px 0 0}
h3{font-size:13px;font-weight:700;letter-spacing:.08em;text-transform:uppercase;color:var(--subtle);margin:18px 0 0}
.hidden{display:none!important}
#pair{position:fixed;inset:0;background:var(--canvas);display:flex;align-items:center;justify-content:center;padding:24px;z-index:5}
#pair .box{width:100%;max-width:360px;text-align:center}
#pair input{font-size:34px;font-weight:800;letter-spacing:.4em;text-align:center;padding:16px 8px 16px calc(8px + .4em);margin:10px 0 14px}
#pair button{width:100%}
#pairmsg{min-height:22px;margin-top:12px;color:var(--danger);font-size:14.5px;font-weight:600}
@media (prefers-reduced-motion:reduce){button:active{transform:none}}
</style>
</head>
<body>
<div id="pair">
  <div class="box">
    <h1>Harbor</h1>
    <p style="margin-top:8px">Enter the 4-digit code shown on your TV.</p>
    <form id="pairform" autocomplete="off">
      <input id="code" inputmode="numeric" pattern="[0-9]*" maxlength="4" autocomplete="one-time-code" aria-label="Pairing code" placeholder="••••">
      <button id="pairbtn" type="submit">Connect</button>
    </form>
    <div id="pairmsg" role="status"></div>
  </div>
</div>

<main id="app" class="hidden">
  <header>
    <h1>Harbor</h1>
    <span id="link" class="pill on"><span class="dot"></span><span id="linktext">Connected to TV</span></span>
  </header>

  <section id="s-backup" class="hidden">
    <h2>Backup</h2>
    <p>Keep a copy of your Apple TV's settings on this phone, or put one back.</p>
    <div class="actions"><button type="button" id="backup-save">Save a backup</button><button type="button" id="backup-load" class="quiet">Restore one</button></div>
    <input id="backup-file" class="hidden" type="file" accept=".json,application/json" aria-label="Backup file">
    <div id="backup-msg" class="msg" role="status"></div>
  </section>

  <section id="s-install">
    <h2>Install an addon</h2>
    <p>Paste an addon's install link and it is added on your TV.</p>
    <div class="note">Most addons are set up on their own web page:
      <ol>
        <li>Open the addon's configure page in this browser.</li>
        <li>Choose your options, then long-press its Install button.</li>
        <li>Copy the link, come back here and paste it.</li>
      </ol>
    </div>
    <form data-api="install">
      <label for="addon-url">Manifest or stremio:// link</label>
      <textarea id="addon-url" name="url" rows="2" autocapitalize="none" autocorrect="off" spellcheck="false" placeholder="https://…/manifest.json"></textarea>
      <div class="actions"><button type="submit">Install on TV</button></div>
      <div class="msg" role="status"></div>
    </form>
  </section>

  <section id="s-manga">
    <h2>Add extensions</h2>
    <p>Paste the link to an extension, or to a list of them, for films, anime, manga, novels or video sites. Your TV shows the address and asks before it opens it.</p>
    <form data-api="manga">
      <label for="manga-url">Extension link</label>
      <textarea id="manga-url" name="url" rows="2" autocapitalize="none" autocorrect="off" spellcheck="false" placeholder="https://…/manifest.json"></textarea>
      <div class="actions"><button type="submit">Send to TV</button></div>
      <div class="msg" role="status"></div>
    </form>
  </section>

  <section id="s-text">
    <h2>Send text to the TV</h2>
    <p id="text-info">When you choose Type on phone next to a field on the TV, what you type here lands in it.</p>
    <form data-api="text">
      <label for="text-value" id="text-label">Text</label>
      <input id="text-value" name="text" type="text" autocapitalize="none" autocorrect="off" spellcheck="false" enterkeyhint="send">
      <div class="actions"><button type="submit" id="text-send" disabled>Send to TV</button></div>
      <div class="msg" role="status"></div>
    </form>
  </section>

  <section id="s-playlist">
    <h2>Add a Live TV playlist</h2>
    <p>From your IPTV provider: an M3U address or an Xtream login.</p>
    <div class="tabs" role="tablist">
      <button type="button" class="sel" data-kind="m3u" role="tab">M3U</button>
      <button type="button" data-kind="xtream" role="tab">Xtream</button>
    </div>
    <form data-api="playlist">
      <input type="hidden" name="kind" value="m3u">
      <label for="pl-name">Name</label>
      <input id="pl-name" name="name" type="text" maxlength="80" placeholder="My playlist">
      <div data-for="m3u">
        <label for="pl-url">M3U address</label>
        <input id="pl-url" name="url" type="url" inputmode="url" autocapitalize="none" autocorrect="off" spellcheck="false" placeholder="http://…/playlist.m3u">
      </div>
      <div data-for="xtream" class="hidden">
        <label for="pl-server">Server</label>
        <input id="pl-server" name="server" type="url" inputmode="url" autocapitalize="none" autocorrect="off" spellcheck="false" placeholder="http://provider.example:8080">
        <label for="pl-user">Username</label>
        <input id="pl-user" name="username" type="text" autocapitalize="none" autocorrect="off" spellcheck="false" autocomplete="off">
        <label for="pl-pass">Password</label>
        <input id="pl-pass" name="password" type="password" autocomplete="off">
      </div>
      <div class="actions"><button type="submit">Add to TV</button></div>
      <div class="msg" role="status"></div>
    </form>
  </section>

  <section id="s-keys">
    <h2>API keys</h2>
    <p>Paste a key and save it. Keys are stored on your TV only.</p>
    <div id="keys"></div>
  </section>
</main>

<script>
(function(){
"use strict";
var KEYS = __HARBOR_KEYS__;
var token = new URLSearchParams(location.search).get("t") || "";
var store = (function(){ try { sessionStorage.getItem("x"); return sessionStorage; } catch (e) { return null; } })();
var sessionKey = "harbor.session." + token;
var session = store ? store.getItem(sessionKey) || "" : "";
var pending = null, misses = 0, timer = null;
function $(id){ return document.getElementById(id); }

function api(path, body){
  var headers = {"X-Harbor-Token": token};
  if (session) headers["X-Harbor-Session"] = session;
  var init = {method: body ? "POST" : "GET", headers: headers, cache: "no-store"};
  if (body) { headers["Content-Type"] = "application/json"; init.body = JSON.stringify(body); }
  return fetch(path, init).then(function(res){
    return res.json().catch(function(){ return {ok:false, message: res.status === 403 ? "This link expired. Scan the QR code on your TV again." : "The TV sent an answer this page could not read."}; })
      .then(function(data){ data.status = res.status; return data; });
  });
}

function setLink(on, text){
  $("link").className = "pill " + (on ? "on" : "off");
  $("linktext").textContent = text;
}

function showPair(message){
  session = "";
  if (store) store.removeItem(sessionKey);
  clearTimeout(timer);
  $("app").classList.add("hidden");
  $("pair").classList.remove("hidden");
  $("pairmsg").textContent = message || "";
  $("code").value = "";
  $("code").focus();
}

function showApp(){
  $("pair").classList.add("hidden");
  $("app").classList.remove("hidden");
  poll();
}

$("pairform").addEventListener("submit", function(e){
  e.preventDefault();
  var code = $("code").value.replace(/\D/g, "");
  if (code.length !== 4) { $("pairmsg").textContent = "The code has 4 digits."; return; }
  $("pairbtn").disabled = true;
  api("/api/pair", {code: code}).then(function(data){
    if (data.ok && data.session) {
      session = data.session;
      if (store) store.setItem(sessionKey, session);
      showApp();
    } else {
      $("pairmsg").textContent = data.message || "That did not work.";
      $("code").value = "";
    }
  }).catch(function(){
    $("pairmsg").textContent = "Can't reach the TV. Is this phone on the same Wi-Fi?";
  }).then(function(){ $("pairbtn").disabled = false; });
});
$("code").addEventListener("input", function(){
  if (this.value.replace(/\D/g, "").length === 4) $("pairform").requestSubmit ? $("pairform").requestSubmit() : $("pairbtn").click();
});

function applyState(data){
  if (data.ok) $("s-backup").classList.toggle("hidden", !data.backup), $("s-backup").classList.toggle("wanted", !!data.backup);
  var want = data.text || null;
  var changed = (want && want.id) !== (pending && pending.id);
  pending = want;
  var box = $("text-value");
  $("s-text").classList.toggle("wanted", !!want);
  $("text-send").disabled = !want;
  if (want) {
    $("text-info").textContent = "Your TV is asking for:";
    $("text-label").textContent = want.prompt;
    box.type = want.secure ? "password" : "text";
    if (changed) { box.value = ""; window.scrollTo(0, 0); box.focus(); }
  } else {
    $("text-info").textContent = "When you choose Type on phone next to a field on the TV, what you type here lands in it.";
    $("text-label").textContent = "Text";
    box.type = "text";
  }
}

function poll(){
  clearTimeout(timer);
  if (!session) return;
  if (document.hidden) { timer = setTimeout(poll, 1500); return; }
  api("/api/state").then(function(data){
    if (data.status === 401) { showPair("Enter the code on your TV to reconnect."); return; }
    if (data.status === 403) { setLink(false, "Link expired"); showPair("This link expired. Scan the QR code on your TV again."); return; }
    if (data.ok) { misses = 0; setLink(true, "Connected to TV"); applyState(data); }
    timer = setTimeout(poll, 1500);
  }).catch(function(){
    misses += 1;
    if (misses >= 2) setLink(false, "TV not reachable");
    timer = setTimeout(poll, 2500);
  });
}
document.addEventListener("visibilitychange", function(){ if (!document.hidden) poll(); });

function report(el, kind, data){
  el.className = "msg show " + kind;
  el.textContent = "";
  if (data && data.image && /^https:\/\//i.test(data.image)) {
    var img = document.createElement("img");
    img.alt = "";
    img.referrerPolicy = "no-referrer";
    img.onerror = function(){ img.remove(); };
    img.src = data.image;
    el.appendChild(img);
  }
  var text = document.createElement("span");
  text.textContent = (data && data.message) || "";
  if (data && data.title && data.message.indexOf(data.title) < 0) {
    var small = document.createElement("small");
    small.textContent = data.title;
    text.appendChild(small);
  }
  el.appendChild(text);
}

function send(form, path, body, busy){
  var msg = form.querySelector(".msg");
  var button = form.querySelector("button[type=submit]");
  button.disabled = true;
  report(msg, "busy", {message: busy});
  return api(path, body).then(function(data){
    if (data.status === 401) { showPair("Enter the code on your TV to reconnect."); return data; }
    report(msg, data.ok ? "ok" : "bad", data);
    return data;
  }).catch(function(){
    var data = {ok:false, message:"Can't reach the TV. Is this phone on the same Wi-Fi?"};
    report(msg, "bad", data);
    return data;
  }).then(function(data){ button.disabled = false; return data; });
}

function fields(form){
  var out = {};
  Array.prototype.forEach.call(form.elements, function(el){ if (el.name) out[el.name] = el.value; });
  return out;
}

document.querySelector("form[data-api=install]").addEventListener("submit", function(e){
  e.preventDefault();
  var form = this;
  send(form, "/api/install", {url: form.elements.url.value.trim()}, "Installing on your TV…").then(function(data){
    if (data.ok) form.elements.url.value = "";
  });
});

document.querySelector("form[data-api=manga]").addEventListener("submit", function(e){
  e.preventDefault();
  var form = this;
  send(form, "/api/manga", {url: form.elements.url.value.trim()}, "Sending to your TV…").then(function(data){
    if (data.ok) form.elements.url.value = "";
  });
});

document.querySelector("form[data-api=text]").addEventListener("submit", function(e){
  e.preventDefault();
  var form = this;
  if (!pending) return;
  send(form, "/api/text", {text: form.elements.text.value, id: pending.id}, "Sending…").then(function(data){
    if (data.ok) { form.elements.text.value = ""; applyState({}); }
    else { $("text-send").disabled = !pending; }
  });
});

var playlistForm = document.querySelector("form[data-api=playlist]");
Array.prototype.forEach.call(document.querySelectorAll(".tabs button"), function(tab){
  tab.addEventListener("click", function(){
    var kind = tab.getAttribute("data-kind");
    playlistForm.elements.kind.value = kind;
    Array.prototype.forEach.call(document.querySelectorAll(".tabs button"), function(b){ b.classList.toggle("sel", b === tab); });
    Array.prototype.forEach.call(playlistForm.querySelectorAll("[data-for]"), function(group){
      group.classList.toggle("hidden", group.getAttribute("data-for") !== kind);
    });
  });
});
playlistForm.addEventListener("submit", function(e){
  e.preventDefault();
  var form = this, all = fields(form), body = {kind: all.kind, name: all.name};
  if (all.kind === "xtream") { body.server = all.server; body.username = all.username; body.password = all.password; }
  else { body.url = all.url; }
  send(form, "/api/playlist", body, "Adding to your TV…").then(function(data){
    if (data.ok) { form.reset(); form.elements.kind.value = all.kind; }
  });
});

$("backup-save").addEventListener("click", function(){
  var button = this, msg = $("backup-msg");
  button.disabled = true;
  report(msg, "busy", {message: "Asking your TV…"});
  api("/api/backup", {}).then(function(data){
    if (data.status === 401) { showPair("Enter the code on your TV to reconnect."); return; }
    if (data.status !== 200) { report(msg, "bad", data); return; }
    delete data.status;
    var link = document.createElement("a"), address = URL.createObjectURL(new Blob([JSON.stringify(data)], {type: "application/json"}));
    link.href = address;
    link.download = "Harbor-Apple-TV-" + new Date().toISOString().slice(0, 10) + ".json";
    document.body.appendChild(link);
    link.click();
    link.remove();
    setTimeout(function(){ URL.revokeObjectURL(address); }, 60000);
    report(msg, "ok", {message: "Saved to your phone's downloads."});
  }).catch(function(){ report(msg, "bad", {message: "Can't reach the TV. Is this phone on the same Wi-Fi?"}); })
    .then(function(){ button.disabled = false; });
});
$("backup-load").addEventListener("click", function(){ $("backup-file").click(); });
$("backup-file").addEventListener("change", function(){
  var file = this.files && this.files[0], msg = $("backup-msg");
  this.value = "";
  if (!file) return;
  if (file.size > 2000000) { report(msg, "bad", {message: "That file is too big to be a Harbor backup."}); return; }
  file.text().then(function(text){ return JSON.parse(text); }).then(function(backup){
    report(msg, "busy", {message: "Sending to your TV…"});
    return api("/api/restore", backup).then(function(data){
      if (data.status === 401) { showPair("Enter the code on your TV to reconnect."); return; }
      report(msg, data.ok ? "ok" : "bad", data);
    }, function(){ report(msg, "bad", {message: "Can't reach the TV. Is this phone on the same Wi-Fi?"}); });
  }, function(){ report(msg, "bad", {message: "That file is not a Harbor backup."}); });
});

(function buildKeys(){
  var host = $("keys"), debridHeader = false;
  KEYS.forEach(function(key){
    if (key.debrid && !debridHeader) {
      debridHeader = true;
      var h = document.createElement("h3");
      h.textContent = "Debrid";
      host.appendChild(h);
    }
    var form = document.createElement("form");
    form.autocomplete = "off";
    var label = document.createElement("label");
    label.textContent = key.label;
    label.htmlFor = "key-" + key.id;
    var row = document.createElement("div");
    row.className = "keyrow";
    var input = document.createElement("input");
    input.id = "key-" + key.id;
    input.type = "text";
    input.autocapitalize = "none";
    input.spellcheck = false;
    input.setAttribute("autocorrect", "off");
    input.setAttribute("autocomplete", "off");
    input.placeholder = "Paste key";
    var button = document.createElement("button");
    button.type = "submit";
    button.className = "quiet";
    button.textContent = "Save";
    row.appendChild(input);
    row.appendChild(button);
    var hint = document.createElement("div");
    hint.className = "hint";
    hint.textContent = key.hint;
    var msg = document.createElement("div");
    msg.className = "msg";
    msg.setAttribute("role", "status");
    form.appendChild(label);
    form.appendChild(row);
    if (!key.debrid) form.appendChild(hint);
    form.appendChild(msg);
    form.addEventListener("submit", function(e){
      e.preventDefault();
      var value = input.value.trim();
      if (!value) { report(msg, "bad", {message: "Paste the key first."}); return; }
      send(form, "/api/key", {name: key.id, value: value}, "Saving…").then(function(data){
        if (data.ok) input.value = "";
      });
    });
    host.appendChild(form);
  });
})();

if (!token) {
  $("pairmsg").textContent = "Scan the QR code on your TV to open this page.";
  $("pairbtn").disabled = true;
} else if (session) {
  showApp();
} else {
  $("code").focus();
}
})();
</script>
</body>
</html>
"""#
}
