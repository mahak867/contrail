// Runs before the first paint so a saved light or dark choice never flashes the other one.
(function () {
  try {
    var t = localStorage.getItem("contrail.theme");
    if (t === "light" || t === "dark") document.documentElement.dataset.theme = t;
  } catch (e) {}
})();
