{
  const paginas = [...document.querySelectorAll('[data-pagina]')], menu = document.getElementById('menu'), abrir = document.getElementById('abrir');
  const busca = document.getElementById('busca'), achados = document.getElementById('achados'), itens = document.getElementById('itens'), passos = document.getElementById('passos');
  const titulo = (p) => p.querySelector('h1').textContent;
  const mostrarMenu = (sim) => { menu.classList.toggle('aberto', sim); abrir.setAttribute('aria-expanded', String(sim)); };

  const passo = (pagina, rotulo) => {
    if (!pagina) return document.createElement('i');
    const a = document.createElement('a'), pequeno = document.createElement('span');
    a.href = '#' + pagina.id; pequeno.textContent = rotulo; a.append(pequeno, titulo(pagina));
    return a;
  };

  const ir = () => {
    const alvo = document.getElementById(location.hash.slice(1)), pagina = alvo?.closest('[data-pagina]') || paginas[0], n = paginas.indexOf(pagina);
    paginas.forEach((p) => p.classList.toggle('aberta', p === pagina));
    itens.querySelectorAll('a').forEach((a) => {
      const aqui = a.getAttribute('href') === '#' + pagina.id;
      if (aqui) { a.setAttribute('aria-current', 'page'); a.scrollIntoView({ block: 'nearest' }); } else a.removeAttribute('aria-current');
    });
    passos.replaceChildren(passo(paginas[n - 1], 'Anterior'), passo(paginas[n + 1], 'Próxima'));
    mostrarMenu(false);
    if (alvo && alvo !== pagina) alvo.scrollIntoView(); else scrollTo(0, 0);
  };

  // Um pedaço por título: a busca leva ao trecho, não só à página.
  const simples = (t) => t.normalize('NFD').replace(/[\u0300-\u036f]/g, '').toLowerCase();
  const pedacos = [];
  for (const pagina of paginas) {
    let atual = { id: pagina.id, onde: '', nome: titulo(pagina), texto: pagina.querySelector('.resumo').textContent };
    pedacos.push(atual);
    for (const no of pagina.querySelector('.prose').children) {
      if (/^H[2-4]$/.test(no.tagName)) pedacos.push(atual = { id: no.id, onde: titulo(pagina), nome: no.textContent, texto: '' });
      else atual.texto += ' ' + no.textContent;
    }
  }
  for (const p of pedacos) { p.n = simples(p.nome); p.t = simples(p.onde + ' ' + p.nome + ' ' + p.texto); }

  busca.addEventListener('input', () => {
    const palavras = simples(busca.value).split(/\s+/).filter(Boolean);
    achados.hidden = !palavras.length; itens.hidden = !!palavras.length;
    const nota = (p) => palavras.reduce((s, w) => s + (p.n.includes(w) ? 5 : 1), p.onde ? 0 : 1);
    const certos = pedacos.filter((p) => palavras.every((w) => p.t.includes(w))).sort((a, b) => nota(b) - nota(a)).slice(0, 14);
    achados.replaceChildren(...certos.map((p) => {
      const a = document.createElement('a'), nome = document.createElement('b');
      a.href = '#' + p.id; nome.textContent = p.nome; a.append(nome, p.onde || 'Página');
      return a;
    }));
    if (!certos.length) { const p = document.createElement('p'); p.textContent = 'Nada encontrado.'; achados.append(p); }
  });
  busca.addEventListener('keydown', (e) => {
    if (e.key === 'Enter') achados.querySelector('a')?.click();
    if (e.key === 'Escape') { busca.value = ''; busca.dispatchEvent(new Event('input')); }
  });
  achados.addEventListener('click', (e) => { if (e.target.closest('a')) mostrarMenu(false); });
  abrir.addEventListener('click', () => mostrarMenu(!menu.classList.contains('aberto')));
  addEventListener('hashchange', ir);
  ir();
}
