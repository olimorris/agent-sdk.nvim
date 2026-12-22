// Mintlify runs this file on every page, to count visits with Umami
(() => {
  const script = document.createElement("script");
  script.defer = true;
  script.src = "https://stats.olimorris.dev/script.js";
  script.setAttribute("data-website-id", "b3e67a35-d86c-4d39-9cea-a86f8a6bc4f1");
  // Leaves out local previews from `make docs`
  script.setAttribute("data-domains", "agentsdk.olimorris.dev");
  document.head.appendChild(script);
})();
