import { sb, BUCKET } from "./supabase.js";
import { $, esc, friendlyError, ptsHtml } from "./ui.js";
import { buildChallenge } from "./challenge.js";
import { hiddenName } from "./reactions.js";

// Montagsmaler:
//   bis 18 Uhr: geheimen Begriff zeichnen (Zeichen-Ansicht)
//   18–24 Uhr: Zeichnungen der anderen ansehen und den Begriff eintippen (ein Versuch pro Zeichnung)
//   ab Mitternacht: Bestenliste und Auflösung mit Namen
const T = {
  title: "Montagsmaler",
  intro: "Was ist auf der Zeichnung? Tipp den Begriff ein. Du hast pro Zeichnung einen Versuch.",
  card: (i, n) => "Zeichnung " + i + " von " + n,
  ph: "Dein Tipp",
  send: "Raten",
  right: "Richtig!",
  wrong: t => "Leider nein. Es war: " + t,
  next: "Weiter", done: "Fertig",
  none: "Niemand sonst hat etwas gezeichnet. Schade!",
  summary: (r, n) => "Du hast " + r + " von " + n + " Zeichnungen erkannt.",
  mine: n => !n ? "Deine eigene Zeichnung hat bisher noch niemand erkannt." : "Deine Zeichnung wurde bisher " + (n === 1 ? "einmal" : n + "-mal") + " erkannt.",
  missed: "Zeichnen ging nur bis 18 Uhr. Raten geht trotzdem.",
  later: "Die Bestenliste mit allen kommt morgen. Platz 1 bis 3 bekommt 3, 2 und 1 Punkt. Punkte gibt es für jede erkannte Zeichnung und dafür, wie oft deine Zeichnung erkannt wurde.",
  yours: "Deine Tipps",
  results: "Montagsmaler: Auflösung",
  board: "Bestenliste",
  boardNote: "Erkannt + wie oft die eigene Zeichnung erkannt wurde. Bei Gleichstand liegt vorn, wer zuerst fertig war.",
  all: "Alle Zeichnungen",
  found: n => n + "× erkannt",
  you: "Du",
  pts: p => p + (p === 1 ? " Punkt" : " Punkte"),
  nobody: "Niemand hat mitgemacht.",
};

export async function buildMontag(ctx) {
  const { overview } = ctx;
  if (overview.is_revealed) return results(ctx);
  if (overview.quiz_open) return play(ctx);
  return buildChallenge(ctx);
}

async function signed(paths) {
  if (!paths.length) return {};
  const { data } = await sb.storage.from(BUCKET).createSignedUrls(paths, 60 * 60);
  const map = {};
  (data || []).forEach(s => { if (s.signedUrl) map[s.path] = s.signedUrl; });
  return map;
}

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
  showCard();

  function showCard() {
    const it = open[idx];
    const nr = items.length - open.length + idx + 1;
    box.innerHTML =
      '<p class="quiz-count">' + T.card(nr, items.length) + "</p>" +
      '<img class="montag-img" alt="Zeichnung" src="' + esc(urls[it.path] || "") + '">' +
      '<form class="mform"><label class="sr" for="mIn">' + T.ph + '</label><input id="mIn" type="text" maxlength="80" autocomplete="off" placeholder="' + T.ph + '">' +
      '<button class="btn" type="submit">' + T.send + "</button></form>" +
      '<p class="feedback" aria-live="polite"></p>';
    const form = $(".mform", box), input = $("#mIn", box), fb = $(".feedback", box);
    form.addEventListener("submit", async e => {
      e.preventDefault();
      const g = input.value.trim();
      if (!g) { fb.textContent = "Tipp erst etwas ein."; fb.className = "feedback no"; return; }
      input.disabled = true; form.querySelector("button").disabled = true;
      const { data, error: e2 } = await sb.rpc("montag_guess", { d: day, k: it.k, g });
      if (e2 || !data || !data[0]) {
        fb.textContent = friendlyError(e2); fb.className = "feedback no";
        input.disabled = false; form.querySelector("button").disabled = false;
        return;
      }
      const r = data[0];
      it.guess = g; it.correct = r.correct; it.term = r.term;
      fb.textContent = r.correct ? T.right : T.wrong(r.term);
      fb.className = "feedback " + (r.correct ? "yes" : "no");
      const last = idx === open.length - 1;
      const nx = document.createElement("button");
      nx.type = "button"; nx.className = "btn"; nx.textContent = last ? T.done : T.next;
      nx.addEventListener("click", () => { if (last) summary(); else { idx++; showCard(); } });
      box.append(nx); nx.focus();
    });
    input.focus();
  }

  async function summary() {
    const { data: board } = await sb.rpc("montag_board", { d: day });
    const me = (board || []).find(r => r.is_me);
    const right = items.filter(i => i.correct).length;
    box.innerHTML =
      '<p class="quiz-sum">' + T.summary(right, items.length) + "</p>" +
      '<p class="note-inline">' + (overview.done ? T.mine(me ? me.erraten : 0) : T.missed) + "</p>" +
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

async function results({ day, body }) {
  body.innerHTML =
    '<p class="question">' + T.results + "</p>" +
    '<div class="gallery-head"><h3>' + T.board + '</h3></div><p class="note-inline">' + T.boardNote + '</p><ol class="answers board" id="mboard"><li class="note">Lädt …</li></ol>' +
    '<div class="gallery-head"><h3>' + T.all + '</h3></div><div class="gallery" id="mall"></div>';
  const [{ data: board }, { data: posts }, { data: terms }] = await Promise.all([
    sb.rpc("montag_board", { d: day }),
    sb.from("posts").select("user_id, path, profiles(name)").eq("day", day),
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
      " <small>(" + r.richtig + " + " + r.erraten + ")</small></span><i>" + (p ? ptsHtml(p) : "") + "</i>";
    ol.append(li);
  });
  const termOf = {}, foundOf = {};
  (terms || []).forEach(t => (termOf[t.user_id] = t.term));
  (board || []).forEach(r => (foundOf[r.user_id] = r.erraten));
  const urls = await signed((posts || []).map(p => p.path));
  const gal = $("#mall", body);
  (posts || []).forEach(p => {
    const fig = document.createElement("figure");
    const im = document.createElement("img"); im.src = urls[p.path] || ""; im.alt = "Zeichnung"; im.loading = "lazy";
    const cap = document.createElement("figcaption");
    cap.textContent = (p.profiles ? p.profiles.name : "") + ": " + (termOf[p.user_id] || "") + " · " + T.found(foundOf[p.user_id] || 0);
    fig.append(im, cap);
    gal.append(fig);
  });
  if (!gal.children.length) gal.innerHTML = '<p class="note">' + T.nobody + "</p>";
}
