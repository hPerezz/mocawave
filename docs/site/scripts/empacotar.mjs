// Junta o site já construído em um arquivo só, que abre com dois cliques e pode ser enviado.
//   npm run build && node scripts/empacotar.mjs   →  mocawave-docs.html
import { readFileSync, writeFileSync, readdirSync, existsSync } from 'node:fs';
import { parse } from 'node-html-parser';

const raiz = new URL('..', import.meta.url).pathname;
const ler = (caminho) => readFileSync(raiz + caminho, 'utf8');
const ascii = (texto) => texto.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase().replace(/[^a-z0-9]+/g, '-').replace(/^-|-$/g, '');
const lista = (pasta) => JSON.parse(ler(`content/docs/${pasta}meta.json`)).pages;

// A ordem do menu é a mesma dos meta.json.
const menu = lista('').flatMap((item) => {
  if (item.startsWith('---')) return [{ grupo: item.replaceAll('---', '') }];
  if (item.startsWith('...')) return lista(`${item.slice(3)}/`).map((p) => ({ pagina: `${item.slice(3)}/${p}` }));
  if (item === 'tools') return [{ pagina: 'tools' }, ...lista('tools/').map((p) => ({ pagina: `tools/${p}`, dentro: true }))];
  return [{ pagina: item }];
});
const id = (pagina) => (pagina === 'index' ? 'inicio' : ascii(pagina));
const conhecidas = new Set(menu.filter((m) => m.pagina).map((m) => m.pagina));

function destino(href, atual) {
  const [caminho, ancora] = href.split('#');
  const pagina = caminho ? caminho.replace(/^\/docs\/?/, '') || 'index' : atual;
  if (!conhecidas.has(pagina)) throw new Error(`Link sem destino em ${atual}: ${href}`);
  return `#${id(pagina)}${ancora ? `-${ascii(decodeURIComponent(ancora))}` : ''}`;
}

const secoes = menu.filter((m) => m.pagina).map((m) => {
  const arquivo = m.pagina === 'index' ? 'out/docs.html' : `out/docs/${m.pagina}.html`;
  const artigo = parse(ler(arquivo)).querySelector('article#nd-page');
  m.titulo = artigo.querySelector('h1').text;
  artigo.querySelectorAll('button, script').forEach((n) => n.remove());
  // Sai a barra do botão de copiar, que ficou vazia, e o rodapé anterior/próxima.
  const corpo = artigo.querySelector('.prose');
  corpo.querySelectorAll('[id]').forEach((n) => n.setAttribute('id', `${id(m.pagina)}-${ascii(n.id)}`));
  corpo.querySelectorAll('a[href]').forEach((a) => {
    const href = a.getAttribute('href');
    if (!href.startsWith('http')) a.setAttribute('href', destino(href, m.pagina));
  });
  const descricao = artigo.querySelector('h1').nextElementSibling.text;
  return `<section id="${id(m.pagina)}" data-pagina><h1>${m.titulo}</h1><p class="resumo">${descricao}</p>${corpo.outerHTML}</section>`;
});

const css = readdirSync(`${raiz}out/_next/static/chunks`).filter((f) => f.endsWith('.css')).map((f) => ler(`out/_next/static/chunks/${f}`)).join('\n');
const logo = `data:image/png;base64,${readFileSync(`${raiz}public/moca.png`).toString('base64')}`;
const itens = menu.map((m) => (m.grupo ? `<p>${m.grupo}</p>` : `<a href="#${id(m.pagina)}"${m.dentro ? ' class="dentro"' : ''}>${m.titulo}</a>`)).join('');

const html = `<!DOCTYPE html>
<html lang="pt-BR">
<head>
<meta charset="utf-8">
<title>Mocawave: tools, skills e produto</title>
<meta name="claude:search" content="Documentação em português do Mocawave, um app de DJ para Mac. Explica para produto como ele analisa e classifica faixas, organiza playlists, descobre músicas e remixes, monta sets e exporta. Traz as tools e skills, o estado de cada parte, riscos e perguntas abertas.">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<style>${css}</style>
<style>${ler('scripts/arquivo-unico.css')}</style>
<script>
{
  const raiz = document.documentElement, escuro = matchMedia('(prefers-color-scheme: dark)');
  const tema = () => { const t = raiz.dataset.theme || (escuro.matches ? 'dark' : 'light'); raiz.classList.toggle('dark', t === 'dark'); raiz.style.colorScheme = t; };
  tema(); escuro.addEventListener('change', tema);
  new MutationObserver(tema).observe(raiz, { attributes: true, attributeFilter: ['data-theme'] });
  raiz.classList.add('com-script');
}
</script>
</head>
<body>
<header class="topo"><button id="abrir" aria-expanded="false" aria-controls="menu">Menu</button><a href="#inicio">Mocawave</a></header>
<nav id="menu" aria-label="Páginas">
<a class="marca" href="#inicio"><img src="${logo}" alt="" width="26" height="26">Mocawave</a>
<input id="busca" type="search" placeholder="Buscar" aria-label="Buscar na documentação" autocomplete="off">
<div id="achados" aria-live="polite" hidden></div>
<div id="itens">${itens}</div>
</nav>
<main>${secoes.join('\n')}<footer id="passos"></footer></main>
<script>${ler('scripts/arquivo-unico.js')}</script>
</body>
</html>
`;
for (const sobra of ['/_next/', 'href="/', 'src="/']) if (html.replace(css, '').includes(sobra)) throw new Error(`Sobrou um caminho do site: ${sobra}`);
writeFileSync(`${raiz}mocawave-docs.html`, html);
console.log(`mocawave-docs.html, ${secoes.length} páginas, ${Math.round(html.length / 1024)} KB`);
if (!existsSync(`${raiz}out/docs.html`)) process.exit(1);
