// Kleine Helfer, die überall gebraucht werden.

export const COLORS = ["#ff3ea5", "#ffcc1a", "#00bfc4", "#ff7a1a", "#3ddc84", "#9d7bff"];
export const TILTS = [-3, 2, -1.5, 3, -2.5, 1, 2.5, -1, 1.5, -3.5];
export const colorFor = day => COLORS[day % COLORS.length];

export const KIND_LABEL = {
  emoji: "Emoji-Rätsel", wort: "Worträtsel", aufgabe: "Emoji-Challenge", frage: "Frage", meme: "Caption this", schaetzen: "Schätzfrage", spiel: "Mini-Spiel", raten: "Wer ist das?", foto: "Foto-Challenge", frei: "Kreativ-Challenge",
  zeichnen: "Zeichen-Challenge", rueckblick: "Rückblick", filme: "Film-Quiz", montag: "Montagsmaler", zeichenquiz: "Zeichen-Quiz",
};

export function esc(s) {
  return String(s ?? "").replace(/[&<>"']/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c]));
}

export const $ = (sel, root = document) => root.querySelector(sel);

export function plural(n, one, many) { return n + " " + (n === 1 ? one : many); }

// ---------- Toast ----------
let toastTimer = null;
export function toast(text) {
  const t = $("#toast");
  t.textContent = text;
  t.classList.add("show");
  clearTimeout(toastTimer);
  toastTimer = setTimeout(() => t.classList.remove("show"), 2200);
}

// ---------- Popup (Windows-95-Fenster) ----------
const backdrop = $("#backdrop");
const card = $("#card");
let lastFocus = null;
let cleanups = [];
let onCloseCb = null;

export function onCleanup(fn) { cleanups.push(fn); }
export function dialogIsOpen() { return backdrop.classList.contains("open"); }

export function closeDialog() {
  if (!dialogIsOpen()) return;
  cleanups.forEach(fn => { try { fn(); } catch (e) { /* egal */ } });
  cleanups = [];
  backdrop.classList.remove("open");
  backdrop.setAttribute("aria-hidden", "true");
  card.innerHTML = "";
  if (lastFocus) lastFocus.focus();
  const cb = onCloseCb; onCloseCb = null;
  if (cb) cb();
}

/** Öffnet das Popup und gibt den Inhaltsbereich zurück. */
export function openDialog({ title, chip = "", color = "#ff3ea5", onClose = null }) {
  if (dialogIsOpen()) closeDialog();
  lastFocus = document.activeElement;
  onCloseCb = onClose;
  card.style.setProperty("--c", color);
  card.innerHTML =
    '<div class="card-top"><span class="day" id="dlgDay">' + esc(title) + "</span>" +
    (chip ? '<span class="chip">' + esc(chip) + "</span>" : "") +
    '<button class="close" id="closeBtn" aria-label="Schließen">×</button></div>' +
    '<div class="card-body" id="cardBody"><p class="feedback">Lädt …</p></div>';
  $("#closeBtn", card).addEventListener("click", closeDialog);
  backdrop.classList.add("open");
  backdrop.setAttribute("aria-hidden", "false");
  $("#closeBtn", card).focus();
  return $("#cardBody", card);
}

backdrop.addEventListener("click", e => { if (e.target === backdrop) closeDialog(); });
document.addEventListener("keydown", e => { if (e.key === "Escape") closeDialog(); });

export function setFeedback(el, text, kind = "") {
  el.textContent = text;
  el.className = "feedback" + (kind ? " " + kind : "");
}

/** Verständliche Fehlermeldung statt Technik-Kauderwelsch. */
export function friendlyError(err) {
  const msg = (err && (err.message || err.error_description)) || "";
  if (/row-level security|violates|permission|not allowed|Unauthorized/i.test(msg))
    return "Das ist gerade nicht erlaubt (vielleicht ist die Zeit abgelaufen?).";
  if (/Failed to fetch|NetworkError|network/i.test(msg))
    return "Keine Verbindung. Bist du online?";
  if (/rate limit|too many/i.test(msg))
    return "Zu viele Versuche. Warte kurz und probier es dann nochmal.";
  if (/expired|invalid/i.test(msg))
    return "Der Code ist abgelaufen oder falsch. Fordere einen neuen an.";
  return "Das hat nicht geklappt. Versuch es gleich nochmal.";
}

// 300 → „5 Minuten“, 30 → „30 Sekunden“
export const fmtDur = s => s >= 60 && s % 60 === 0 ? (s / 60) + (s === 60 ? " Minute" : " Minuten") : s + " Sekunden";

// Kurzer Hinweis pro Türchen-Art: wie es Punkte gibt und ob Tempo zählt
export function pointsNote(kind, day) {
  const reactAlt = "Mitmachen: 1 Punkt. Jede Person kann deinem Beitrag ein Emoji geben, jedes bringt dir 1 Punkt, höchstens 3 pro Tag. Mitgemacht, aber bis Mitternacht kein Emoji vergeben: −1. Tempo zählt nicht.";
  const top3 = "Die besten drei bekommen 3, 2 und 1 Punkt.";
  // ab Tag 6: Ranking nach Emojis statt Punkte fürs Mitmachen und pro Emoji
  const react = day >= 6 ? "Jede Person kann jedem Beitrag ein Emoji geben. Wer bis Mitternacht die meisten bekommt: " + top3 + " Mitgemacht, aber bis Mitternacht kein Emoji vergeben: −1. Tempo zählt nur bei Gleichstand: Dann liegt vorn, wer früher abgegeben hat." : reactAlt;
  return {
    emoji: "Richtige Antwort: 2 Punkte. Tempo zählt nicht.",
    wort: "Richtige Antwort: 2 Punkte. Tempo zählt nicht.",
    schaetzen: "Wer am nächsten an der richtigen Zahl liegt: " + top3 + " Tempo zählt nur bei gleichem Abstand: Dann liegt vorn, wer früher geantwortet hat.",
    filme: "Jeder erkannte Film zählt. " + top3 + " Bei Gleichstand liegt die schnellere Person vorn.",
    spiel: "Dein bester Durchgang zählt. " + top3 + " Bei Gleichstand liegt vorn, wer den Wert zuerst erreicht hat.",
    raten: "Je früher du jemanden erkennst, desto mehr zählt es (60 bis 0 Punkte pro Foto, jede Sekunde einer weniger), Tempo zählt also. " + top3,
    aufgabe: "Ab 18 Uhr zählt jede richtig erratene Person und jedes Mal, wenn deine Emojis erraten werden. " + top3 + " Tempo zählt nur bei Gleichstand.",
    zeichenquiz: "Ab 18 Uhr zählt jede Person, die du auf einer Zeichnung richtig erkennst, und jedes Mal, wenn jemand deine Zeichnung richtig errät. " + top3 + " Tempo zählt nur bei Gleichstand.",
    montag: "Ab 18 Uhr raten: Je schneller richtig, desto mehr Punkte (sofort 60, nach 30 Sekunden 30). Dieselben Punkte bekommt, wer gezeichnet hat. " + top3,
    frage: react, meme: react, foto: react, zeichnen: react, frei: react,
  }[kind] || "";
}

// Punkte pro Person an einem vorbeigegangenen Tag (Server rechnet, vorher leer): user_id → Punkte
export async function dayPoints(day) {
  const { sb } = await import("./supabase.js");
  const { data } = await sb.rpc("tag_punkte", { d: day });
  const m = {};
  (data || []).forEach(r => (m[r.user_id] = r.p));
  return m;
}
// Kleines Punkte-Schild: +2, 0, −1
export const ptsHtml = n => '<small class="tp' + (n > 0 ? "" : n < 0 ? " neg" : " zero") + '" title="Punkte an diesem Tag">' + (n > 0 ? "+" + n : n < 0 ? "−" + -n : "0") + "</small>";
export function ptsTag(n) { const t = document.createElement("template"); t.innerHTML = ptsHtml(n); return t.content.firstChild; }

/**
 * Handy-Tastatur: Das Popup passt sich dem sichtbaren Bereich über der Tastatur an
 * (--vvh = sichtbare Höhe) und scrollt `anchor` nach oben, sobald die Tastatur auf- oder zugeht.
 * Gibt eine Aufräumfunktion zurück.
 */
export function keyboardFit(anchor) {
  const vv = window.visualViewport;
  const root = document.documentElement;
  const toAnchor = () => {
    if (!anchor.isConnected) return;
    const d = anchor.getBoundingClientRect().top - backdrop.getBoundingClientRect().top - 8;
    if (Math.abs(d) > 2) backdrop.scrollTop += d;
  };
  const place = () => {
    const h = vv ? vv.height : window.innerHeight;
    root.style.setProperty("--vvh", h + "px");
    if (vv) { backdrop.style.top = vv.offsetTop + "px"; backdrop.style.bottom = "auto"; backdrop.style.height = h + "px"; }
  };
  let last = 0;
  const onResize = () => {
    place();
    // Tastatur auf/zu (Höhe ändert sich deutlich): Foto + Eingabe wieder ganz ins Bild holen
    const h = vv ? vv.height : window.innerHeight;
    if (Math.abs(h - last) > 60) { last = h; requestAnimationFrame(toAnchor); }
  };
  onResize();
  const t = setTimeout(toAnchor, 350); // nach dem Einblenden der Tastatur
  const tgt = vv || window;
  tgt.addEventListener("resize", onResize);
  if (vv) vv.addEventListener("scroll", place);
  return () => {
    clearTimeout(t);
    tgt.removeEventListener("resize", onResize);
    if (vv) vv.removeEventListener("scroll", place);
    root.style.removeProperty("--vvh");
    backdrop.style.top = backdrop.style.bottom = backdrop.style.height = "";
  };
}

// Großansicht: Fotos und Zeichnungen antippen → groß anzeigen, antippen oder Esc schließt
const ZOOM_SEL = ".gallery img, .quiz-bild, .quiz-thumb, .montag-img, .prev, .meme img, .zoomable";
export function enableZoom() {
  let box = null;
  const close = () => { if (box) { box.remove(); box = null; } };
  document.addEventListener("click", e => {
    const img = e.target.closest && e.target.closest(ZOOM_SEL);
    if (!img || !img.src || img.closest(".zoom")) return;
    e.preventDefault(); e.stopPropagation();
    close();
    box = document.createElement("div");
    box.className = "zoom"; box.setAttribute("role", "dialog"); box.setAttribute("aria-label", img.alt || "Bild");
    const big = document.createElement("img"); big.src = img.src; big.alt = img.alt || "";
    const x = document.createElement("button"); x.type = "button"; x.className = "zoom-x"; x.textContent = "✕"; x.setAttribute("aria-label", "Großansicht schließen");
    box.append(big, x);
    box.addEventListener("click", ev => { ev.stopPropagation(); close(); });
    document.body.append(box);
    x.focus();
  }, true);
  document.addEventListener("keydown", e => { if (e.key === "Escape" && box) { e.stopPropagation(); close(); } }, true);
}
