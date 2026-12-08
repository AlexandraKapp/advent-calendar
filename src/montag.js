import { sb, BUCKET } from "./supabase.js";
import { state } from "./state.js";
import { $, esc, friendlyError, ptsHtml, onCleanup } from "./ui.js";
import { exportCanvas } from "./images.js";
import { hiddenName } from "./reactions.js";

// Montagsmaler:
//   bis 18 Uhr: 3 geheime Begriffe nacheinander zeichnen, je 90 Sekunden ab dem ersten Strich
//   18–24 Uhr: alle Zeichnungen der anderen raten, je 1 Minute und ein Versuch
//   ab Mitternacht: Bestenliste und Auflösung mit Namen
// Begriffe, Lösungen und Zeiten kommen nur vom Server.
const RATE_SEK = 60;
const T = {
  title: "Montagsmaler",
  drawIntro: s => "Du bekommst 3 geheime Begriffe und zeichnest sie nacheinander. Für jeden hast du " + s +
    " Sekunden ab dem ersten Strich. Mit ↩ nimmst du den letzten Strich zurück. Ab 18 Uhr raten alle je 2 zufällige Zeichnungen pro Person!",
  term: (i, n) => "Begriff " + i + " von " + n,
  secret: "Nicht verraten!",
  undo: "↩ Rückgängig",
  submit: "Abgeben", submitLast: "Abgeben und fertig",
  sending: "Wird gespeichert …",
  empty: "Erst zeichnen!",
  timeUp: "Zeit um!",
  preview: "Vorschau: Die Begriffe sind nur Beispiele, es wird nichts gespeichert.",
  drawnAll: "Alle 3 Zeichnungen sind gespeichert. Um 18 Uhr startet das Raten: Dann tippst du ein, was die anderen gezeichnet haben.",
  yourDrawings: "Deine Zeichnungen",
  noTerms: "Zeichnen ging nur bis 18 Uhr. Raten geht trotzdem.",
  intro: "Was ist auf der Zeichnung? Von jeder Person kommen 2 zufällige Zeichnungen (für alle dieselben), in deiner eigenen Reihenfolge. Pro Zeichnung hast du eine Minute und einen Versuch. Die Zeit läuft ab dem Anzeigen.",
  start: "Los geht's",
  card: (i, n) => "Zeichnung " + i + " von " + n,
  ph: "Dein Tipp",
  send: "Raten",
  right: "Richtig!",
  wrong: t => "Leider nein. Es war: " + t,
  late: t => "Zeit abgelaufen. Es war: " + t,
  next: "Weiter", done: "Fertig",
  none: "Niemand sonst hat etwas gezeichnet. Schade!",
  summary: (r, n) => "Du hast " + r + " von " + n + " Zeichnungen erkannt.",
  mine: n => !n ? "Deine Zeichnungen hat bisher noch niemand erkannt." : "Deine Zeichnungen wurden bisher " + (n === 1 ? "einmal" : n + "-mal") + " erkannt.",
  later: "Die Bestenliste mit allen kommt morgen. Platz 1 bis 3 bekommt 3, 2 und 1 Punkt. Punkte gibt es für jede erkannte Zeichnung und dafür, wie oft deine Zeichnungen erkannt wurden. Bei Gleichstand gewinnt, wer im Schnitt schneller richtig geraten hat.",
  yours: "Deine Tipps",
  results: "Montagsmaler: Auflösung",
  board: "Bestenliste",
  boardNote: "Erkannt + wie oft die eigenen Zeichnungen erkannt wurden. Bei Gleichstand liegt vorn, wer im Schnitt schneller richtig geraten hat.",
  avg: s => "⌀ " + String(s).replace(".", ",") + " s",
  all: "Alle Zeichnungen",
  found: n => n + "× erkannt",
  you: "Du",
  nobody: "Niemand hat mitgemacht.",
};

export async function buildMontag(ctx) {
  const { overview } = ctx;
  if (overview.is_revealed) return results(ctx);
  if (overview.quiz_open) return play(ctx);
  return draw(ctx);
}

async function signed(paths) {
  paths = paths.filter(Boolean);
  if (!paths.length) return {};
  const { data } = await sb.storage.from(BUCKET).createSignedUrls(paths, 60 * 60);
  const map = {};
  (data || []).forEach(s => { if (s.signedUrl) map[s.path] = s.signedUrl; });
  return map;
}

// Countdown-Anzeige (wie beim Film-Quiz): gibt stop() zurück
function countdown(box, secs, total, onEnd) {
  box.innerHTML = '<span class="cd-num"></span><div class="bar"><span></span></div>';
  const num = box.querySelector(".cd-num"), bar = box.querySelector(".bar span");
  const end = performance.now() + secs * 1000;
  let iv = null;
  const tick = () => {
    if (!box.isConnected) { clearInterval(iv); return; }
    const left = Math.max(0, end - performance.now());
    num.textContent = Math.ceil(left / 1000);
    bar.style.width = (left / (total * 1000)) * 100 + "%";
    box.classList.toggle("hot", left <= 10000);
    if (left <= 0) { clearInterval(iv); onEnd(); }
  };
  tick();
  iv = setInterval(tick, 100);
  onCleanup(() => clearInterval(iv));
  return () => clearInterval(iv);
}

// ---------- Zeichnen: 3 Begriffe nacheinander ----------
async function draw({ day, door, body, overview }) {
  const secs = door.seconds || 90;
  const preview = !overview.is_open;
  body.innerHTML =
    '<div class="emoji small">' + esc(door.emoji || "✏️") + '</div><p class="question">' + T.title + "</p>" +
    '<p class="note-inline">' + T.drawIntro(secs) + "</p>" +
    (preview ? '<p class="note-inline"><b>' + T.preview + "</b></p>" : "") +
    '<div id="mdraw" class="stack"><p class="note">Lädt …</p></div>' +
    '<p class="feedback" id="feedback" aria-live="polite"></p>';
  const box = $("#mdraw", body), fb = $("#feedback", body);
  const { data, error } = await sb.rpc("montag_meine", { d: day });
  if (error) { box.innerHTML = '<p class="note">' + esc(friendlyError(error)) + "</p>"; return; }
  const terms = data || [];
  if (!terms.length) { box.innerHTML = '<p class="note">' + T.noTerms + "</p>"; return; }
  const doneSlots = new Set(terms.filter(t => t.fertig).map(t => t.slot));
  let i = terms.findIndex(t => !t.fertig);
  if (i < 0) return allDone();
  slot();

  function slot() {
    const t = terms[i], last = terms.slice(i + 1).every(x => doneSlots.has(x.slot));
    fb.textContent = ""; fb.className = "feedback";
    box.innerHTML =
      '<p class="quiz-count">' + T.term(t.slot, terms.length) + "</p>" +
      '<p class="question">Zeichne: <b class="who">' + esc(t.term) + "</b></p><p class=\"note-inline\">" + T.secret + "</p>" +
      '<div class="pad-wrap"><canvas id="pad" width="800" height="800" aria-label="Zeichenfläche"></canvas><span class="timer" id="timer">' + secs + " s</span></div>" +
      '<div class="tools" id="tools"></div>' +
      '<div class="montag-btns"><button class="btn ghost" id="undoBtn" type="button" disabled>' + T.undo + "</button>" +
      '<button class="btn" id="sendBtn" type="button">' + (last ? T.submitLast : T.submit) + "</button></div>";
    const pad = setupPad(box, secs, () => send(true));
    let sending = false;
    $("#sendBtn", box).addEventListener("click", () => send(false));

    async function send(auto) {
      if (sending) return;
      if (!pad.isDirty() && !auto) { fb.textContent = T.empty; fb.className = "feedback no"; return; }
      sending = true; pad.stop();
      const btn = $("#sendBtn", box); btn.disabled = true; btn.textContent = T.sending;
      if (auto) { fb.textContent = T.timeUp; fb.className = "feedback"; }
      if (!preview) {
        let path = null;
        if (pad.isDirty()) {
          path = day + "/" + state.userId + "/m" + t.slot + "-" + crypto.randomUUID() + ".jpg";
          const up = await sb.storage.from(BUCKET).upload(path, await exportCanvas(pad.canvas), { contentType: "image/jpeg", upsert: false });
          if (up.error) { fb.textContent = friendlyError(up.error); fb.className = "feedback no"; sending = false; btn.disabled = false; btn.textContent = T.submit; return; }
        }
        const { error: e } = await sb.rpc("montag_abgeben", { d: day, s: t.slot, p: path });
        if (e) {
          if (path) await sb.storage.from(BUCKET).remove([path]);
          fb.textContent = friendlyError(e); fb.className = "feedback no";
          if (!/schon abgegeben/.test(e.message || "")) { sending = false; btn.disabled = false; btn.textContent = T.submit; return; }
        }
        t.fertig = true; t.path = path;
      }
      doneSlots.add(t.slot);
      i = terms.findIndex(x => !doneSlots.has(x.slot));
      if (i < 0) { overview.done = true; return allDone(); }
      setTimeout(slot, auto ? 900 : 0);
    }
  }

  async function allDone() {
    fb.textContent = "";
    const mine = terms.filter(t => t.path);
    const urls = await signed(mine.map(t => t.path));
    box.innerHTML = '<p class="note">' + T.drawnAll + "</p>" +
      (mine.length ? '<div class="gallery-head"><h3>' + T.yourDrawings + '</h3></div><div class="gallery" id="mmine"></div>' : "");
    const gal = $("#mmine", box);
    mine.forEach(t => {
      const fig = document.createElement("figure");
      const im = document.createElement("img"); im.src = urls[t.path] || ""; im.alt = "Deine Zeichnung: " + t.term;
      const cap = document.createElement("figcaption"); cap.textContent = t.term;
      fig.append(im, cap); gal.append(fig);
    });
  }
}

// Zeichenfläche: Countdown ab dem ersten Strich, Rückgängig nimmt den letzten Strich zurück
function setupPad(root, secs, onTimeUp) {
  const cv = $("#pad", root), cx = cv.getContext("2d");
  const timerEl = $("#timer", root), tools = $("#tools", root), undoBtn = $("#undoBtn", root);
  const pens = ["#1b1030", "#ff3ea5", "#00bfc4", "#ffcc1a", "#3ddc84", "#7b4dff"];
  const strokes = [];
  let color = pens[0], cur = null, started = false, over = false, left = secs, iv = null;

  const bg = () => { cx.fillStyle = "#fffaf0"; cx.fillRect(0, 0, cv.width, cv.height); };
  function paint(s) {
    cx.fillStyle = s.c; cx.beginPath(); cx.arc(s.p[0].x, s.p[0].y, 5, 0, Math.PI * 2); cx.fill();
    cx.strokeStyle = s.c; cx.lineWidth = 11; cx.lineCap = "round"; cx.lineJoin = "round";
    cx.beginPath(); cx.moveTo(s.p[0].x, s.p[0].y);
    for (let k = 1; k < s.p.length; k++) cx.lineTo(s.p[k].x, s.p[k].y);
    cx.stroke();
  }
  const redraw = () => { bg(); strokes.forEach(paint); };
  bg();

  pens.forEach((p, k) => {
    const b = document.createElement("button");
    b.type = "button"; b.className = "pen" + (k === 0 ? " on" : ""); b.style.background = p;
    b.setAttribute("aria-label", "Farbe " + (k + 1));
    b.addEventListener("click", () => { color = p; tools.querySelectorAll(".pen").forEach(x => x.classList.remove("on")); b.classList.add("on"); });
    tools.append(b);
  });

  function stop() { clearInterval(iv); over = true; cur = null; cv.classList.add("done"); undoBtn.disabled = true; }
  function startTimer() {
    if (started) return; started = true;
    iv = setInterval(() => {
      left--; timerEl.textContent = left + " s";
      timerEl.classList.toggle("hot", left <= 10);
      if (left <= 0) { stop(); timerEl.textContent = T.timeUp; onTimeUp(); }
    }, 1000);
  }
  const pos = e => {
    const rc = cv.getBoundingClientRect();
    return { x: (e.clientX - rc.left) * cv.width / rc.width, y: (e.clientY - rc.top) * cv.height / rc.height };
  };
  cv.addEventListener("pointerdown", e => {
    if (over) return;
    e.preventDefault(); cv.setPointerCapture(e.pointerId);
    startTimer();
    cur = { c: color, p: [pos(e)] };
    strokes.push(cur); paint(cur);
    undoBtn.disabled = false;
  });
  cv.addEventListener("pointermove", e => {
    if (!cur || over) return;
    const a = cur.p[cur.p.length - 1], b = pos(e);
    cur.p.push(b);
    cx.strokeStyle = cur.c; cx.lineWidth = 11; cx.lineCap = "round"; cx.lineJoin = "round";
    cx.beginPath(); cx.moveTo(a.x, a.y); cx.lineTo(b.x, b.y); cx.stroke();
  });
  ["pointerup", "pointercancel", "pointerleave"].forEach(t => cv.addEventListener(t, () => { cur = null; }));
  undoBtn.addEventListener("click", () => {
    if (over || !strokes.length) return;
    strokes.pop(); redraw();
    undoBtn.disabled = !strokes.length;
  });
  onCleanup(() => clearInterval(iv));
  return { canvas: cv, isDirty: () => strokes.length > 0, stop };
}

// ---------- Raten: 1 Minute pro Zeichnung ----------
async function play({ day, body, overview }) {
  body.innerHTML = '<p class="question">' + T.title + '</p><p class="note-inline">' + T.intro + '</p><div id="mquiz" class="quiz"></div>';
  const box = $("#mquiz", body);
  const { data: items, error } = await sb.rpc("montag_items", { d: day });
  if (error) { box.innerHTML = '<p class="note">' + esc(friendlyError(error)) + "</p>"; return; }
  if (!items.length) { box.innerHTML = '<p class="note">' + T.none + "</p>"; return; }
  const urls = await signed(items.map(i => i.path));
  const open = items.filter(i => i.guess === null);
  let idx = 0;
  if (!open.length) return summary();
  if (open.length === items.length && open[0].left_secs >= RATE_SEK) {
    box.innerHTML = '<button class="btn" type="button" id="goM">' + T.start + "</button>";
    $("#goM", box).addEventListener("click", showCard, { once: true });
  } else showCard();

  async function showCard() {
    const it = open[idx];
    const nr = items.length - open.length + idx + 1;
    const { data: left, error: e0 } = await sb.rpc("montag_zeigen", { d: day, k: it.k });
    if (e0) { box.innerHTML = '<p class="note">' + esc(friendlyError(e0)) + "</p>"; return; }
    box.innerHTML =
      '<p class="quiz-count">' + T.card(nr, items.length) + "</p>" +
      '<div class="countdown" id="mcd"></div>' +
      '<img class="montag-img" alt="Zeichnung" src="' + esc(urls[it.path] || "") + '">' +
      '<form class="mform"><label class="sr" for="mIn">' + T.ph + '</label><input id="mIn" type="text" maxlength="80" autocomplete="off" placeholder="' + T.ph + '">' +
      '<button class="btn" type="submit">' + T.send + "</button></form>" +
      '<p class="feedback" aria-live="polite"></p>';
    const form = $(".mform", box), input = $("#mIn", box), fb = $(".feedback", box);
    let sent = false, stop = () => {};

    async function send(auto) {
      if (sent) return;
      const g = input.value.trim();
      if (!g && !auto) { fb.textContent = "Tipp erst etwas ein."; fb.className = "feedback no"; input.focus(); return; }
      sent = true; stop();
      input.disabled = true; form.querySelector("button").disabled = true;
      const { data, error: e2 } = await sb.rpc("montag_guess", { d: day, k: it.k, g });
      if (e2 || !data || !data[0]) {
        fb.textContent = friendlyError(e2); fb.className = "feedback no";
        sent = false; input.disabled = false; form.querySelector("button").disabled = false;
        return;
      }
      const r = data[0];
      it.guess = g || "⏱"; it.correct = r.correct; it.term = r.term;
      $("#mcd", box).hidden = true;
      fb.textContent = r.correct ? T.right : auto || !g ? T.late(r.term) : T.wrong(r.term);
      fb.className = "feedback " + (r.correct ? "yes" : "no");
      const last = idx === open.length - 1;
      const nx = document.createElement("button");
      nx.type = "button"; nx.className = "btn"; nx.textContent = last ? T.done : T.next;
      nx.addEventListener("click", () => { if (last) summary(); else { idx++; showCard(); } });
      box.append(nx); nx.focus();
    }
    form.addEventListener("submit", e => { e.preventDefault(); send(false); });
    if (left <= 0) { send(true); return; } // Minute schon vorbei (z. B. Fenster zwischendurch geschlossen)
    stop = countdown($("#mcd", box), left, RATE_SEK, () => send(true));
    input.focus();
  }

  async function summary() {
    const [{ data: board }, { data: own }] = await Promise.all([
      sb.rpc("montag_board", { d: day }), sb.rpc("montag_reveal", { d: day }),
    ]);
    const me = (board || []).find(r => r.is_me);
    const right = items.filter(i => i.correct).length;
    box.innerHTML =
      '<p class="quiz-sum">' + T.summary(right, items.length) + "</p>" +
      '<p class="note-inline">' + ((own || []).length ? T.mine(me ? me.erraten : 0) : T.noTerms) + "</p>" +
      '<p class="note-inline">' + T.later + "</p>" +
      '<div class="gallery-head"><h3>' + T.yours + '</h3></div><div class="gallery" id="mmine"></div>';
    const gal = $("#mmine", box);
    items.forEach(i => {
      const fig = document.createElement("figure");
      const im = document.createElement("img"); im.src = urls[i.path] || ""; im.alt = "Zeichnung"; im.loading = "lazy";
      const cap = document.createElement("figcaption");
      cap.append(hiddenName(), ": " + (i.term || "") + " " + (i.correct ? "✔" : "✘"));
      fig.append(im, cap);
      gal.append(fig);
    });
  }
}

// ---------- Auflösung nach Mitternacht ----------
async function results({ day, body }) {
  body.innerHTML =
    '<p class="question">' + T.results + "</p>" +
    '<div class="gallery-head"><h3>' + T.board + '</h3></div><p class="note-inline">' + T.boardNote + '</p><ol class="answers board" id="mboard"><li class="note">Lädt …</li></ol>' +
    '<div class="gallery-head"><h3>' + T.all + '</h3></div><div class="gallery" id="mall"></div>';
  const [{ data: board }, { data: drawings }] = await Promise.all([
    sb.rpc("montag_board", { d: day }),
    sb.rpc("montag_reveal", { d: day }),
  ]);
  const ol = $("#mboard", body);
  ol.innerHTML = "";
  const rows = (board || []).filter(r => r.gesamt > 0);
  if (!rows.length) ol.innerHTML = '<li class="note">' + T.nobody + "</li>";
  rows.forEach(r => {
    const li = document.createElement("li");
    if (r.is_me) li.className = "me";
    const p = r.platz <= 3 ? 4 - r.platz : 0;
    li.innerHTML = '<b class="rank">' + r.platz + ".</b><span>" + esc(r.is_me ? T.you : r.name) +
      " <small>(" + r.richtig + " + " + r.erraten + (r.schnitt != null ? " · " + T.avg(r.schnitt) : "") + ")</small></span><i>" + (p ? ptsHtml(p) : "") + "</i>";
    ol.append(li);
  });
  const list = drawings || [];
  const urls = await signed(list.map(d => d.path));
  const gal = $("#mall", body);
  list.forEach(d => {
    const fig = document.createElement("figure");
    const im = document.createElement("img"); im.src = urls[d.path] || ""; im.alt = "Zeichnung: " + d.term; im.loading = "lazy";
    const cap = document.createElement("figcaption");
    cap.textContent = (d.user_id === state.userId ? T.you : d.name) + ": " + d.term + " · " + T.found(d.erkannt);
    fig.append(im, cap);
    gal.append(fig);
  });
  if (!gal.children.length) gal.innerHTML = '<p class="note">' + T.nobody + "</p>";
}
