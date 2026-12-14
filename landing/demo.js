// File previews have no server to redirect the account links.
if (location.protocol === "file:") {
  for (const link of document.querySelectorAll(".account-links a")) {
    link.href = "https://app.curbwatch.io/#" + link.getAttribute("href").split("/")[1];
  }
}

// City of Syracuse Open Data, via the iOS snapshot ending 2026-12-09.
// Each stay counts distinct Tuesdays with tickets from 10 AM onward.
// The hourly series counts each hour separately, so it cannot be summed.
const durations = [1, 2, 4, 8, 12];
const blocks = [
  { name: "Marshall St", number: 100, road: [170, 240, 340, 240],
    stays: [7, 9, 20, 21, 25], hourly: [0,0,0,0,0,0,0,0,0,2,7,4,2,12,6,3,0,0,0,3,0,2,2,0] },
  { name: "S Crouse Ave", number: 700, road: [170, 120, 170, 240],
    stays: [7, 8, 12, 14, 14], hourly: [0,0,0,0,0,0,0,0,0,0,7,1,2,4,2,0,0,0,0,0,0,0,0,0] },
  { name: "University Ave", number: 700, road: [340, 120, 340, 240],
    stays: [4, 8, 9, 12, 12], hourly: [0,0,0,0,0,0,0,0,0,0,4,4,0,1,4,0,0,0,0,0,0,0,0,0] },
  { name: "Walnut Pl", number: 300, road: [456, 240, 456, 360],
    stays: [15, 21, 25, 33, 33], hourly: [1,0,0,0,0,0,0,0,0,1,15,7,0,9,11,1,0,0,0,1,0,0,0,0] },
  { name: "Waverly Ave", number: 200, road: [340, 360, 510, 360],
    stays: [9, 10, 12, 15, 15], hourly: [0,0,0,0,0,0,0,0,0,1,9,1,0,7,7,1,0,0,0,0,0,0,0,0] },
];

const $ = selector => document.querySelector(selector);
const panel = $("#panel");
let block = blocks[0];
let duration = 4;
let page = "risk";
let parking;
let timer;

function activity(street) {
  const count = street.stays[durations.indexOf(duration)];
  const percent = Math.round(count / 52 * 100);
  const level = count / 52 < .25 ? "Low" : count / 52 < .60 ? "Moderate" : "High";
  const colors = {
    Low: ["#33d6bf", "#29c285"],
    Moderate: ["#29c285", "#ffa31a"],
    High: ["#ffa31a", "#ff4554"]
  };
  return { count, percent, level, colors: colors[level] };
}

function showLocation(street) {
  // Center the chosen segment after applying the street grid's -12° rotation.
  const [x, y, x2, y2] = street.road;
  const dx = (x + x2) / 2 - 255;
  const dy = (y + y2) / 2 - 240;
  const angle = -12 * Math.PI / 180;
  const left = dx * Math.cos(angle) - dy * Math.sin(angle);
  const top = dx * Math.sin(angle) + dy * Math.cos(angle);
  $("#streets").setAttribute("viewBox", `${left} ${top} 400 440`);
  $("#nearby").innerHTML = blocks.map(other => {
    const [x1, y1, x2, y2] = other.road;
    const gapX = x1 === x2 ? 0 : 8;
    const gapY = y1 === y2 ? 0 : 8;
    return `<path d="M${x1+gapX} ${y1+gapY}L${x2-gapX} ${y2-gapY}" stroke="${activity(other).colors[1]}" opacity=".7"/>`;
  }).join("");
  for (const line of document.querySelectorAll("#highlight-outline, #highlight, #stripe")) {
    line.setAttribute("d", `M${x} ${y}L${x2} ${y2}`);
  }
  $("#highlight").setAttribute("stroke", activity(street).colors[1]);
  $("#sign").innerHTML = `${street.name} <b>${street.number}</b>`;
  $(".pin").classList.toggle("saved", street === parking?.street);
  // Keep map labels out of the status bar and the selected street sign.
  const statusBottom = $(".status").getBoundingClientRect().bottom;
  const sign = $("#sign").getBoundingClientRect();
  for (const label of document.querySelectorAll(".labels text")) {
    const box = label.getBoundingClientRect();
    const overlaps = box.left < sign.right && box.right > sign.left &&
      box.top < sign.bottom && box.bottom > sign.top;
    label.style.visibility = box.top < statusBottom || overlaps ? "hidden" : "";
  }
}

function title(caption, name, detail, action = "", label = "") {
  return `<div class="panel-title">
    <div>
      <small><svg aria-hidden="true"><use href="#location"/></svg>${caption}</small>
      <h3>${name}</h3><p>${detail}</p>
    </div>
    ${action ? `<button class="soft" data-page="${action}">${label}</button>` : ""}
  </div>`;
}

function risk() {
  const { count, percent, level, colors } = activity(block);
  const end = 10 + duration;
  const until = end < 12 ? "11 AM" : `${end === 12 ? 12 : end - 12} PM`;
  return title(block === blocks[0] ? "You’re on" : "Checking", block.name, `${block.number} block`, "search", "Change") + `
    <div class="content">
      <div class="activity" aria-live="polite" data-level="${level}">
        <div class="dial">
          <svg viewBox="0 0 100 100" aria-hidden="true">
            <defs><linearGradient id="arc" x2="85%" y2="0%" x1="0%" y1="80%">
              <stop stop-color="${colors[0]}"/><stop offset="1" stop-color="${colors[1]}"/>
            </linearGradient></defs>
            <path d="M19 81a44 44 0 1 1 62 0" class="track"/>
            <path d="M19 81a44 44 0 1 1 62 0" class="fill" stroke="url(#arc)" pathLength="100" stroke-dasharray="${percent} 100"/>
          </svg>
          <span class="value">${percent}%</span><small>Activity</small>
        </div>
        <div><strong>${level} activity</strong>
          <p>Ticketed on <b>${count} of the last 52</b> Tuesdays, 10&nbsp;AM – ${until.replace(" ", "&nbsp;")}.</p>
        </div>
      </div>
      <div class="picker">Parking for
        <div class="segments" role="group" aria-label="Parking duration">
          ${durations.map(h => `<button data-hours="${h}" aria-pressed="${h === duration}">${h} hr</button>`).join("")}
        </div>
      </div>
      <button class="more" data-page="hours">Today, hour by hour
        <span>More<svg viewBox="0 0 24 24" aria-hidden="true"><path d="m6 15 6-6 6 6"/></svg></span>
      </button>
    </div>`;
}

function hours() {
  const max = Math.max(...block.hourly);
  const peak = block.hourly.indexOf(max);
  const clock = hour => (hour % 12 || 12) + (hour < 12 ? " AM" : " PM");
  return title("Tuesdays", block.name, `${block.number} block`, "risk", "Done") + `
    <div class="content">
      <b>Ticket activity by hour</b>
      <div>
        <div class="chart" role="img" aria-label="Tuesdays with tickets per hour from midnight: ${block.hourly.join(", ")}">
          ${block.hourly.map((n,i) => `<span style="height:${n / max * 100}%" title="${clock(i)} · ${n} of 52 Tuesdays"></span>`).join("")}
        </div>
        <div class="ticks"><span>12 AM</span><span>6 AM</span><span>Noon</span><span>6 PM</span></div>
      </div>
      <p class="note">Busiest at ${clock(peak)}. Tickets appeared during that hour on ${max} of 52 Tuesdays.</p>
    </div>`;
}

function choose() {
  return title("Syracuse, NY", "Choose a block", "Demo streets", "risk", "Cancel") + `
    <div class="content list">
      ${blocks.map((street,i) => `<button data-block="${i}">${street.name} <span>${street.number} block</span></button>`).join("")}
    </div>`;
}

function parked() {
  if (!parking) {
    return title("Parked", block.name, `${block.number} block`, "risk", "Change") + `
      <div class="content center">
        <svg aria-hidden="true"><use href="#car"/></svg>
        <b>Parking for ${duration} hr</b>
        <p class="note">Save this block and start a timer. Reminders are off in this demo.</p>
        <button class="primary" data-action="save">I Parked Here</button>
      </div>`;
  }
  return title("Parked", parking.street.name, `${parking.street.number} block`) + `
    <div class="content parked">
      <div class="countdown">
        <svg viewBox="0 0 48 48" class="timer-ring" aria-hidden="true">
          <circle cx="24" cy="24" r="21" stroke="var(--line)"/>
          <circle cx="24" cy="24" r="21" pathLength="100" stroke-dasharray="100" class="fill"/>
          <use href="#car" x="13" y="13" width="22" height="22" stroke-width="2.3"/>
        </svg>
        <div><b class="timer"></b><div class="note">Time remaining</div></div>
      </div>
      <button class="soft" data-action="extend">Add an hour</button>
      <button class="primary" data-action="leave">I’ve Left</button>
      <span class="note">Demo · Reminders off</span>
    </div>`;
}

function tick() {
  const seconds = Math.max(0, Math.ceil((parking.until - Date.now()) / 1000));
  const parts = [Math.floor(seconds / 3600), Math.floor(seconds / 60) % 60, seconds % 60];
  $(".timer").textContent = seconds ? parts.map(n => String(n).padStart(2,"0")).join(":") : "Time’s up";
  $(".timer-ring .fill").style.strokeDashoffset = 100 * (1 - seconds / parking.total);
  if (!seconds) clearInterval(timer);
}

function vehicles() {
  return title("Vehicles", "My vehicles", "1 sample vehicle", "risk", "Done") + `
    <div class="content garage">
      <div class="plate"><small>New York</small>CW-DEMO<small>Empire State</small></div>
      <div class="balance">
        <div><small>Balance due</small><b>$0.00</b></div>
        <div><small>Total paid</small><b>$35.00</b></div>
      </div>
      <button data-page="ticket" class="ticket-row">
        <span>Marshall St<small>Meter expired</small></span>
        <span class="paid">Paid</span>
        <svg viewBox="0 0 24 24" aria-hidden="true"><path d="m9 5 7 7-7 7"/></svg>
      </button>
    </div>`;
}

function ticket() {
  return title("Sample ticket", "Marshall St", "Syracuse, NY", "vehicles", "Back") + `
    <div class="content ticket-detail">
      <div class="caption">CW-DEMO</div>
      <b>Meter expired</b>
      <span class="note">October 6, 2026 · 10:32 AM</span>
      <div class="balance"><div><small>Amount</small><b>$35.00</b></div>
        <div><small>Status</small><b class="paid">Paid</b></div>
      </div>
      <button class="soft" data-page="vehicles">My vehicles</button>
    </div>`;
}

const reducedMotion = matchMedia("(prefers-reduced-motion: reduce)");
const rail = $(".rail");
const sheet = $(".sheet");
const story = $(".story");
const stage = $(".story .page");

function motion(element, frames, duration = 420, delay = 0) {
  if (reducedMotion.matches || !element) return;
  return element.animate(frames, {
    duration, delay, easing: "cubic-bezier(.22,.75,.25,1)", fill: "backwards"
  });
}

function render(nextPage, direction = 1) {
  if (nextPage === "locate") {
    block = blocks[0];
    nextPage = "risk";
  }
  const previous = page;
  const oldRate = $(".dial .value")?.textContent;
  const wasParked = $(".pin").classList.contains("saved");
  page = nextPage;
  clearInterval(timer);
  // Keep the timer alive until its panel is actually replaced on the way back.
  if (step < parkStep && page === "risk" && parking?.automatic) parking = undefined;
  showLocation(page === "park" && parking ? parking.street : block);
  const views = { risk, search: choose, hours, park: parked, vehicles, ticket };
  sheet.dataset.view = page;
  panel.innerHTML = views[page]();
  if (page === "park" && parking) {
    timer = setInterval(tick, 1000);
    tick();
  }
  const active = { hours: "risk", ticket: "vehicles" }[page] ?? page;
  for (const control of rail.querySelectorAll("button")) {
    control.setAttribute("aria-pressed", control.dataset.page === active);
    control.title = control.getAttribute("aria-label");
  }

  if (previous !== page || wasParked !== Boolean(parking)) {
    const shift = 18 * direction;
    for (const [i, part] of [...panel.children].entries()) {
      motion(part, [{ opacity: 0, transform: `translateY(${shift}px)` },
        { opacity: 1, transform: "none" }], 460, i * 60);
    }
  }
  if (page === "risk" && oldRate && oldRate !== $(".dial .value").textContent) {
    motion($(".dial .fill"), [{ strokeDasharray: parseInt(oldRate) + " 100" },
      { strokeDasharray: activity(block).percent + " 100" }], 600);
    motion($(".dial .value"), [{ opacity: 0, transform: "translateY(6px)" }, { opacity: 1, transform: "none" }]);
  }
  if (page === "vehicles") {
    motion($(".plate"), [{ opacity: 0, transform: "translateY(16px) scale(.94)" },
      { opacity: 1, transform: "none" }], 600, 90);
    motion($(".balance"), [{ opacity: 0, transform: "translateY(10px)" },
      { opacity: 1, transform: "none" }], 440, 250);
  }
  if (page === "park" && parking && !wasParked) {
    motion($(".pin svg"), [{ transform: "scale(.3)" }, { transform: "scale(1.16)" }, { transform: "none" }], 480);
    motion($(".timer-ring .fill"), [{ strokeDashoffset: 100 }, { strokeDashoffset: 0 }], 780);
  }
}

function activate(button, automatic = false) {
  const { page: target, hours, block: index, action } = button.dataset;
  const name = target || action || (hours ? "duration" : "block");
  window.trackSite?.("phone." + name, automatic ? "simulation" : "visitor");
  const restoreFocus = !automatic && panel.contains(button);
  if (hours) duration = Number(hours);
  if (index !== undefined) block = blocks[index];
  if (action === "save") parking = { street: block, until: Date.now() + duration * 3600000, total: duration * 3600, automatic };
  if (action === "leave") parking = undefined;
  if (action === "extend") {
    parking.total = parking.until > Date.now() ? parking.total + 3600 : 3600;
    parking.until = Math.max(Date.now(), parking.until) + 3600000;
    parking.automatic = false;
  }
  render(target || (index !== undefined ? "risk" : page));
  if (restoreFocus) {
    const focus = hours ? panel.querySelector(`[data-hours="${hours}"]`) : panel.querySelector("button");
    focus?.focus({ preventScroll: true });
  }
}

// Each scene describes its copy and the same real controls a visitor can use.
// Delays are relative to the preceding tap, never to a particular scroll speed.
const scenes = [
  { page: "risk", taps: [] },
  { page: "risk", title: "Check a ", accent: "block.", next: "Save a spot",
    text: "Choose how long you’ll stay to see how often this block had tickets at that time on past Tuesdays.",
    taps: [{ wait: 520, control: '[data-hours="2"]' }] },
  { page: "park", title: "Save your ", accent: "spot.", next: "See vehicles",
    text: "Save your spot and start a timer. On iPhone, get a reminder 15 minutes before it’s time to leave.",
    taps: [{ wait: 800, control: '[data-action="save"]' }] },
  { page: "vehicles", title: "See your ", accent: "vehicles.", next: "Back to top",
    text: "Scan a plate on iPhone to check your balance and ticket history. Tap the sample ticket for details.",
    taps: [] }
];
const parkStep = scenes.findIndex(scene => scene.page === "park");

let step = 0;
let pendingTap;
let demonstratedDuration;
function cancelDemo() {
  clearTimeout(pendingTap);
  sheet.querySelector(".tapping")?.classList.remove("tapping");
}

function play(taps) {
  if (!taps.length) return;
  const [{ control, wait }, ...rest] = taps;
  function press() {
    const button = sheet.querySelector(control);
    if (!button) return play(rest);
    function release() {
      button.classList.remove("tapping");
      if (button.dataset.hours) demonstratedDuration ??= duration;
      activate(button, true);
      play(rest);
    }
    if (reducedMotion.matches) return release();
    button.classList.add("tapping");
    pendingTap = setTimeout(release, 340);
  }
  if (reducedMotion.matches) press();
  else pendingTap = setTimeout(press, wait);
}

// Manual interaction always takes precedence, even halfway through a simulated tap.
sheet.addEventListener("pointerdown", event => {
  if (event.target.closest("button") && event.pointerType !== "touch") cancelDemo();
});
sheet.addEventListener("keydown", cancelDemo);
sheet.addEventListener("click", event => {
  const button = event.target.closest("button");
  if (!button) return;
  cancelDemo();
  if (button.dataset.hours || button.dataset.action) demonstratedDuration = undefined;
  activate(button);
});

function present(index) {
  if (index === step) return;
  cancelDemo();
  const direction = Math.sign(index - step);
  step = index;
  const scene = scenes[step];
  const home = step === 0;
  window.trackSite?.(home ? "tour.home" : "tour." + scene.page);
  const keyboard = $(".intro").contains(document.activeElement) || document.activeElement === $("#explore");
  $("#welcome").inert = !home;
  $("#tour").inert = home;
  $("#explore").inert = !home;
  if (!home) {
    $("#step-title").innerHTML = `${scene.title}<span>${scene.accent}</span>`;
    $("#step-text").textContent = scene.text;
    $("#progress").textContent = `${step} of ${scenes.length - 1}`;
    $("#next span").textContent = scene.next;
    $("#next").classList.toggle("restart", step === scenes.length - 1);
    $("#back").setAttribute("aria-label", step === 1 ? "Back to top" : scenes[step - 1].title + scenes[step - 1].accent);
  }
  story.dataset.step = step;
  const phone = $(".phone");
  phone.getAnimations().forEach(animation => animation.cancel());
  motion(phone, [
    { transform: "none" },
    { transform: `translateY(-6px) rotateY(${direction * 3}deg) scale(1.015)`, offset: .32 },
    { transform: "none" }
  ], 1000);
  const copy = home ? $("#welcome") : $("#tour");
  const parts = copy.querySelectorAll("h1, h2, p, .actions");
  parts.forEach((part, i) => {
    part.getAnimations().forEach(a => a.cancel());
    motion(part, [{ opacity: 0, transform: `translateY(${direction * 30}px)` },
      { opacity: 1, transform: "none" }], 540, 55 * i);
  });
  if (keyboard) $(home ? "#start" : "#next").focus({ preventScroll: true });

  if (home && demonstratedDuration !== undefined) {
    duration = demonstratedDuration;
    demonstratedDuration = undefined;
  }
  if (home || scene.page === page) {
    render(scene.page, direction);
  } else {
    play([{ wait: 100, control: `.rail [data-page="${scene.page}"]` }, ...scene.taps]);
    return;
  }
  play(scene.taps);
}

// Native scrolling drives a single sticky stage. On a short screen the stage
// scrolls up just far enough to keep the phone controls and text in reach.
const runway = $(".runway");
const intro = $(".intro");
runway.style.setProperty("--count", scenes.length - 1);
let overhang = 0;
let stride = 0;
let destination;
function measure() {
  overhang = Math.max(0, stage.offsetHeight - window.innerHeight);
  stage.style.top = -overhang + "px";
  stride = runway.offsetHeight / (scenes.length - 1);
  syncScroll();
}
function syncScroll() {
  if (destination !== undefined) {
    if (Math.abs(scrollY - destination) > 2) return;
    destination = undefined;
  }
  const position = Math.max(0, (scrollY - overhang) / stride);
  const current = Math.min(scenes.length - 1, position < .22 ? 0 : Math.max(1, Math.floor(position + .65)));
  if (current !== step) present(current);
  // Let the copy follow the scroll a little between chapters.
  const offset = Math.max(-1, Math.min(1, (current - position) * 3));
  intro.style.translate = reducedMotion.matches || overhang ? "" : `0 ${Math.round(offset * 18)}px`;
}
function goTo(index) {
  index = index % scenes.length;
  intro.style.translate = "";
  destination = index === 0 ? 0 : Math.round(overhang + index * stride);
  present(index);
  window.scrollTo({ top: destination, behavior: reducedMotion.matches ? "instant" : "smooth" });
}
function releaseScroll() {
  destination = undefined;
  syncScroll();
}
new ResizeObserver(measure).observe(stage);
window.addEventListener("resize", measure);
window.addEventListener("scroll", syncScroll, { passive: true });
window.addEventListener("scrollend", releaseScroll);
for (const event of ["wheel", "touchstart", "keydown"]) {
  window.addEventListener(event, () => { destination = undefined; }, { passive: true });
}

$("#start").onclick = () => goTo(parkStep);
$("#explore").onclick = () => goTo(1);
$("#back").onclick = () => goTo(step - 1);
$("#next").onclick = () => goTo(step + 1);
$("#about-demo").onclick = () => {
  $("#about").close();
  goTo(parkStep);
};
for (const button of document.querySelectorAll("[data-dialog]")) {
  button.onclick = () => document.getElementById(button.dataset.dialog).showModal();
}
render("risk");
measure();
