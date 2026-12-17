for (const button of document.querySelectorAll("[data-dialog]")) {
  button.onclick = () => document.getElementById(button.dataset.dialog).showModal();
}
