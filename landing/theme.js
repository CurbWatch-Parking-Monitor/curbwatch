// Set the scheme before the stylesheet loads to avoid a flash on return visits.
(() => {
  const key = "curbwatch.theme";
  const system = window.matchMedia("(prefers-color-scheme: dark)");
  let preference;
  try {
    const saved = localStorage.getItem(key);
    if (saved === "dark" || saved === "light") preference = saved;
  } catch {
    // Local files and private browsers may disallow storage.
  }

  const systemTheme = () => system.matches ? "dark" : "light";
  function apply() {
    const theme = preference ?? systemTheme();
    document.documentElement.style.colorScheme = theme;
    const button = document.getElementById("theme");
    if (button) {
      button.setAttribute("aria-pressed", String(theme === "dark"));
      button.title = theme === "dark" ? "Switch to light mode" : "Switch to dark mode";
    }
  }

  apply();
  system.addEventListener("change", apply);
  document.addEventListener("DOMContentLoaded", () => {
    apply();
    document.getElementById("theme").addEventListener("click", () => {
      const next = document.documentElement.style.colorScheme === "dark" ? "light" : "dark";
      // Switching back to the device's current appearance resumes automatic updates.
      preference = next === systemTheme() ? undefined : next;
      apply();
      try {
        if (preference) localStorage.setItem(key, preference);
        else localStorage.removeItem(key);
      } catch {
        // The selection still works for the current visit.
      }
    });
  });
})();
