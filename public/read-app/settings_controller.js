import { Controller } from "stimulus";
import { assert, logger } from "log";

const log = logger("settings");
const SIZES = { small: "1.0625rem", medium: "1.1875rem", large: "1.3125rem", huge: "1.5rem" };
const darkScheme = matchMedia("(prefers-color-scheme: dark)");

export function readSettings() {
  try {
    return { theme: "auto", size: "medium", days: "", ...JSON.parse(localStorage.getItem("read.settings")) };
  } catch (error) {
    log.warn("saved settings are unreadable, using defaults", error);
    return { theme: "auto", size: "medium", days: "" };
  }
}

// Called before the page is drawn as well, see app.js
export function applySettings() {
  const { theme, size } = readSettings();
  const dark = theme === "dark" || (theme === "auto" && darkScheme.matches);
  document.documentElement.classList.toggle("dark", dark);
  document.documentElement.style.setProperty("--reading-size", SIZES[size] ?? SIZES.medium);
}

export class SettingsController extends Controller {
  static targets = ["dialog", "form"];

  connect() {
    darkScheme.addEventListener("change", applySettings);
  }

  disconnect() {
    darkScheme.removeEventListener("change", applySettings);
  }

  open() {
    for (const [name, value] of Object.entries(readSettings())) {
      const field = this.formTarget.elements[name];
      if (field) field.value = value;
    }
    this.dialogTarget.showModal();
  }

  change() {
    const before = readSettings();
    const settings = Object.fromEntries(new FormData(this.formTarget));
    assert(settings.theme in { auto: 1, light: 1, dark: 1 }, `known theme, got ${settings.theme}`);
    assert(settings.size in SIZES, `known size, got ${settings.size}`);
    localStorage.setItem("read.settings", JSON.stringify(settings));
    log.info("saved", settings);
    applySettings();
    if (settings.days !== before.days) this.dispatch("reload");
  }
}
