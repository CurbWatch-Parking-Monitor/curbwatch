import { bootstrapApplication } from "@angular/platform-browser";
import { provideHttpClient, withXsrfConfiguration } from "@angular/common/http";
import { provideZoneChangeDetection } from "@angular/core";
import { App } from "./app";
bootstrapApplication(App, {
  providers: [
    provideZoneChangeDetection({ eventCoalescing: true }),
    provideHttpClient(
      withXsrfConfiguration({
        cookieName: "csrftoken",
        headerName: "X-CSRFToken",
      }),
    ),
  ],
}).catch(console.error);
