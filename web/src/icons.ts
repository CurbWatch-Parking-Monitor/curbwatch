import { Component, Input } from "@angular/core";

const icons: Record<string, string> = {
  receipt: "M5 3l3 2 4-2 4 2 3-2v18l-3-2-4 2-4-2-3 2Z M9 9h6 M9 13h4",
  sign: "M12 3v18 M3 5h15l3 3-3 3H3Z M21 14H6l-3 3 3 3h15Z",
  meter:
    "M12 2c-6 0-8 5-6 10l2 6h8l2-6c2-5 0-10-6-10Z M12 18v4 M8 9q4-6 8 0 M11 13h2",
  gauge:
    "M3 18a10 10 0 1 1 18 0 M6 13H4 M7 9l-1-1 M12 5v2 M18 8l-1 1 M20 13h-2 M12 16l4-5 M13 16a1 1 0 1 1-2 0 1 1 0 0 1 2 0",
  car: "M3 16v-5l2-6h14l2 6v5H3Z M3 11h18 M5 16v3H3v-3 M19 16v3h2v-3 M6 13.5h1 M17 13.5h1 M2 9h2 M20 9h2",
  plate:
    "M4 5h16q2 0 2 2v10q0 2-2 2H4q-2 0-2-2V7q0-2 2-2 M5 9h.1 M5 15h.1 M19 9h.1 M19 15h.1",
  locate: "M21 3 3 11l7.4 2.5L13 21Z",
  search: "M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0 M15 15l6 6",
  profile: "M16 7a4 4 0 1 1-8 0 4 4 0 0 1 8 0 M4 21q0-8 8-8t8 8Z",
  bug: "M8 8V7a4 4 0 0 1 8 0v1M9 4 7 2m8 2 2-2M6 11a3 3 0 0 1 3-3h6a3 3 0 0 1 3 3v4a6 6 0 0 1-12 0zM12 13v8M6 10 3 7m3 7H2m5 4-3 3m14-11 3-3m-3 7h4m-5 4 3 3",
  back: "M15 5l-7 7 7 7",
  external: "M14 4h6v6M20 4 10 14M10 5H5v14h14v-5",
  right: "M9 5l7 7-7 7",
  up: "m5 15 7-7 7 7",
  down: "m5 9 7 7 7-7",
  close: "M5 5l14 14M5 19 19 5",
  add: "M4 12h16M12 4v16",
  check: "m4 12 5 5L20 6",
  pin: "M19 10c0 5-7 12-7 12s-7-7-7-12a7 7 0 1 1 14 0 M14 10a2 2 0 1 1-4 0 2 2 0 0 1 4 0",
  camera: "M2 7h5l2-3h6l2 3h5v13H2Z M16 13a4 4 0 1 1-8 0 4 4 0 1 1 8 0",
  ticket: "M2 6h20v4q-4 2 0 4v4H2v-4q4-2 0-4Z M15 7v2m0 2v2m0 2v2",
  bell: "M4 18h16l-2-4v-4a6 6 0 1 0-12 0v4zM10 21h4M12 2v2",
  clock: "M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0 M12 7v5l3 2",
};
@Component({
  selector: "cw-icon",
  template:
    '<svg viewBox="0 0 24 24" aria-hidden="true" [attr.fill]="name===\'profile\'||solid?\'currentColor\':\'none\'" stroke="currentColor" stroke-width="2.1" stroke-linejoin="round" stroke-linecap="round"><path [attr.d]="paths[name]"/></svg>',
  styles: [
    ":host{display:inline-flex;width:1.25em;height:1.25em;flex:none;vertical-align:middle}svg{width:100%;height:100%}",
  ],
})
export class Icon {
  @Input() name = "";
  @Input() solid = false;
  paths = icons;
}
