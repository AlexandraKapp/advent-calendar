import { sb } from "./supabase.js";
import { toast } from "./ui.js";

// Morgen-Erinnerung per Web-Push. Auf dem iPhone nur in der App auf dem Startbildschirm (ab iOS 16.4).
const VAPID = import.meta.env.VITE_VAPID_PUBLIC_KEY;
const isIOS = /iPad|iPhone|iPod/.test(navigator.userAgent) || (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);
const standalone = () => window.matchMedia?.("(display-mode: standalone)").matches || navigator.standalone === true;

export const pushSupported = () => !!VAPID && "serviceWorker" in navigator && "PushManager" in window && "Notification" in window;

// Service Worker gleich beim Start anmelden (schadet nicht, wenn man keine Erinnerung will)
export function registerSW() {
  if ("serviceWorker" in navigator) navigator.serviceWorker.register("/sw.js").catch(() => {});
}

async function currentSub() {
  if (!pushSupported()) return null;
  const reg = await navigator.serviceWorker.getRegistration("/");
  return reg ? reg.pushManager.getSubscription() : null;
}
export async function pushOn() { return !!(await currentSub()) && Notification.permission === "granted"; }

function keyBytes(b64) {
  const s = atob((b64 + "=".repeat((4 - (b64.length % 4)) % 4)).replace(/-/g, "+").replace(/_/g, "/"));
  return Uint8Array.from(s, c => c.charCodeAt(0));
}

// Gibt zurück, ob die Erinnerung danach an ist
export async function togglePush() {
  if (!pushSupported()) {
    if (isIOS && !standalone()) toast("Auf dem iPhone: erst „Teilen“ → „Zum Home-Bildschirm“, dann dort einschalten.");
    else toast("Dieser Browser kann keine Erinnerungen anzeigen.");
    return false;
  }
  const old = await currentSub();
  if (old && Notification.permission === "granted") {
    await sb.from("push_subscriptions").delete().eq("endpoint", old.endpoint);
    await old.unsubscribe().catch(() => {});
    toast("Erinnerung aus");
    return false;
  }
  const perm = await Notification.requestPermission();
  if (perm !== "granted") { toast("Ohne Erlaubnis keine Erinnerung. Das lässt sich in den Einstellungen ändern."); return false; }
  try {
    const reg = await navigator.serviceWorker.register("/sw.js");
    await navigator.serviceWorker.ready;
    const sub = old || await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: keyBytes(VAPID) });
    const j = sub.toJSON();
    const { error } = await sb.rpc("save_push", { e: j.endpoint, k: j.keys.p256dh, a: j.keys.auth });
    if (error) throw error;
    toast("Erinnerung an: jeden Morgen um 8 Uhr im Dezember");
    return true;
  } catch (e) {
    console.error(e);
    toast("Hat nicht geklappt. Versuch es später noch einmal.");
    return false;
  }
}
