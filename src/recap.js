import { sb } from "./supabase.js";
import { state } from "./state.js";
import { $, esc, onCleanup } from "./ui.js";
import { bottleSVG } from "./bottle.js";

// Türchen 24: erst der Zwischenstand ohne Sonderpunkte, dann die Sonderpreise, dann die Endwertung als kleine Show (von hinten nach vorne, dann das Treppchen),
// danach das Video der Brunchies.
// Das Video liegt nicht im Code, sondern geschützt im Supabase-Speicher („videos“).
// Die Datenbank gibt es erst ab dem 24. Dezember heraus (Admins vorher schon).
const VIDEO_BUCKET = "videos";
const VIDEO_PATH = "rueckblick-2026.mp4";
const T = {
  // Sonderpreise (Schlüssel wie in der Datenbankfunktion sonderpreise())
  baseTitle: "Der Zwischenstand",
  baseIntro: "So steht es nach 23 Türchen …",
  baseWait: "Aber nicht so schnell …\nein paar Punkte stehen noch aus!",
  toPrizes: "Zu den Sonderpunkten ✨",
  prizeTitle: "Die Sonderpunkte",
  prizeCount: (i, n) => "Sonderpunkte " + i + " von " + n,
  goes: "Und die Punkte gehen an …",
  reveal: "Auflösen 🥁",
  nextPrize: "Weiter", toSummary: "Alle Sonderpunkte ansehen", toRanking: "Zur Gesamtwertung 🏆",
  skip: "Überspringen",
  secret: "Vorschau: Wer gewinnt, bleibt auch für Admins bis zum 24. geheim.",
  special: n => "inkl. " + n + (n === 1 ? " Sonderpunkt" : " Sonderpunkte"),
  specialShort: n => "inkl. " + n + " ✨",
  and: " und ",
  prizes: {
    knapp: { e: "😭", t: "Knapp daneben", d: "War am häufigsten auf Platz 4, immer haarscharf am Treppchen vorbei.", p: 1, w: n => n + "× Platz 4" },
    daneben: { e: "🚽", t: "Griff ins Klo", d: "Hat in den Quizzen am häufigsten falsch getippt.", p: 1, w: n => n + (n === 1 ? " falscher Tipp" : " falsche Tipps") },
    eule: { e: "🦉", t: "Nachteule", d: "Hat am häufigsten zwischen 0 und 5 Uhr abgegeben.", p: 1, w: n => n + "× mitten in der Nacht" },
    druecker: { e: "🐌", t: "Auf den letzten Drücker", d: "Hat am häufigsten nach 23 Uhr abgegeben.", p: 1, w: n => n + "× nach 23 Uhr" },
    blitz: { e: "⚡", t: "Blitzbirne", d: "Hat im Schnitt am schnellsten nach Mitternacht abgegeben.", p: 2, w: n => "im Schnitt nach " + dauer(n) },
    schleuder: { e: "💝", t: "Emoji-Schleuder", d: "Hat die meisten Emojis verteilt.", p: 2, w: n => n + (n === 1 ? " Emoji" : " Emojis") + " verteilt" },
    liebling: { e: "🧲", t: "Publikumsliebling", d: "Hat die meisten Emojis bekommen.", p: 2, w: n => n + (n === 1 ? " Emoji" : " Emojis") + " bekommen" },
  },
  title: "Die Gesamtwertung 2026",
  intro: "Wer hat die meisten Punkte gesammelt? Von hinten nach vorne …",
  drum: p => "Und auf Platz " + p + " …",
  drumTie: p => "Und ebenfalls auf Platz " + p + " …",
  podium: "Das Treppchen",
  honor: {
    1: "Brunch-Champion 2026!",
    2: "Ganz knapp dran. Stark!",
    3: "Bronze, verdient!",
  },
  pts: n => n + (n === 1 ? " Punkt" : " Punkte"),
  you: "Du",
  thanks: "Danke fürs Mitmachen, ihr Lieben!",
  toVideo: "Weiter zum Video 🎬",
  sound: "🔊",
  soundSmall: "🔊",
  again: "Rangliste noch mal ansehen",
  none: "Noch keine Wertung.",
  save: "Video speichern",
  load: "Lädt …",
  noVideo: "Das Video ist noch nicht da. Schau später noch mal vorbei.",
  file: "Brunchies-2026.mp4",
};

// Sekunden als „3 h 12 min“
function dauer(sek) {
  const m = Math.max(1, Math.round(sek / 60)), h = Math.floor(m / 60);
  return (h ? h + " h " : "") + (m % 60 || !h ? (m % 60) + " min" : "");
}

// Sonderpunkte zur Gesamtwertung addieren und neu sortieren
function addPrizes(rows, prizes) {
  return rows.map(r => {
    const sonder = prizes.filter(p => p.user_id === r.user_id).reduce((a, p) => a + p.punkte, 0);
    return { ...r, sonder, punkte: r.punkte + sonder };
  }).sort((a, b) => b.punkte - a.punkte || a.name.localeCompare(b.name));
}

// Für die Startseite: Die Sonderpunkte zählen dort erst, wenn man die Show gesehen hat (oder der 24. vorbei ist),
// sonst würde die Rangliste die Gewinner verraten.
const seenKey = () => "finale-" + state.userId;
export async function withPrizes(rows) {
  const o = (state.overview || {})[24] || {};
  let seen = false;
  try { seen = !!localStorage.getItem(seenKey()); } catch { /* egal */ }
  if (!o.is_open || !(seen || o.is_revealed)) return rows;
  const { data } = await sb.rpc("sonderpreise");
  return addPrizes(rows, data || []);
}

export async function buildRecap(ctx) {
  const [{ data }, { data: prizes }] = await Promise.all([sb.rpc("scoreboard"), sb.rpc("sonderpreise")]);
  const rows = addPrizes(data || [], prizes || []);
  if (!rows.length) return showVideo(ctx);
  const secret = !ctx.overview.is_open; // Admin-Vorschau: Preise zeigen, Gewinner nicht
  const groups = Object.keys(T.prizes)
    .map(key => ({ ...T.prizes[key], who: (prizes || []).filter(p => p.preis === key) }))
    .filter(g => secret || g.who.length);
  if (!groups.length) return showRanking(ctx, rows);
  showBase(ctx, data, () => showPrizes(ctx, groups, secret, () => showRanking(ctx, rows)));
}

// Zeile fliegt oben in die Liste ein, die anderen rutschen nach unten
function flyIn(list, li) {
  list.prepend(li);
  list.scrollTop = 0;
  requestAnimationFrame(() => requestAnimationFrame(() => li.classList.add("in")));
}

// ---------- Zwischenstand: die normale Rangliste ohne Sonderpunkte, von hinten nach vorne ----------
// Danach „Aber nicht so schnell …“, und die Sonderpreise beginnen von selbst.
function showBase({ body }, rows, next) {
  const calm = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  body.innerHTML =
    '<div class="finale"><p class="question">' + T.baseTitle + '</p><p class="note-inline fin-intro">' + T.baseIntro + "</p>" +
    '<p class="fin-drum base-wait" id="baseWait" aria-live="polite"></p>' +
    '<ol class="answers board fin-list" id="baseList"></ol>' +
    (calm ? '<button class="btn fin-video" type="button" id="toPrizes">' + T.toPrizes + "</button>" : "") + "</div>";
  const list = $("#baseList", body), msg = $("#baseWait", body);
  const items = rows.map(r => {
    const li = document.createElement("li");
    li.className = "fin-row" + (r.is_me ? " me" : "");
    li.innerHTML = '<b class="rank">' + (1 + rows.filter(o => o.punkte > r.punkte).length) + ".</b><span>" +
      esc(r.is_me ? T.you : r.name) + "</span><i>" + T.pts(r.punkte) + "</i>";
    return li;
  });
  const say = () => { msg.textContent = T.baseWait; msg.classList.add("pop"); };

  if (calm) { // ohne Animation: alles sofort, weiter per Knopf
    items.forEach(li => { li.classList.add("in"); list.append(li); });
    say();
    $("#toPrizes", body).addEventListener("click", next);
    return;
  }
  const timers = [];
  const later = (ms, fn) => timers.push(setTimeout(fn, ms));
  onCleanup(() => timers.forEach(clearTimeout));
  const gap = Math.max(300, Math.min(700, 7000 / items.length));
  let t = 900;
  items.reverse().forEach((li, i) => {
    if (i === items.length - 1) t += 500; // kleine Pause vor dem ersten Platz
    later(t, () => flyIn(list, li));
    t += gap;
  });
  later(t += 1200, say);
  later(t += 3800, next);
}

// ---------- Sonderpreise: einer nach dem anderen, dann alle auf einen Blick ----------
function showPrizes({ body }, groups, secret, toRanking) {
  const calm = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  const names = g => secret ? "???" : g.who.map(p => esc(p.is_me ? T.you : p.name)).join(", ").replace(/, ([^,]*)$/, T.and + "$1");
  let timer = null;
  onCleanup(() => clearTimeout(timer));
  card(0);

  function card(i) {
    const g = groups[i], last = i === groups.length - 1;
    body.innerHTML =
      '<div class="prize-show"><p class="question">' + T.prizeTitle + "</p>" +
      (secret ? '<p class="note-inline">' + T.secret + "</p>" : "") +
      '<p class="quiz-count">' + T.prizeCount(i + 1, groups.length) + "</p>" +
      '<div class="prize"><span class="prize-emo" aria-hidden="true">' + g.e + "</span><h3>" + g.t + "</h3><p>" + g.d + "</p>" +
      '<div class="prize-win" id="prizeWin" aria-live="polite"></div></div>' +
      '<button class="btn" type="button" id="prizeBtn">' + T.reveal + "</button>" +
      '<button class="linkbtn" type="button" id="prizeSkip">' + T.skip + "</button>" +
      '<div class="confetti" id="confetti" aria-hidden="true"></div></div>';
    const win = $("#prizeWin", body), btn = $("#prizeBtn", body);
    $("#prizeSkip", body).addEventListener("click", summary);
    btn.addEventListener("click", () => {
      btn.disabled = true;
      win.innerHTML = '<p class="prize-drum">' + T.goes + "</p>";
      timer = setTimeout(() => {
        win.innerHTML = '<div class="prize-name"><b>' + names(g) + "</b><small>" +
          (secret ? "" : g.w(Number(g.who[0].wert)) + " · ") + "+" + T.pts(g.p) + "</small></div>";
        if (!calm) confetti($("#confetti", body), 50);
        btn.textContent = last ? T.toSummary : T.nextPrize;
        btn.disabled = false;
        btn.addEventListener("click", () => (last ? summary() : card(i + 1)), { once: true });
      }, calm ? 0 : 1500);
    }, { once: true });
  }

  function summary() {
    clearTimeout(timer);
    body.innerHTML =
      '<div class="prize-show"><p class="question">' + T.prizeTitle + "</p>" +
      '<ul class="answers prize-list">' + groups.map(g =>
        "<li" + (g.who.some(p => p.is_me) ? ' class="me"' : "") + '><span class="prize-mini" aria-hidden="true">' + g.e + "</span><span><b>" + names(g) + "</b><small>" +
        g.t + (secret ? "" : " · " + g.w(Number(g.who[0].wert))) + "</small></span><i>+" + g.p + "</i></li>").join("") + "</ul>" +
      '<button class="btn" type="button" id="rankBtn">' + T.toRanking + "</button></div>";
    $("#rankBtn", body).addEventListener("click", toRanking);
    body.scrollTop = 0;
  }
}

// ---------- Rangliste als Show ----------
function showRanking(ctx, rows) {
  const { body } = ctx;
  // Gleiche Punkte = gleicher Platz (1, 1, 3, …)
  rows.forEach(r => (r.platz = 1 + rows.filter(o => o.punkte > r.punkte).length));
  // Treppchen: jede der ersten drei Personen bekommt eine eigene Säule (auch bei Gleichstand);
  // wer danach noch denselben Platz wie die dritte Säule hat, steht mit dort drauf.
  const slots = rows.slice(0, 3).map(r => [r]);
  let k = 3;
  while (slots.length === 3 && k < rows.length && rows[k].platz === slots[2][0].platz) slots[2].push(rows[k++]);
  const rest = rows.slice(k);
  const calm = window.matchMedia && window.matchMedia("(prefers-reduced-motion: reduce)").matches;

  body.innerHTML =
    '<div class="finale">' +
    '<p class="question">' + T.title + "</p>" +
    '<p class="note-inline fin-intro" id="finIntro">' + T.intro + "</p>" +
    '<button class="btn fin-video" type="button" id="finVideo" hidden>' + T.toVideo + "</button>" +
    '<p class="fin-sound" id="finSound" hidden>' + T.soundSmall + "</p>" +
    '<div class="fin-podium" id="finPodium"></div>' +
    '<p class="fin-drum" id="finDrum" aria-live="polite"></p>' +
    '<ol class="answers board fin-list" id="finList"></ol>' +
    '<p class="fin-thanks" id="finThanks" hidden>' + T.thanks + "</p>" +
    '<div class="confetti" id="confetti" aria-hidden="true"></div></div>';
  const list = $("#finList", body), pod = $("#finPodium", body), drum = $("#finDrum", body);
  const name = r => esc(r.is_me ? T.you : r.name);

  // Plätze ab 4: alle vorbereiten (unsichtbar), dann von unten nach oben einblenden
  const items = rest.map(r => {
    const li = document.createElement("li");
    li.className = "fin-row" + (r.is_me ? " me" : "");
    li.innerHTML = '<b class="rank">' + r.platz + ".</b><span>" + name(r) + (r.sonder ? ' <small class="fin-sonder">' + T.special(r.sonder) + "</small>" : "") + "</span><i>" + T.pts(r.punkte) + "</i>";
    return li;
  }).reverse(); // Reihenfolge des Einblendens: vom letzten Platz bis Platz 4

  // Säulen: 2. Person links, 1. in der Mitte, 3. rechts. Höhe, Medaille und Zahl nach dem echten Platz.
  const steps = [];
  [1, 0, 2].forEach(i => {
    const g = slots[i];
    if (!g) return;
    const p = g[0].platz;
    const col = document.createElement("div");
    col.className = "fin-step p" + p + " c" + (i + 1) + (g.some(r => r.is_me) ? " me" : "");
    col.innerHTML =
      '<div class="fin-who"><span class="fin-medal">' + (p === 1 ? "👑" : p === 2 ? "🥈" : "🥉") + "</span>" +
      g.map(r => "<b>" + name(r) + "</b>" + (r.sonder ? '<small class="fin-sonder">' + T.specialShort(r.sonder) + "</small>" : "")).join("") +
      "<small>" + T.pts(g[0].punkte) + "</small><em>" + T.honor[p] + "</em></div>" +
      '<div class="fin-block">' + p + "</div>";
    pod.append(col);
    steps[i] = col;
  });

  const timers = [];
  let done = false;
  const later = (ms, fn) => timers.push(setTimeout(fn, ms));
  onCleanup(() => timers.forEach(clearTimeout));

  function finish() {
    if (done) return;
    done = true;
    if (ctx.overview.is_open) { try { localStorage.setItem(seenKey(), "1"); } catch { /* egal */ } }
    timers.forEach(clearTimeout);
    items.forEach(li => { if (!li.isConnected) list.prepend(li); li.classList.add("in"); });
    list.scrollTop = 0;
    steps.forEach(s => s && s.classList.add("in"));
    drum.textContent = "";
    $("#finThanks", body).hidden = false;
    $("#finIntro", body).hidden = true;
    $("#finSound", body).hidden = false;
    const v = $("#finVideo", body);
    v.hidden = false;
    v.focus({ preventScroll: true });
  }
  $("#finVideo", body).addEventListener("click", () => showVideo(ctx, rows));

  if (calm) { finish(); return; }

  // Ablauf: Plätze ab 4 nacheinander, dann Trommelwirbel für 3, 2, 1
  let t = 900;
  const gap = Math.max(220, Math.min(650, 5000 / Math.max(1, items.length)));
  // Neuer Platz kommt oben in die Liste (gut sichtbar), die anderen rutschen nach unten
  items.forEach(li => { later(t, () => flyIn(list, li)); t += gap; });
  t += 600;
  // Treppchen von der dritten zur ersten Säule; bei Gleichstand „ebenfalls auf Platz …“
  [2, 1, 0].forEach(i => {
    if (!steps[i]) return;
    const p = slots[i][0].platz, top = p === 1;
    const same = slots[i + 1] && slots[i + 1][0].platz === p;
    later(t, () => { drum.textContent = same ? T.drumTie(p) : T.drum(p); drum.classList.remove("pop"); void drum.offsetWidth; drum.classList.add("pop"); });
    t += top ? 2200 : 1500;
    later(t, () => {
      drum.textContent = "";
      steps[i].classList.add("in");
      confetti($("#confetti", body), top ? 160 : 40);
      sekt($("#confetti", body), top ? 7 : 3);
    });
    t += top ? 1800 : 1200;
  });
  later(t, finish);
}

// Konfetti: bunte Schnipsel fallen von oben (nur CSS-Animation)
function confetti(box, n) {
  if (!box) return;
  const glas = ["🥂", "🍾", "✨"];
  const colors = ["#ff3ea5", "#ffcc1a", "#00bfc4", "#ff7a1a", "#3ddc84", "#9d7bff", "#ffffff"];
  for (let i = 0; i < n; i++) {
    const s = document.createElement("i");
    s.style.left = Math.random() * 100 + "%";
    if (i % 5 === 0) { s.className = "emo"; s.textContent = glas[(i / 5) % glas.length]; }
    else s.style.background = colors[i % colors.length];
    s.style.animationDuration = 1.8 + Math.random() * 1.6 + "s";
    s.style.animationDelay = Math.random() * 0.5 + "s";
    s.style.setProperty("--drift", (Math.random() * 120 - 60) + "px");
    s.style.setProperty("--spin", (Math.random() * 720 - 360) + "deg");
    box.append(s);
    setTimeout(() => s.remove(), 4200);
  }
}

// Sekt! Flaschen tauchen unten auf, wackeln, der Korken knallt weg und es sprudelt
function sekt(box, n) {
  if (!box) return;
  const farben = ["#ff3ea5", "#ffcc1a", "#00bfc4", "#ff7a1a", "#3ddc84", "#9d7bff"];
  for (let i = 0; i < n; i++) {
    const b = document.createElement("div");
    b.className = "fin-bottle";
    b.innerHTML = bottleSVG("");
    b.style.left = (n === 1 ? 50 : 6 + (88 * i) / (n - 1)) + "%";
    b.style.setProperty("--tilt", (i < n / 2 ? -1 : 1) * (8 + Math.random() * 14) + "deg");
    b.style.setProperty("--c", farben[i % farben.length]);
    b.style.animationDelay = i * 0.12 + "s";
    box.append(b);
    setTimeout(() => {
      b.classList.add("popping");
      // Sprudel aus dem Flaschenhals
      for (let k = 0; k < 14; k++) {
        const d = document.createElement("span");
        d.className = "spray";
        d.style.setProperty("--dx", (Math.random() * 90 - 45) + "px");
        d.style.setProperty("--dy", -(90 + Math.random() * 160) + "px");
        d.style.animationDelay = Math.random() * 0.3 + "s";
        b.append(d);
      }
    }, 500 + i * 120);
    setTimeout(() => b.classList.add("uncorked"), 1100 + i * 120);
    setTimeout(() => b.remove(), 3600 + i * 120);
  }
}

// ---------- Video ----------
async function showVideo(ctx, rows) {
  const { body } = ctx;
  body.innerHTML =
    '<p class="sound-hint" aria-hidden="true">' + T.sound + "</p>" +
    '<div class="video-frame"><video id="recapVideo" controls playsinline preload="metadata"></video></div>' +
    '<a class="btn ghost" id="dlBtn" hidden>' + T.save + "</a>" +
    '<p class="feedback" id="feedback" aria-live="polite">' + T.load + "</p>" +
    (rows ? '<button class="linkbtn" type="button" id="againBtn">' + T.again + "</button>" : "");

  const video = $("#recapVideo", body), dl = $("#dlBtn", body), fb = $("#feedback", body);
  onCleanup(() => { video.pause(); video.removeAttribute("src"); video.load(); });
  if (rows) $("#againBtn", body).addEventListener("click", () => { video.pause(); showRanking(ctx, rows); });

  const store = sb.storage.from(VIDEO_BUCKET);
  const [view, save] = await Promise.all([
    store.createSignedUrl(VIDEO_PATH, 60 * 60 * 3),
    store.createSignedUrl(VIDEO_PATH, 60 * 60 * 3, { download: T.file }),
  ]);
  if (view.error) {
    fb.textContent = T.noVideo;
    $(".video-frame", body).hidden = true;
    return;
  }
  video.src = view.data.signedUrl;
  fb.textContent = "";
  if (!save.error) { dl.href = save.data.signedUrl; dl.hidden = false; }
}
