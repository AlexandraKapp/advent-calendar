// Schickt allen angemeldeten Geräten die Erinnerungen: morgens „Türchen X ist offen“, abends um 18 Uhr
// „schau, was die anderen geantwortet haben“ (bzw. „mach noch mit“, wer heute noch nichts abgegeben hat).
// Wird von pg_cron um 8 und 18 Uhr aufgerufen (siehe Migration 20261122000000_erinnerungen.sql).
// Geheimnisse (supabase secrets set …): VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, REMINDER_SECRET
import webpush from "npm:web-push@3.6.7";
import { createClient } from "npm:@supabase/supabase-js@2";

const env = (k: string) => Deno.env.get(k) ?? "";

Deno.serve(async req => {
  if (!env("REMINDER_SECRET") || req.headers.get("x-erinnerung") !== env("REMINDER_SECRET")) {
    return new Response("nein", { status: 401 });
  }
  const body = await req.json().catch(() => ({}));

  // Welcher Tag ist heute in Berlin? Nur vom 1. bis 24. Dezember wird verschickt (außer beim Test).
  const [m, d] = new Intl.DateTimeFormat("en-CA", { timeZone: "Europe/Berlin", month: "numeric", day: "numeric" })
    .formatToParts(new Date()).filter(p => p.type !== "literal").map(p => +p.value);
  const day = body.test ? Number(body.day) || d : d;
  const abend = body.slot === "abend";
  if (abend && day === 24) return Response.json({ gesendet: 0, grund: "24. abends: keine Erinnerung" });
  if (!body.test && (m !== 12 || d > 24)) return Response.json({ gesendet: 0, grund: "kein Adventstag" });

  webpush.setVapidDetails("mailto:" + (env("VAPID_CONTACT") || "kalender@example.com"), env("VAPID_PUBLIC_KEY"), env("VAPID_PRIVATE_KEY"));
  const sb = createClient(env("SUPABASE_URL"), env("SUPABASE_SERVICE_ROLE_KEY"));
  let q = sb.from("push_subscriptions").select("endpoint, p256dh, auth, user_id");
  if (body.test && body.user_id) q = q.eq("user_id", body.user_id);
  const { data: subs, error } = await q;
  if (error) return Response.json({ fehler: error.message }, { status: 500 });

  const morgen = {
    title: day === 24 ? "Frohe Weihnachten! 🎄" : "Türchen " + day + " ist offen",
    body: day === 24 ? "Das letzte Türchen wartet auf dich." : "Guten Morgen! Heute wartet Türchen " + day + " auf dich.",
  };
  const fertig = { title: "Türchen " + day + ": Die Antworten sind da", body: "Schau dir an, was die anderen geantwortet haben." };
  const offen = { title: "Türchen " + day + ": Vergiss nicht zu antworten", body: "Du hast noch bis Mitternacht Zeit." };
  // Emoji-Quiz-Tag: abends startet das Quiz, für alle dieselbe Nachricht
  const { data: tuer } = await sb.from("doors").select("kind, question").eq("day", day).maybeSingle();
  const istQuiz = tuer?.kind === "aufgabe" && (tuer.question || "").includes("{person}");
  const istMontag = tuer?.kind === "montag";
  const istReaktion = ["frage", "meme", "foto", "zeichnen", "frei"].includes(tuer?.kind);
  if (istReaktion) fertig.body = "Schau dir die Antworten der anderen an und vergib bis Mitternacht deine Emojis (sonst −1).";
  if (["spiel", "takt", "raten", "filme"].includes(tuer?.kind)) offen.title = "Türchen " + day + ": Vergiss nicht mitzuspielen";
  const montag = { title: "Türchen " + day + ": Montagsmaler", body: "Jetzt raten: Was haben die anderen gezeichnet?" };
  const quiz = { title: "Türchen " + day + ": Das Emoji-Quiz läuft", body: "Errate, wen die anderen mit ihren Emojis beschrieben haben." };
  // Abends: Wer heute schon mitgemacht hat (Antwort oder Beitrag)?
  const dabei = new Set<string>();
  if (abend) {
    const [a, p] = await Promise.all([
      sb.from("answers").select("user_id").eq("day", day),
      sb.from("posts").select("user_id").eq("day", day),
    ]);
    [...(a.data ?? []), ...(p.data ?? [])].forEach(r => dabei.add(r.user_id));
  }
  const payloadFor = (uid: string) => JSON.stringify({
    ...(abend ? (istMontag ? montag : istQuiz ? quiz : dabei.has(uid) ? fertig : offen) : morgen),
    url: "/",
    tag: "tuer-" + day + (abend ? "-abend" : ""),
  });

  let ok = 0, weg = 0;
  await Promise.all((subs ?? []).map(async s => {
    try {
      await webpush.sendNotification({ endpoint: s.endpoint, keys: { p256dh: s.p256dh, auth: s.auth } }, payloadFor(s.user_id), { TTL: 4 * 3600 });
      ok++;
    } catch (e) {
      // 404/410: Gerät hat sich abgemeldet oder die App wurde gelöscht → aufräumen
      const code = (e as { statusCode?: number }).statusCode;
      if (code === 404 || code === 410) { await sb.from("push_subscriptions").delete().eq("endpoint", s.endpoint); weg++; }
      else console.error("Push fehlgeschlagen", code, (e as Error).message);
    }
  }));
  return Response.json({ tag: day, abend, gesendet: ok, entfernt: weg, geraete: subs?.length ?? 0 });
});
