import { bootstrapApplication } from "@angular/platform-browser";
import { provideHttpClient, withXsrfConfiguration } from "@angular/common/http";
import {
  ErrorHandler,
  provideBrowserGlobalErrorListeners,
  provideZoneChangeDetection,
} from "@angular/core";
import { Session } from "./session";
import { webErrors } from "./monitoring";

bootstrapApplication(Session, {
  providers: [
    provideBrowserGlobalErrorListeners(),
    { provide: ErrorHandler, useValue: webErrors },
    provideZoneChangeDetection({ eventCoalescing: true }),
    provideHttpClient(
      withXsrfConfiguration({
        cookieName: "csrftoken",
        headerName: "X-CSRFToken",
      }),
    ),
  ],
}).catch((error) => webErrors.handleError(error));
