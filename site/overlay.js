// The terminal of "Your own tool on top": the transcript that the workflow pages copies from
// docs/assets/overlay.txt. The rows of the core are left out, as in the README; no other line changes.
(function () {
  var pre = document.getElementById("overlay-term");
  if (!pre || !window.fetch) return;
  fetch("overlay.txt").then(function (r) { return r.ok ? r.text() : Promise.reject(); }).then(function (text) {
    var skip = false, out = [];
    text.replace(/\n+$/, "").split("\n").forEach(function (line) {
      if (line === "  Core") skip = true;
      if (line.indexOf("  From overlays") === 0) skip = false;
      if (!skip) out.push(line);
    });
    pre.textContent = out.join("\n");
  }).catch(function () {});
})();
