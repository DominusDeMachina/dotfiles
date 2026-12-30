const article = document.querySelector("main");
const viewport = document.getElementById("viewport");

// Шаг учитывает пробел между колонками, чтобы соседняя страница не попадала в кадр.
function pageStep() {
  return viewport.getBoundingClientRect().width + parseFloat(getComputedStyle(article).columnGap);
}

async function layout(markdown) {
  const md = markdownit({
    html: false, linkify: true,
    highlight(code, language) {
      if (!language || !hljs.getLanguage(language) || code.length > 50000) return "";
      try { return hljs.highlight(code, {language, ignoreIllegals: true}).value; }
      catch { return ""; }
    }
  });
  // Не загружаем ресурсы по ссылкам из чужих документов.
  md.renderer.rules.image = (tokens, i) =>
    '<span class="alt">▧ ' + md.utils.escapeHtml(tokens[i].content || "Image") + '</span>';
  article.innerHTML = md.render(markdown);
  for (const item of article.querySelectorAll("li")) {
    const node = (item.querySelector(":scope > p:first-child") || item).firstChild;
    if (node?.nodeType !== Node.TEXT_NODE || !/^\[[ xX]\]\s/.test(node.data)) continue;
    item.className = "task" + (node.data[1] === " " ? "" : " done");
    node.deleteData(0, 4);
  }
  const diagrams = article.querySelectorAll('pre > code[class~="language-mermaid" i]');
  if (diagrams.length && window.mermaid) {
    mermaid.initialize({
      startOnLoad: false, securityLevel: "strict", theme: "dark",
      fontFamily: "Helvetica Neue, sans-serif", suppressErrorRendering: true,
      themeVariables: {background: "#181825", lineColor: "#a6adc8",
        primaryColor: "#313244", primaryTextColor: "#cdd6f4", primaryBorderColor: "#89b4fa",
        secondaryColor: "#45475a", tertiaryColor: "#313244"}
    });
  }
  for (const [i, block] of diagrams.entries()) {
    const pre = block.parentElement;
    try {
      const result = await mermaid.render("chart" + i, block.textContent);
      const figure = document.createElement("figure");
      figure.innerHTML = result.svg;
      const svg = figure.querySelector("svg");
      const box = svg.viewBox.baseVal;
      if (!box.width || !box.height) throw new Error("Missing SVG size");
      const factor = Math.min(1.2, (viewport.clientWidth - 24) / box.width,
        (viewport.clientHeight - 32) / box.height);
      svg.style.width = box.width*factor + "px";
      svg.style.height = box.height*factor + "px";
      svg.style.maxWidth = "none";
      pre.replaceWith(figure);
    } catch (e) {
      pre.className = "failed";
      pre.dataset.error = "Mermaid · " + (e.shortMessage || e.message || "Invalid diagram").split("\n")[0].slice(0, 120);
    }
  }
  await document.fonts.ready;
  // По возможности держим заголовок и диаграмму, таблицу или код вместе.
  for (const body of article.querySelectorAll("main > :is(figure,table,pre)")) {
    const title = body.previousElementSibling;
    if (!title?.matches("h1,h2,h3,h4,h5,h6")) continue;
    if (body.getBoundingClientRect().bottom - title.getBoundingClientRect().top + 8 > viewport.clientHeight) continue;
    const group = document.createElement("section");
    title.before(group);
    group.append(title, body);
  }
  article.classList.add("paged");
  return Math.max(1, Math.round((article.scrollWidth + parseFloat(getComputedStyle(article).columnGap)) / pageStep()));
}

function showPage(index, count) {
  article.style.transform = "translateX(" + (-index * pageStep()) + "px)";
  const footer = document.querySelector("footer");
  footer.textContent = count > 1 ? (index + 1) + "  /  " + count : "";
  footer.style.setProperty("--progress", (index + 1) / count * 100 + "%");
}
