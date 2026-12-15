"use strict";

{
    const navigation = document.querySelector(".cw-navigation");
    if (navigation) {
        const compact = window.matchMedia("(max-width: 960px)");
        const fitMenu = () => { navigation.open = !compact.matches; };
        fitMenu();
        compact.addEventListener("change", fitMenu);

        const search = navigation.querySelector("input");
        const groups = navigation.querySelectorAll("section");
        const analytics = navigation.querySelector(".cw-event-link");
        if (analytics && document.getElementById("event-analytics")) {
            const overview = navigation.querySelector(".cw-overview");
            const markSection = () => {
                const onReport = location.hash === "#event-analytics";
                (onReport ? overview : analytics).removeAttribute("aria-current");
                (onReport ? analytics : overview).setAttribute("aria-current", onReport ? "location" : "page");
            };
            markSection();
            window.addEventListener("hashchange", markSection);
        }
        search?.addEventListener("input", () => {
            const query = search.value.trim().toLowerCase();
            let found = analytics?.textContent.toLowerCase().includes(query);
            if (analytics) analytics.hidden = !found;
            for (const group of groups) {
                const matchesGroup = group.querySelector("h2").textContent.toLowerCase().includes(query);
                for (const row of group.querySelectorAll(".cw-model")) {
                    row.hidden = !matchesGroup && !row.textContent.toLowerCase().includes(query);
                }
                group.hidden = !group.querySelector(".cw-model:not([hidden])");
                found ||= !group.hidden;
            }
            navigation.querySelector("[role=status]").hidden = found;
        });
    }

    const account = document.querySelector(".cw-account");
    if (account) {
        document.addEventListener("click", event => {
            if (!account.contains(event.target)) account.open = false;
        });
        document.addEventListener("keydown", event => {
            if (event.key === "Escape" && account.open) {
                account.open = false;
                account.querySelector("summary").focus();
            }
        });
    }
}
