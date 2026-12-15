import { Component, Input, SimpleChanges, inject } from "@angular/core";
import { Store } from "./store";
import { Block, City, days, hour } from "./risk.ts";

type Selection = { anchor: number; focus: number };

@Component({
  selector: "cw-hourly-chart",
  template: `
    @let range = reading;
    @if (city.rate(block, day, range.start, range.count); as rate) {
      @let label = range.label + " · " + rate.percent + "%";
      <div class="more">
        {{ label }}
        <button class="soft" (click)="reset()">Now</button>
      </div>
      <p class="fine">
        Ticketed on {{ rate.n }} of {{ city.data.weeks }} {{ days[day] }}s
      </p>
      <div
        class="bars"
        role="slider"
        tabindex="0"
        aria-label="Hour"
        aria-description="Use the arrow keys to move by hour. Hold Shift to extend the selection."
        aria-valuemin="0"
        aria-valuemax="23"
        [attr.aria-valuenow]="range.focus"
        [attr.aria-valuetext]="label"
        (pointerdown)="begin($event)"
        (pointermove)="move($event)"
        (pointerup)="finish($event)"
        (pointercancel)="cancel($event)"
        (lostpointercapture)="cancel($event)"
        (pointerleave)="hover = undefined"
        (keydown)="navigate($event)"
      >
        <span
          class="selection"
          [style.left.%]="(range.start / 24) * 100"
          [style.width.%]="(range.count / 24) * 100"
        ></span>
        @for (bar of bars; track $index) {
          <i
            [attr.data-level]="bar?.n ? bar.level : null"
            [style.height.%]="bar?.percent"
          ></i>
        }
      </div>
      <div class="axis">
        <span>12 AM</span><span>6 AM</span><span>Noon</span><span>6 PM</span>
      </div>
      <p class="fine chart-hint">Drag across hours to select a range.</p>
    } @else {
      <p class="fine">Not enough ticket history for this block.</p>
    }
  `,
})
export class HourlyChart {
  @Input({ required: true }) city!: City;
  @Input({ required: true }) block!: Block;
  @Input({ required: true }) day!: number;
  @Input({ required: true }) now!: number;
  days = days;
  bars: ReturnType<City["rate"]>[] = [];
  hover?: number;
  selected?: Selection;
  drag?: Selection & { pointerId: number };

  ngOnChanges(changes: SimpleChanges) {
    // Loading more streets can replace the city while the same block is open.
    if (changes["block"] || changes["day"]) this.reset();
    if (changes["block"] || changes["day"] || changes["city"])
      this.bars = Array.from({ length: 24 }, (_, h) =>
        this.city.rate(this.block, this.day, h),
      );
  }

  reset() {
    this.selected = undefined;
    this.drag = undefined;
    this.hover = undefined;
  }

  get reading() {
    const selection = this.drag ?? this.selected;
    const focus = selection?.focus ?? this.hover ?? this.now;
    const anchor = selection?.anchor ?? focus;
    const start = Math.min(anchor, focus);
    const count = Math.abs(focus - anchor) + 1;
    const label =
      count === 24 ? "All day" : hour(start) + " – " + hour(start + count);
    return { anchor, focus, start, count, label };
  }

  private hourAt(event: PointerEvent) {
    const { left, width } = (
      event.currentTarget as HTMLElement
    ).getBoundingClientRect();
    return Math.max(
      0,
      Math.min(23, Math.floor(((event.clientX - left) / width) * 24)),
    );
  }

  begin(event: PointerEvent) {
    if (!event.isPrimary || event.button !== 0) return;
    (event.currentTarget as HTMLElement).setPointerCapture(event.pointerId);
    const focus = this.hourAt(event);
    this.hover = undefined;
    this.drag = {
      pointerId: event.pointerId,
      anchor: event.shiftKey ? (this.selected?.anchor ?? this.now) : focus,
      focus,
    };
  }

  move(event: PointerEvent) {
    if (this.drag?.pointerId === event.pointerId)
      this.drag.focus = this.hourAt(event);
    else if (!this.selected && event.pointerType === "mouse" && !event.buttons)
      this.hover = this.hourAt(event);
  }

  finish(event: PointerEvent) {
    if (this.drag?.pointerId !== event.pointerId) return;
    this.selected = { anchor: this.drag.anchor, focus: this.hourAt(event) };
    this.report();
    this.drag = undefined;
  }

  cancel(event: PointerEvent) {
    if (this.drag?.pointerId === event.pointerId) this.drag = undefined;
  }

  navigate(event: KeyboardEvent) {
    const { anchor, focus } = this.reading;
    let next: number;
    switch (event.key) {
      case "Home":
        next = 0;
        break;
      case "End":
        next = 23;
        break;
      case "ArrowLeft":
      case "ArrowDown":
        next = focus - 1;
        break;
      case "ArrowRight":
      case "ArrowUp":
        next = focus + 1;
        break;
      default:
        return;
    }
    event.preventDefault();
    next = event.shiftKey ? Math.max(0, Math.min(23, next)) : (next + 24) % 24;
    this.selected = { anchor: event.shiftKey ? anchor : next, focus: next };
    this.report();
  }
  private events = inject(Store).events;
  private report() {
    this.events.record("history_explored", {
      mode: this.selected?.anchor === this.selected?.focus ? "hour" : "range",
    });
  }
}
