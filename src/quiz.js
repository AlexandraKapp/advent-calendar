import { sb } from "./supabase.js";
import { $, esc, plural, friendlyError, ptsHtml } from "./ui.js";
import { buildRiddle } from "./riddle.js";
import { targetsFor } from "./person.js";
import { hiddenName } from "./reactions.js";

// Emoji-Quiz zu „Beschreibe {person} in 3 Emojis“:
//   bis 18 Uhr: Emojis abgeben (normale Ansicht mit Countdown)
//   18–24 Uhr: Quiz, Karte für Karte: Wen beschreiben diese Emojis?
//   ab Mitternacht: Bestenliste und Auflösung mit Namen
const T = {
  intro: "Wen beschreiben diese Emojis? Tipp auf die Person. Du hast pro Karte einen Versuch.",
  card: (i, n) => "Karte " + i + " von " + n,
  me: "Ich",
  right: "Richtig!",
  wrong: who => "Leider nein. Gemeint war " + who + ".",
  next: "Weiter", done: "Fertig",
  none: "Niemand sonst hat Emojis abgegeben. Schade!",
  summary: (r, n) => "Du hast " + r + " von " + n + " richtig erraten.",
  mine: n => !n ? "Deine eigenen Emojis hat bisher noch niemand richtig erraten." : "Deine eigenen Emojis wurden bisher " + (n === 1 ? "einmal" : n + "-mal") + " richtig erraten.",
  missed: "Deine eigenen Emojis konntest du nur bis 18 Uhr abgeben. Raten geht trotzdem.",
  later: "Die Bestenliste mit allen kommt morgen. Platz 1 bis 3 bekommt 3, 2 und 1 Punkt. Punkte gibt es für jede richtig erratene Karte und dafür, wie oft deine Emojis erraten wurden.",
  yours: "Deine Tipps",
  board: "Bestenliste",
  boardNote: "Richtig geraten + wie oft die eigenen Emojis erraten wurden. Bei Gleichstand liegt vorn, wer zuerst fertig war.",
  all: "Alle Emojis",
  guessed: n => n + "× erraten",
  pts: p => p + (p === 1 ? " Punkt" : " Punkte"),
  nobody: "Niemand hat mitgemacht.",
};

export async function buildQuiz(ctx) {
  const { overview } = ctx;
  if (overview.is_revealed) return results(ctx);
  if (overview.quiz_open) return play(ctx);
  return buildRiddle({ ...ctx, quiz: true });
}

async function play({ day, body, overview }) {
  body.innerHTML = '<p class="question">Emoji-Quiz</p><p class="note-inline">' + T.intro + '</p><div id="quiz" class="quiz"></div>';
  const box = $("#quiz", body);
  const [{ data: people, error: e1 }, { data: items, error: e2 }] = await Promise.all([
    sb.rpc("quiz_people", { d: day }), sb.rpc("quiz_items", { d: day })]);
  if (e1 || e2) { box.innerHTML = '<p class="note">' + esc(friendlyError(e1 || e2)) + "</p>"; return; }
  if (!items.length) { box.innerHTML = '<p class="note">' + T.none + "</p>"; return; }

  const open = items.filter(i => !i.guess_name);
  let idx = 0;
  if (!open.length) return summary();
  showCard();

  function showCard() {
    const it = open[idx];
    const nr = items.length - open.length + idx + 1;
    box.innerHTML =
      '<p class="quiz-count">' + T.card(nr, items.length) + "</p>" +
      '<div class="emoji quiz-emojis">' + esc(it.emojis) + "</div>" +
      '<div class="quiz-opts"></div><p class="feedback" aria-live="polite"></p>';
    const opts = $(".quiz-opts", box), fb = $(".feedback", box);
    people.forEach(p => {
      const b = document.createElement("button");
      b.type = "button"; b.className = "btn quiz-opt"; b.textContent = p.is_me ? T.me : p.name; b.dataset.name = p.name;
      b.addEventListener("click", async () => {
        opts.querySelectorAll("button").forEach(x => (x.disabled = true));
        const { data, error } = await sb.rpc("quiz_guess", { d: day, k: it.k, g: p.id });
        if (error || !data || !data[0]) {
          fb.textContent = friendlyError(error); fb.className = "feedback no";
          opts.querySelectorAll("button").forEach(x => (x.disabled = false));
          return;
        }
        const res = data[0];
        it.guess_name = p.name; it.correct = res.correct; it.target_name = res.target_name;
        b.classList.add(res.correct ? "right" : "wrong");
        opts.querySelectorAll("button").forEach(x => { if (x.dataset.name === res.target_name) x.classList.add("right"); });
        fb.textContent = res.correct ? T.right : T.wrong(res.target_name);
        fb.className = "feedback " + (res.correct ? "yes" : "no");
        const last = idx === open.length - 1;
        const nx = document.createElement("button");
        nx.type = "button"; nx.className = "btn"; nx.textContent = last ? T.done : T.next;
        nx.addEventListener("click", () => { if (last) summary(); else { idx++; showCard(); } });
        box.append(nx);
        nx.focus();
      });
      opts.append(b);
    });
  }

  async function summary() {
    const { data: board } = await sb.rpc("quiz_board", { d: day });
    const me = (board || []).find(r => r.is_me);
    const right = items.filter(i => i.correct).length;
    box.innerHTML =
      '<p class="quiz-sum">' + T.summary(right, items.length) + "</p>" +
      (overview.done ? '<p class="note-inline">' + T.mine(me ? me.erraten : 0) + "</p>" : '<p class="note-inline">' + T.missed + "</p>") +
      '<p class="note-inline">' + T.later + "</p>" +
      '<div class="gallery-head"><h3>' + T.yours + '</h3></div><ul class="answers" id="mine"></ul>';
    const ul = $("#mine", box);
    items.forEach(i => {
      const li = document.createElement("li");
      li.className = i.correct ? "right" : "wrong";
      const who = document.createElement("b");
      who.append(hiddenName(), " → " + i.target_name);
      const em = document.createElement("span"); em.className = "emoji-answer"; em.textContent = i.emojis;
      const m = document.createElement("i"); m.textContent = i.correct ? "✔" : "✘";
      li.append(who, em, m);
      ul.append(li);
    });
  }
}

// Ab Mitternacht: Bestenliste und alle Emojis mit Namen
async function results({ day, door, body }) {
  body.innerHTML =
    '<p class="question">Emoji-Quiz: Auflösung</p>' +
    '<div class="gallery-head"><h3>' + T.board + '</h3></div><p class="note-inline">' + T.boardNote + '</p><ol class="answers board" id="qboard"><li class="note">Lädt …</li></ol>' +
    '<div class="gallery-head"><h3>' + T.all + '</h3></div><ul class="answers" id="qall"></ul>';
  const [{ data: board }, { data: answers }, targets] = await Promise.all([
    sb.rpc("quiz_board", { d: day }), sb.rpc("get_answers", { d: day }), targetsFor(day)]);
  const ol = $("#qboard", body), ul = $("#qall", body);
  ol.innerHTML = "";
  const rows = (board || []).filter(r => r.gesamt > 0);
  if (!rows.length) ol.innerHTML = '<li class="note">' + T.nobody + "</li>";
  rows.forEach(r => {
    const li = document.createElement("li");
    if (r.is_me) li.className = "me";
    const p = r.platz <= 3 ? 4 - r.platz : 0;
    li.innerHTML = '<b class="rank">' + r.platz + ".</b><span>" + esc(r.is_me ? "Du" : r.name) +
      ' <small>(' + r.richtig + " + " + r.erraten + ")</small></span><i>" + (p ? ptsHtml(p) : "") + "</i>";
    ol.append(li);
  });
  const erraten = {};
  (board || []).forEach(r => (erraten[r.user_id] = r.erraten));
  (answers || []).filter(a => a.answer !== "⏱").forEach(a => {
    const li = document.createElement("li");
    const who = document.createElement("b");
    who.textContent = (a.is_me ? "Du" : a.name) + (targets[a.user_id] ? " → " + targets[a.user_id] : "");
    const em = document.createElement("span"); em.className = "emoji-answer"; em.textContent = a.answer;
    const n = document.createElement("small"); n.className = "off"; n.textContent = T.guessed(erraten[a.user_id] || 0);
    li.append(who, em, n);
    ul.append(li);
  });
  if (!ul.children.length) ul.innerHTML = '<li class="note">' + T.nobody + "</li>";
}
