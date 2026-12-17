import { ChangeDetectionStrategy, Component } from "@angular/core";

type DocumentName = "privacy" | "terms";
type Block = { kind: "h2" | "p" | "li"; text: string };

@Component({
  selector: "cw-legal",
  changeDetection: ChangeDetectionStrategy.Default,
  styles: [
    `
      :host {
        display: contents;
      }
      article {
        padding: 8px 22px 24px;
        text-align: left;
        font-size: 1rem;
      }
      h2 {
        margin-top: 1.4em;
      }
      p {
        margin-top: 0.8em;
        line-height: 1.5;
      }
    `,
  ],
  template: `
    <button class="blue" (click)="open(doc, 'privacy')">Privacy Policy</button>
    <button class="blue" (click)="open(doc, 'terms')">
      Terms and Conditions
    </button>
    <dialog
      #doc
      aria-labelledby="legal-title"
      (cancel)="$event.stopPropagation()"
    >
      <header>
        <h1 id="legal-title">
          {{ page === "privacy" ? "Privacy Policy" : "Terms and Conditions" }}
        </h1>
        <button class="soft" (click)="doc.close()">Done</button>
      </header>
      <article>
        @if (documents) {
          @for (block of documents[page]; track $index) {
            @if (block.kind === "h2") {
              <h2>{{ block.text }}</h2>
            } @else {
              <p>{{ block.kind === "li" ? "• " : "" }}{{ block.text }}</p>
            }
          }
        } @else if (failed) {
          <p role="alert">Couldn’t load this document.</p>
          <button class="soft" (click)="load()">Try again</button>
        } @else {
          <p role="status">Loading…</p>
        }
      </article>
    </dialog>
  `,
})
export class Legal {
  page: DocumentName = "privacy";
  documents?: Record<DocumentName, Block[]>;
  failed = false;
  private loading = false;

  open(dialog: HTMLDialogElement, page: DocumentName) {
    this.page = page;
    dialog.showModal();
    dialog.scrollTop = 0;
    if (!this.documents && !this.loading) void this.load();
  }

  async load() {
    this.failed = false;
    this.loading = true;
    try {
      const response = await fetch("/api/v1/web/legal/", {
        credentials: "omit",
        redirect: "error",
      });
      if (!response.ok) throw Error();
      const data = await response.json();
      if (!data.privacy?.length || !data.terms?.length) throw Error();
      this.documents = data;
    } catch {
      this.failed = true;
    } finally {
      this.loading = false;
    }
  }
}
