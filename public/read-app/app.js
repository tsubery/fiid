import { Application } from "stimulus";
import { logger } from "log";
import { ReaderController } from "reader_controller";
import { applySettings, SettingsController } from "settings_controller";

const log = logger("app");
applySettings();

const application = Application.start();
application.handleError = (error, message, detail) => log.error(message, error, detail);
application.register("reader", ReaderController);
application.register("settings", SettingsController);

if ("serviceWorker" in navigator) {
  navigator.serviceWorker
    .register("/read/service_worker", { scope: "/read" })
    .then((registration) => log.info("offline support ready, scope", registration.scope))
    .catch((error) => log.error("no offline support", error));
} else {
  log.warn("no service worker here (needs https): the page won't open offline");
}
