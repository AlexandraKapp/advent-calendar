import { sb } from "./supabase.js";
import { $, esc, onCleanup } from "./ui.js";
import { bottleSVG } from "./bottle.js";

// Türchen 24: erst die Rangliste als kleine Show (von hinten nach vorne, dann das Treppchen),
// danach das Video der Brunchies.
// Das Video liegt nicht im Code, sondern geschützt im Supabase-Speicher („videos“).
// Die Datenbank gibt es erst ab dem 24. Dezember heraus (Admins vorher schon).
const VIDEO_BUCKET = "videos";
const VIDEO_PATH = "rueckblick-2026.mp4";
const T = {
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
  sound: "🔊 Ton an!",
  soundSmall: "🔊 Mit Ton ansehen",
  again: "Rangliste noch mal ansehen",
  none: "Noch keine Wertung.",
  save: "Video speichern",
  load: "Lädt …",
  noVideo: "Das Video ist noch nicht da. Schau später noch mal vorbei.",
  file: "Brunchies-2026.mp4",
};

export async function buildRecap(ctx) {
  const { data } = await sb.rpc("scoreboard");
  const rows = data || [];
  if (!rows.length) return showVideo(ctx);
  showRanking(ctx, rows);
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
    li.innerHTML = '<b class="rank">' + r.platz + ".</b><span>" + name(r) + "</span><i>" + T.pts(r.punkte) + "</i>";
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
      g.map(r => "<b>" + name(r) + "</b>").join("") +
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
  items.forEach(li => { later(t, () => { list.prepend(li); list.scrollTop = 0; requestAnimationFrame(() => requestAnimationFrame(() => li.classList.add("in"))); }); t += gap; });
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
