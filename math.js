// Math rendering for question text (KaTeX). Only text wrapped in \( … \) is drawn as math; everything else is untouched.
// Pages load KaTeX (katex.min.js + auto-render) before this file. If KaTeX can't load, math falls back to readable plain text.
(function () {
  const DELIMS = [{ left: "\\(", right: "\\)", display: false }];
  const SKIP = "script,style,textarea,input,select,option,code,pre,.katex,.nomath,[contenteditable]";
  // Plain-text fallback: \sqrt{\frac{a}{b}} → √(a/b), \hat{p}_{c} → p̂_c, etc.
  function plain(tex) {
    let s = tex, prev;
    const rep = [[/\\text\{([^{}]*)\}/g, "$1"], [/\\hat\{p\}/g, "p̂"], [/\\bar\{x\}/g, "x̄"], [/\\left|\\right/g, ""],
                 [/\\frac\{([^{}]*)\}\{([^{}]*)\}/g, "($1)/($2)"], [/\\sqrt\{([^{}]*)\}/g, "√($1)"],
                 [/_\{([^{}]*)\}/g, "_$1"], [/\^\{?2\}?/g, "²"], [/\\times/g, "×"], [/\\cdot/g, "·"], [/\\pm/g, "±"],
                 [/\\mu/g, "μ"], [/\\sigma/g, "σ"], [/\\chi/g, "χ"], [/\\,|\\;|\\!/g, " "], [/\\approx/g, "≈"]];
    do { prev = s; rep.forEach(([a, b]) => { s = s.replace(a, b); }); } while (s !== prev);
    return s.replace(/[{}]/g, "");
  }
  function fallback(root) {
    const w = document.createTreeWalker(root, NodeFilter.SHOW_TEXT);
    const hits = [];
    for (let n; (n = w.nextNode());) if (n.data.includes("\\(") && !(n.parentElement && n.parentElement.closest(SKIP))) hits.push(n);
    hits.forEach(n => { n.data = n.data.replace(/\\\(([\s\S]*?)\\\)/g, (m, t) => plain(t)); });
  }
  function render(root) {
    if (!root || !root.querySelectorAll || !(root.textContent || "").includes("\\(")) return;
    if (!window.renderMathInElement && document.readyState !== "complete") return;   // KaTeX still loading: the load event draws it
    if (window.renderMathInElement) {
      try {
        renderMathInElement(root, { delimiters: DELIMS, throwOnError: false, strict: "ignore",
          ignoredTags: ["script", "noscript", "style", "textarea", "pre", "code", "option", "input", "select"], ignoredClasses: ["nomath"] });
      } catch (e) { fallback(root); }
    } else fallback(root);
  }
  window.apsMath = render;
  // Draw math whenever the page adds content (question cards, answers, hints, modals).
  let queued = false;
  const run = () => { queued = false; render(document.body); };
  const start = () => {
    render(document.body);
    new MutationObserver(muts => {
      if (queued) return;
      if (muts.some(m => [...m.addedNodes].some(n => (n.nodeType === 1 || n.nodeType === 3) && (n.textContent || "").includes("\\(")))) {
        queued = true; requestAnimationFrame(run);
      }
    }).observe(document.body, { childList: true, subtree: true, characterData: true });
  };
  if (document.body) start(); else document.addEventListener("DOMContentLoaded", start);
  window.addEventListener("load", () => render(document.body));
})();
