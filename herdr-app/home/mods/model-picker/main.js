// cmd-e (keys.json: "mod.open:model-picker"): open the focused terminal's model picker.
// Sends /model + Enter to Antigravity CLI (agy), which has no native model-picker
// shortcut, and alt-e to Claude Code, Codex, Pi, and other terminals.
// Uses terminal.send_key (not `hc keys`) so keys go straight over the attached typing
// connection without herdr-core's ~3s quiet-gate delay.
// It opens as an invisible overlay only to send those keys, then closes itself.
// Outside an overlay (herdr-app check) it does nothing.
import { View, div } from "gpui-kit";
import { checking, focused, hc, run, props, closeOverlay } from "herdr";

const INTERPRETERS = new Set(["node", "bun", "deno", "python", "python3"]);
const AGY_KEYS = ["/", "m", "o", "d", "e", "l", "enter"];

function basename(value) {
  return String(value || "").replace(/\/+$/, "").split("/").pop().replace(/^-+/, "");
}

function isAgy(info) {
  const fg = info?.foreground;
  if (!fg || typeof fg !== "object") return false;
  const argv = Array.isArray(fg.argv) ? fg.argv : [];
  const first = basename(argv[0]);
  if (first === "agy") return true;
  if (INTERPRETERS.has(first) && argv.length > 1 && basename(argv[1]) === "agy") return true;
  return basename(fg.name) === "agy";
}

export default class ModelPicker extends View {
  init(_props, cx) {
    if (checking()) return;
    const overlay = props()?.overlay;
    if (!overlay) return;
    const f = focused();
    const terminal = f?.shown || f?.terminal || f?.agent;
    if (!terminal) return closeOverlay(overlay);
    cx.spawn(async () => {
      try {
        let agy = false;
        const r = await hc(["get", terminal, "--json"]);
        if (r.code === 0 && r.stdout) {
          try {
            agy = isAgy(JSON.parse(r.stdout));
          } catch (_) {}
        }
        if (agy) {
          for (const keys of AGY_KEYS) {
            run("terminal.send_key", { keys, terminal });
          }
        } else {
          run("terminal.send_key", { keys: "alt-e", terminal });
        }
      } catch (e) {
        console.log(`model-picker: ${e}`);
      } finally {
        closeOverlay(overlay);
      }
    });
  }
  render() {
    return div();
  }
}
