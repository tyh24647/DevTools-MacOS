return {
  name: "css-editor",
  init(element) {
    this.element = element;
    const root = element.get(0);
    root.style.cssText += ";height:100%;overflow:auto;color-scheme:light dark;background:Canvas;color:CanvasText;box-sizing:border-box";
    element.hide();
    const key = "devtools.css-editor.v1";
    let saved = { css: "", auto: false };
    try { saved = JSON.parse(localStorage.getItem(key)) || saved; } catch {}
    let style = document.querySelector('style[data-devtools-custom-css]');
    const box = document.createElement("div");
    box.style.cssText = "padding:12px;display:grid;gap:10px";
    const title = document.createElement("h2"); title.textContent = "Page CSS";
    const editor = document.createElement("textarea");
    editor.setAttribute("aria-label", "Custom page CSS");
    editor.placeholder = "/* Your page styles */\nbody {\n  background: #fafafa;\n}";
    editor.value = typeof saved.css === "string" ? saved.css : "";
    editor.style.cssText = "width:100%;min-height:220px;box-sizing:border-box;font:14px monospace;padding:10px;resize:vertical;color:inherit;background:transparent;border:1px solid currentColor;border-radius:8px";
    editor.spellcheck = false;
    const status = document.createElement("p"); status.setAttribute("role", "status");
    const controls = document.createElement("div"); controls.style.cssText = "display:flex;flex-wrap:wrap;gap:8px";
    const apply = () => {
      if (!style?.isConnected) { style = document.createElement("style"); style.dataset.devtoolsCustomCss = ""; document.documentElement.append(style); }
      style.textContent = editor.value;
      status.textContent = "CSS applied to this page.";
    };
    function button(label, action) { const b = document.createElement("button"); b.type = "button"; b.textContent = label; b.style.minHeight = "44px"; b.onclick = action; controls.append(b); }
    const auto = document.createElement("input"); auto.type = "checkbox"; auto.checked = !!saved.auto;
    const label = document.createElement("label"); label.style.cssText = "display:flex;align-items:center;gap:8px;min-height:44px"; label.append(auto, "Apply saved CSS when visiting this site");
    button("Apply", apply);
    button("Save for this site", () => {
      try { if (editor.value.length > 65536) throw new Error("CSS must be 64 KB or smaller."); localStorage.setItem(key, JSON.stringify({css:editor.value, auto:auto.checked})); status.textContent = "Saved for " + location.origin + "."; }
      catch (error) { status.textContent = "Could not save CSS: " + error.message; }
    });
    button("Reset page", () => { style?.remove(); style = null; status.textContent = "Custom CSS removed from this page."; });
    button("Delete saved CSS", () => { try { localStorage.removeItem(key); auto.checked = false; style?.remove(); style=null; status.textContent="Saved CSS deleted."; } catch (error) { status.textContent=error.message; } });
    const help = document.createElement("p"); help.textContent = "CSS is saved per site in page-visible browser storage. Apply previews your draft; Save remembers it. Reset removes only your custom stylesheet.";
    box.append(title, editor, controls, label, status, help);
    const generation = document.createElement("div");
    const generate = document.createElement("a");
    generate.textContent = "✦ Describe a custom style...";
    generate.href = "https://tylero056.com/devtools/generate/?service=style&platform=ios";
    generate.target = "_blank"; generate.rel = "noopener noreferrer";
    const explanation = document.createElement("p");
    explanation.append("Describe colors, spacing, or typography to generate a CSS draft. ");
    const more = document.createElement("button"); more.type = "button";
    more.textContent = "How AI generation works"; more.style.cssText = "min-height:44px;text-decoration:underline";
    const dialog = document.createElement("dialog");
    const heading = document.createElement("h1"); heading.id = "css-generation-" + Math.random().toString(36).slice(2); heading.textContent = "How style generation works";
    dialog.setAttribute("aria-labelledby", heading.id);
    dialog.style.cssText = "max-width:36rem;max-height:80vh;padding:20px;border-radius:12px;color:CanvasText;background:Canvas;overscroll-behavior:contain";
    const details = document.createElement("p"); details.textContent = "Your description and chosen website go to the hosted model. It creates CSS and reviews compatibility in a second pass. Review and import the draft into DevTools, then use plugin test mode. A syntax check and sample preview do not prove it works on your real website.";
    const faq = document.createElement("a"); faq.textContent = "Details and troubleshooting FAQ"; faq.href = "https://tylero056.com/devtools/generate/help/#style"; faq.target = "_blank"; faq.rel = "noopener noreferrer";
    const closeForm = document.createElement("form"); closeForm.method = "dialog";
    const close = document.createElement("button"); close.textContent = "Done"; close.autofocus = true; close.style.minHeight = "44px"; closeForm.append(close);
    dialog.append(heading, details, faq, closeForm); document.body.append(dialog);
    const modalStyle = document.createElement("style"); modalStyle.textContent = "dialog[data-devtools-generation]::backdrop{background:#0008;overflow:hidden;overscroll-behavior:contain}"; document.head.append(modalStyle); dialog.dataset.devtoolsGeneration = "";
    more.onclick = () => dialog.showModal(); explanation.append(more);
    generation.append(generate, explanation); box.append(generation);
    this.generationDialog = dialog; this.generationModalStyle = modalStyle;
    root.append(box);
    if (saved.auto && editor.value) apply();
    this.style = () => style;
  },
  show() { this.element.show(); },
  hide() { this.element.hide(); },
  destroy() { this.generationDialog?.remove(); this.generationModalStyle?.remove(); this.style?.()?.remove(); this.element.empty(); }
};
