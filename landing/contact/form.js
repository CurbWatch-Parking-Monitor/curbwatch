(() => {
  const choice = document.getElementById("choice");
  const forms = [...document.forms];
  const safety = document.getElementById("safety");
  const receipt = document.getElementById("receipt");
  const received = document.getElementById("received");
  const another = document.getElementById("another");

  function show(kind) {
    choice.querySelector('input[value="' + kind + '"]').checked = true;
    for (const form of forms) form.hidden = form.id !== kind;
    safety.hidden = kind !== "abuse";
    receipt.hidden = true;
  }

  function openPage() {
    const reporting = location.hash === "#report-abuse";
    show(reporting ? "abuse" : "inquiry");
    // Keep the contact page entry in browser history neutral on shared devices.
    if (reporting && /^https?:$/.test(location.protocol)) {
      history.replaceState(null, "", location.pathname);
    }
  }
  openPage();
  window.addEventListener("pageshow", event => {
    if (event.persisted) {
      for (const form of forms) form.reset();
      openPage();
    }
  });
  choice.addEventListener("change", event => show(event.target.value));
  another.addEventListener("click", () => {
    show(choice.querySelector(":checked").value);
    choice.querySelector(":checked").focus();
  });

  function error(form, text, field) {
    const alert = form.querySelector(".error");
    alert.textContent = text;
    alert.hidden = false;
    if (field) field.focus();
    else alert.scrollIntoView({ block: "nearest" });
  }

  for (const form of forms) {
    form.addEventListener("submit", async event => {
      event.preventDefault();
      if (choice.disabled || form.hidden) return;
      const button = form.querySelector("button");
      const label = button.textContent;
      const body = new URLSearchParams(new FormData(form));
      form.querySelector(".error").hidden = true;
      if (!body.get("message").trim()) {
        error(form, "Please describe what you need help with.", form.elements.message);
        return;
      }
      choice.disabled = true;
      for (const control of form.elements) control.disabled = true;
      button.textContent = "Sending…";
      const options = { mode: "same-origin", cache: "no-store", redirect: "error" };
      try {
        const setup = await fetch(form.action, { ...options, signal: AbortSignal.timeout(15000) });
        if (!setup.ok) throw Error();
        const { token } = await setup.json();
        if (!token) throw Error();
        const result = await fetch(form.action, {
          ...options,
          method: "POST",
          headers: { "X-CSRFToken": token },
          signal: AbortSignal.timeout(20000),
          body,
        });
        if (result.status === 403) {
          error(form, "We couldn’t verify your request. Allow cookies for this site and try again.");
          return;
        }
        if (result.status === 429) {
          const minutes = Math.ceil((Number(result.headers.get("Retry-After")) || 3600) / 60);
          error(form, "Too many requests. Please try again in " + minutes + (minutes === 1 ? " minute." : " minutes."));
          return;
        }
        const data = await result.json();
        if (data.errors) {
          const [name, messages] = Object.entries(data.errors)[0];
          const field = form.querySelector('[name="' + name + '"]');
          const prompt = field?.labels?.[0]?.firstChild.textContent.trim();
          error(form, (prompt ? prompt + " — " : "") + messages[0]);
          if (field) requestAnimationFrame(() => field.focus());
          return;
        }
        if (result.status !== 201 || !data.reference) throw Error();
        for (const draft of forms) {
          draft.reset();
          draft.querySelector(".error").hidden = true;
        }
        form.hidden = true;
        receipt.hidden = false;
        received.textContent = form.id === "abuse" ? "Report received" : "Message received";
        document.getElementById("confirmation").textContent = form.id === "abuse"
          ? "Your report is ready for staff review. No automatic email was sent."
          : "Thanks for getting in touch. Please keep this reference for any follow-up.";
        document.getElementById("reference").textContent = data.reference;
        another.textContent = form.id === "abuse" ? "Send another report" : "Send another message";
        received.focus();
      } catch {
        error(form, "We couldn’t confirm delivery. Check your connection and try again. If it’s safe, you can also email hello@curbwatch.io.");
      } finally {
        choice.disabled = false;
        for (const control of form.elements) control.disabled = false;
        button.textContent = label;
      }
    });
  }
})();
