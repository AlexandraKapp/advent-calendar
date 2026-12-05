import { sb } from "./supabase.js";
import { state } from "./state.js";
import { toast, friendlyError } from "./ui.js";

// Reaktionen mit beliebigem Emoji unter Antworten und Beiträgen ohne richtig/falsch.
// Pro Person und Antwort nur ein Emoji (ein anderes ersetzt das alte). Höchstens 3 Emoji-Punkte pro Tag.
const QUICK = ["😂", "❤️", "🔥", "👏", "😮", "🤯", "🥂", "🎄"];
// Knopf zum Reagieren: graues Gesicht mit kleinem Plus
const ADD_ICON =
  '<svg viewBox="0 0 24 24" width="20" height="20" aria-hidden="true"><circle cx="11" cy="12" r="8.5" fill="none" stroke="currentColor" stroke-width="1.8"/>' +
  '<circle cx="8.2" cy="10.2" r="1.1" fill="currentColor"/><circle cx="13.8" cy="10.2" r="1.1" fill="currentColor"/>' +
  '<path d="M7.5 14c1 1.5 2.2 2.2 3.5 2.2s2.5-.7 3.5-2.2" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round"/>' +
  '<circle cx="19" cy="5" r="4.2" fill="var(--react-add-bg, #fff)"/><path d="M19 2.6v4.8M16.6 5h4.8" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"/></svg>';

// Bei allem, was nur über Reaktionen Punkte bringt: Namen erst ab dem nächsten Tag zeigen,
// damit die Reaktionen nicht davon abhängen, wer etwas geschrieben hat.
export const isAnon = (kind, overview) => hasReactions(kind) && !(overview && overview.is_revealed);
// Feste, aber zufällig wirkende Reihenfolge (nicht nach Zeit, sonst verrät die Reihenfolge etwas)
export const anonOrder = (day, id) => { let h = 2166136261 ^ day; for (const c of String(id)) h = Math.imul(h ^ c.charCodeAt(0), 16777619); return h >>> 0; };
export const ANON_NOTE = "Von wem was ist, siehst du ab morgen. So bleiben die Reaktionen fair.";
// Verschwommener Platzhalter statt Name: zeigt, dass hier morgen ein Name steht (der echte Name steht nicht drin)
export function hiddenName() {
  const s = document.createElement("span");
  s.className = "name-blur";
  s.textContent = "Brunchie";
  s.title = s.ariaLabel = "Name kommt morgen";
  return s;
}
// Name in el schreiben: Präfix, Name (null = verschwommen), Ziel-Person
export function fillName(el, prefix, name, target) {
  el.textContent = prefix;
  el.append(name === null ? hiddenName() : name);
  if (target) el.append(" → " + target);
}

export const hasReactions = kind => ["frage", "meme", "foto", "zeichnen", "frei"].includes(kind);

// Ist das ein Emoji (und kein Text)? Gleiche Regel wie in der Datenbank.
export const isEmoji = e => !!e && e.length <= 16 && !/[\p{L}\p{N}\s<>"'&]/u.test(e) && /\p{Extended_Pictographic}/u.test(e);

// Lädt alle Reaktionen eines Türchens: key → { "😂": {n, mine}, "🔥": {n, mine}, … }
export async function loadReactions(day) {
  const { data } = await sb.rpc("get_reactions", { d: day });
  const map = {};
  (data || []).forEach(r => {
    const k = key(r.author_id, r.post_id);
    (map[k] ||= {})[r.emoji] = { n: r.anzahl, mine: r.mine };
  });
  return map;
}

const key = (author, post) => post || "a:" + author;

// Leiste für eine Antwort (post = null) oder einen Beitrag: vorhandene Emojis + „+“ zum Auswählen
export function reactionBar(day, author, post, map) {
  const bar = document.createElement("span");
  bar.className = "react";
  const own = author === state.userId;
  // Ab Mitternacht stehen die Emojis fest
  const frozen = !!(state.overview[day] && state.overview[day].is_revealed);
  const cur = (map[key(author, post)] ||= {});

  async function toggle(e) {
    const { data, error } = await sb.rpc("react", { d: day, a: author, p: post, e });
    if (error) { toast(friendlyError(error)); return; }
    // Nur ein Emoji pro Person: ein neues ersetzt das bisherige
    if (data) for (const [k, x] of Object.entries(cur)) if (k !== e && x.mine) { x.mine = false; x.n--; if (x.n <= 0) delete cur[k]; }
    const r = (cur[e] ||= { n: 0, mine: false });
    r.mine = !!data; r.n += r.mine ? 1 : -1;
    if (r.n <= 0) delete cur[e];
    paint();
  }

  function paint() {
    bar.innerHTML = "";
    Object.entries(cur).sort((a, b) => b[1].n - a[1].n).forEach(([e, r]) => {
      const b = document.createElement("button");
      b.type = "button";
      b.textContent = e + " " + r.n;
      b.classList.toggle("on", r.mine);
      b.setAttribute("aria-pressed", r.mine ? "true" : "false");
      if (own) { b.disabled = true; b.title = "Eigene Antwort"; }
      else if (frozen) { b.disabled = true; b.title = "Seit Mitternacht fest"; }
      else b.addEventListener("click", () => toggle(e));
      bar.append(b);
    });
    if (!own && !frozen) {
      const add = document.createElement("button");
      add.type = "button"; add.className = "react-add"; add.innerHTML = ADD_ICON;
      add.setAttribute("aria-label", "Mit Emoji reagieren");
      add.addEventListener("click", () => openPicker(add));
      bar.append(add);
    }
  }

  // Kleine Auswahl: häufige Emojis zum Antippen, oder ein eigenes über die Emoji-Tastatur
  function openPicker(anchor) {
    document.querySelectorAll(".react-pick").forEach(p => p.remove());
    const pick = document.createElement("span");
    pick.className = "react-pick";
    QUICK.forEach(e => {
      const b = document.createElement("button");
      b.type = "button"; b.textContent = e;
      b.addEventListener("click", () => { pick.remove(); toggle(e); });
      pick.append(b);
    });
    // „⋯“: eigenes Emoji über die Emoji-Tastatur
    const more = document.createElement("button");
    more.type = "button"; more.className = "more"; more.textContent = "⋯"; more.setAttribute("aria-label", "Anderes Emoji");
    const form = document.createElement("form");
    form.hidden = true;
    form.innerHTML = '<input type="text" maxlength="16" placeholder="Emoji" aria-label="Eigenes Emoji"><button type="submit">OK</button>';
    more.addEventListener("click", () => { form.hidden = false; more.hidden = true; form.querySelector("input").focus(); });
    pick.append(more);
    form.addEventListener("submit", ev => {
      ev.preventDefault();
      const v = form.querySelector("input").value.trim();
      if (!isEmoji(v)) { toast("Bitte nur ein Emoji"); return; }
      pick.remove(); toggle(v);
    });
    pick.append(form);
    anchor.after(pick);
  }

  paint();
  return bar;
}
