import { sb } from "./supabase.js";
import { $, esc, friendlyError, ptsHtml } from "./ui.js";

// Film-Quiz: mehrere Emoji-Filme nacheinander, pro Film 20 Sekunden, ein Versuch.
// Filme und Lösungen kommen nur vom Server (film_next / film_answer), nie aus dem Code.
const T = {
  intro: n => "Erkenne " + n + " Filme an ihren Emojis. Für jeden Film hast du 20 Sekunden und einen Versuch.",
  start: "Los geht's",
  startNote: "Die Zeit läuft ab dem Anzeigen jedes Films, auch wenn du das Fenster schließt.",
  film: (i, n) => "Film " + i + " von " + n,
  ask: "Welcher Film?",
  ph: "Dein Tipp",
  send: "Abschicken",
  right: "Richtig!",
  wrong: s => "Leider nein. Es war: " + s,
  late: s => "Zeit abgelaufen. Es war: " + s,
  next: "Nächster Film", done: "Fertig",
  summary: (r, n) => "Du hast " + r + " von " + n + " Filmen erkannt.",
  board: "Bestenliste",
  boardNote: "Platz 1 bis 3 bekommt 3, 2 und 1 Punkt. Bei Gleichstand liegt vorn, wer zuerst fertig war.",
  yours: "Deine Antworten",
  you: "Du",
  over: "Dieser Tag ist vorbei. Hier sind die Filme und die Bestenliste.",
  running: "(spielt noch)",
  pts: p => p + (p === 1 ? " Punkt" : " Punkte"),
  nobody: "Noch niemand hat mitgespielt.",
};

export async function buildFilme({ day, door, body, overview }) {
  // Admin-Vorschau vor dem Tag: durchspielen ohne Speichern (der Server prüft trotzdem die Antworten)
  const preview = !overview.is_open;
  let pItems = null, pIdx = 0, pRight = 0;
  // vor dem ersten finish() anlegen (sonst Fehler, wenn man schon fertig ist)
  let timer = null;
  const stop = () => { if (timer) clearInterval(timer); timer = null; };
  if (!preview && (overview.is_revealed || overview.done)) return finish();

  body.innerHTML =
    '<div class="emoji small">' + esc(door.emoji) + '</div><p class="question">' + esc(door.question || T.ask) + "</p>" +
    '<div id="filmBox" class="quiz"></div>';
  const box = $("#filmBox", body);

  // Schon angefangen? Dann direkt weiter, sonst erst Startknopf
  if (overview.started_film) next();
  else {
    box.innerHTML = (preview ? '<p class="note-inline"><b>Vorschau: Es wird nichts gespeichert. Mitspielen geht erst am Tag selbst.</b></p>' : "") + '<p class="note-inline">' + T.startNote + '</p><button class="btn" type="button" id="goFilm">' + T.start + "</button>";
    $("#goFilm", box).addEventListener("click", next, { once: true });
  }

  async function next() {
    stop();
    let it;
    if (preview) {
      if (!pItems) {
        const { data, error } = await sb.rpc("film_preview", { d: day });
        if (error) { box.innerHTML = '<p class="note">' + esc(friendlyError(error)) + "</p>"; return; }
        pItems = data || [];
      }
      if (pIdx >= pItems.length) { box.innerHTML = '<p class="quiz-sum">' + (r => (n => "Vorschau: " + r + " von " + n + " richtig.")(pItems.length))(pRight) + "</p>"; return; }
      it = { ...pItems[pIdx], pos: pIdx + 1, left_secs: 20 };
      pIdx++;
    } else {
      const { data, error } = await sb.rpc("film_next", { d: day });
      if (error) { box.innerHTML = '<p class="note">' + esc(friendlyError(error)) + "</p>"; return; }
      it = data && data[0];
      if (!it) return finish();
    }
    overview.started_film = true;
    box.innerHTML =
      '<p class="quiz-count">' + T.film(it.pos, it.total) + "</p>" +
      '<div class="emoji quiz-emojis" aria-label="Emoji-Rätsel">' + esc(it.emoji) + "</div>" +
      '<div class="countdown" id="cd"><span class="cd-num" id="cdNum"></span><div class="bar"><span id="cdBar"></span></div></div>' +
      '<form id="filmForm"><label for="filmIn" class="sr">' + T.ph + '</label><input type="text" id="filmIn" maxlength="120" autocomplete="off" placeholder="' + T.ph + '">' +
      '<button class="btn" type="submit">' + T.send + "</button></form>" +
      '<p class="feedback" aria-live="polite"></p>';
    const input = $("#filmIn", box), form = $("#filmForm", box), fb = $(".feedback", box);
    const cd = $("#cd", box), num = $("#cdNum", box), bar = $("#cdBar", box);
    const deadline = performance.now() + Number(it.left_secs) * 1000;
    let sent = false;

    async function send() {
      if (sent) return;
      sent = true; stop(); input.disabled = true; form.querySelector("button").disabled = true;
      const { data: r, error: e } = preview
        ? await sb.rpc("film_preview_check", { d: day, n: it.nr, ans: input.value.trim() })
        : await sb.rpc("film_answer", { d: day, n: it.nr, ans: input.value.trim() });
      if (e || !r || !r[0]) { fb.textContent = friendlyError(e); fb.className = "feedback no"; return; }
      const res = r[0];
      if (preview && res.correct) pRight++;
      cd.hidden = true;
      fb.textContent = res.correct ? T.right : res.late || !input.value.trim() ? T.late(res.solution) : T.wrong(res.solution);
      fb.className = "feedback " + (res.correct ? "yes" : "no");
      const last = it.pos >= it.total;
      const nx = document.createElement("button");
      nx.type = "button"; nx.className = "btn"; nx.textContent = last ? T.done : T.next;
      nx.addEventListener("click", () => (last && !preview ? finish() : next()));
      box.append(nx); nx.focus();
    }
    form.addEventListener("submit", e => { e.preventDefault(); send(); });

    const tick = () => {
      if (!body.isConnected) { stop(); return; }
      const left = Math.max(0, deadline - performance.now());
      num.textContent = Math.ceil(left / 1000);
      bar.style.width = (left / 20000) * 100 + "%";
      cd.classList.toggle("hot", left <= 5000);
      if (left <= 0) send();
    };
    tick();
    timer = setInterval(tick, 100);
    input.focus();
  }

  // Ergebnis: eigene Antworten mit Lösungen + Bestenliste
  async function finish() {
    stop();
    body.innerHTML =
      '<div class="emoji small">' + esc(door.emoji) + '</div><p class="question">' + esc(door.question || T.ask) + "</p>" +
      (overview.is_revealed && !overview.done ? '<p class="note-inline">' + T.over + "</p>" : "") +
      '<p class="quiz-sum" id="fsum"></p>' +
      '<div class="gallery-head"><h3>' + T.board + '</h3></div><p class="note-inline">' + T.boardNote + '</p><ol class="answers board" id="fboard"></ol>' +
      '<div class="gallery-head"><h3>' + T.yours + '</h3></div><ul class="answers" id="fmine"></ul>';
    const [{ data: rev }, { data: board }] = await Promise.all([sb.rpc("film_review", { d: day }), sb.rpc("film_board", { d: day })]);
    const items = rev || [];
    const right = items.filter(i => i.correct).length;
    if (items.some(i => i.answer !== null)) $("#fsum", body).textContent = T.summary(right, items.length);
    const ul = $("#fmine", body);
    items.forEach(i => {
      const li = document.createElement("li");
      if (i.answer !== null) li.className = i.correct ? "right" : "wrong";
      const em = document.createElement("b"); em.className = "emoji-answer"; em.textContent = i.emoji;
      const sol = document.createElement("span"); sol.textContent = i.solution + (i.answer && i.answer !== "⏱" && !i.correct ? " (du: " + i.answer + ")" : i.answer === "⏱" ? " (⏱)" : "");
      li.append(em, sol);
      if (i.answer !== null) { const m = document.createElement("i"); m.textContent = i.correct ? "✔" : "✘"; li.append(m); }
      ul.append(li);
    });
    const ol = $("#fboard", body);
    if (!(board || []).length) ol.innerHTML = '<li class="note">' + T.nobody + "</li>";
    (board || []).forEach(r => {
      const li = document.createElement("li");
      if (r.is_me) li.className = "me";
      const p = r.platz <= 3 && r.richtig > 0 ? 4 - r.platz : 0;
      li.innerHTML = '<b class="rank">' + r.platz + ".</b><span>" + esc(r.is_me ? T.you : r.name) + " <small>" + r.richtig + "/" + items.length +
        (r.fertig ? "" : " " + T.running) + "</small></span><i>" + (p ? ptsHtml(p) : "") + "</i>";
      ol.append(li);
    });
  }
}
