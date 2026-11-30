/* Aplicação única da plataforma (Cloudflare Workers). Rotas:
   /                 → página inicial
   /admin            → painel do dono da plataforma
   /<slug>           → login e painéis do restaurante (admin, caixa, cozinha)
   /<slug>/<código>  → cardápio da mesa (pedido para a cozinha)
   /<slug>/menu      → cardápio público (sem mesa) */
(function () {
  'use strict';
  const CFG = window.GC_CONFIG || {};
  const BRAND = Object.assign({ name: 'Menu Azul' }, CFG.brand), customLogo = !!BRAND.logo;
  BRAND.logo = BRAND.logo || '/brand/menuazul.png'; BRAND.logoLight = BRAND.logoLight || '/brand/menuazul-claro.png'; BRAND.symbol = BRAND.symbol || '/brand/simbolo-claro.png';
  const root = document.getElementById('root');
  const rpc = makeApi(CFG.supabaseUrl, CFG.supabaseKey);
  const cssPortal = document.getElementById('css-portal'), cssScreen = document.getElementById('css-screen');

  /* ---------- utilidades ---------- */
  function h(tag, attrs, ...kids) {
    const el = document.createElement(tag);
    for (const [k, v] of Object.entries(attrs || {})) {
      if (v == null || v === false) continue;
      if (k === 'class') el.className = v;
      else if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
      else if (k in el) el[k] = v;
      else el.setAttribute(k, v === true ? '' : v);
    }
    kids.flat(Infinity).forEach(c => { if (c != null && c !== false) el.append(c.nodeType ? c : document.createTextNode(c)); });
    return el;
  }
  let toastT;
  function toast(msg) {
    let t = document.getElementById('toast');
    if (!t) { t = h('div', { id: 'toast' }); document.body.append(t); }
    t.textContent = msg; t.classList.add('on'); clearTimeout(toastT); toastT = setTimeout(() => t.classList.remove('on'), 3500);
  }
  const lsGet = k => { try { return JSON.parse(localStorage.getItem(k) || 'null'); } catch (e) { return null; } };
  const lsSet = (k, v) => { try { v == null ? localStorage.removeItem(k) : localStorage.setItem(k, JSON.stringify(v)); } catch (e) { /* sem storage */ } };
  const fmtDate = x => x ? new Date(x).toLocaleString('pt-BR', { dateStyle: 'short', timeStyle: 'short' }) : '—';
  const slugify = s => String(s || '').toLowerCase().normalize('NFD').replace(/[̀-ͯ]/g, '').replace(/[^a-z0-9]+/g, '-').replace(/^-+|-+$/g, '').slice(0, 40);
  function lum(hex) { const n = parseInt(hex.slice(1), 16), f = c => { c /= 255; return c <= .03928 ? c / 12.92 : Math.pow((c + .055) / 1.055, 2.4); }; return .2126 * f(n >> 16) + .7152 * f((n >> 8) & 255) + .0722 * f(n & 255); }
  function setColor(cor) {
    if (!/^#[0-9a-f]{6}$/i.test(cor || '')) return;
    const s = document.documentElement.style; s.setProperty('--primary', cor); s.setProperty('--on-primary', lum(cor) > .4 ? '#111' : '#fff');
  }
  function useCss(screen) { cssPortal.disabled = !!screen; cssScreen.textContent = screen || ''; }
  const APP_VERSION = '__APP_VERSION__'; // vem do package.json no build
  const STAFF_URL = '__STAFF_URL__'; let staffP = null; // cozinha, caixa e garçom ficam num arquivo à parte (só a equipe baixa)
  const loadStaff = () => window.GCStaff ? Promise.resolve(window.GCStaff) : staffP || (staffP = new Promise((ok, no) => {
    const sc = document.createElement('script'); sc.src = STAFF_URL; sc.onload = () => ok(window.GCStaff);
    sc.onerror = () => { staffP = null; sc.remove(); no(new Error('Não foi possível carregar esta tela. Verifique a conexão e tente de novo.')); }; document.head.append(sc);
  }));
  const verEl = () => h('span', { class: 'ver', title: 'Versão da plataforma' }, 'v' + APP_VERSION);
  const brandEl = () => h('div', { class: 'brand plat' }, h('img', { src: BRAND.logo, alt: BRAND.name }), customLogo && BRAND.name);
  const topBrand = () => h('a', { class: 'tbrand', href: '/', title: BRAND.name }, h('img', { src: BRAND.logoLight, alt: BRAND.name }));
  const creditEl = () => h('a', { class: 'credit', href: 'https://igorcabral.dev.br', target: '_blank', rel: 'noopener', title: 'igor cabral. design & web' }, h('span', {}, 'Desenvolvido por'), h('img', { src: '/brand/igorcabral-claro.png', alt: 'igor cabral. design & web' }));
  const footEl = () => h('footer', { class: 'foot' }, h('span', { class: 'fb' }, h('img', { src: BRAND.symbol, alt: '' }), BRAND.name + ' · cardápio digital e pedidos por mesa'),
    h('span', { class: 'fl' }, h('a', { href: '/termos', target: '_blank', rel: 'noopener' }, 'Termos de Uso'), ' · ', h('a', { href: '/privacidade', target: '_blank', rel: 'noopener' }, 'Política de Privacidade')), creditEl());
  const authWrap = (card, powered) => h('div', { class: 'center' }, h('div', { class: 'stack' }, card, powered && h('div', { class: 'powered' }, 'Plataforma ', h('img', { src: BRAND.logoLight, alt: BRAND.name }))), creditEl());
  function msgPage(title, text) {
    useCss(null); document.title = title + ' — ' + BRAND.name;
    root.replaceChildren(authWrap(h('div', { class: 'card' }, brandEl(), h('h1', {}, title), text && h('p', {}, text))));
  }
  function modal(title, build) {
    const dlg = h('dialog', {});
    const close = () => { dlg.close(); dlg.remove(); };
    dlg.append(h('div', {}, h('div', { class: 'row sb' }, h('h2', {}, title), h('button', { class: 'btn sec sm', onclick: close }, '✕')), build(close)));
    document.body.append(dlg); dlg.showModal(); dlg.addEventListener('cancel', () => dlg.remove());
    return close;
  }
  const field = (label, input) => h('label', { class: 'f' }, label, input);
  const qrSvg = url => { const q = qrcode(0, 'M'); q.addData(url); q.make(); return q.createSvgTag({ cellSize: 4, margin: 0, scalable: true }); };
  async function copy(text) { try { await navigator.clipboard.writeText(text); toast('Copiado!'); } catch (e) { prompt('Copie o endereço:', text); } }

  /* ---------- roteador ---------- */
  function route() {
    const seg = location.pathname.split('/').filter(Boolean).map(decodeURIComponent);
    if (!/^https?:\/\//.test(CFG.supabaseUrl || '') || /SEU-PROJETO/.test(CFG.supabaseUrl)) return msgPage('Configuração pendente', 'Preencha supabaseUrl e supabaseKey em config.js.');
    if (!seg.length) return home();
    if (seg[0].toLowerCase() === 'admin' && seg.length === 1) return plataforma();
    if (seg.length === 1) return restaurante(seg[0].toLowerCase());
    if (seg.length === 2) return menuPage(seg[0].toLowerCase(), seg[1].toLowerCase() === 'menu' ? null : seg[1].toLowerCase());
    msgPage('Página não encontrada');
  }

  /* ---------- página inicial da plataforma ---------- */
  function home() {
    useCss(null); document.title = BRAND.name + ' — cardápio digital, delivery, cozinha e caixa em um só lugar';
    // a página inicial pode ser encontrada no Google (as demais rotas seguem com noindex)
    const meta = (n, c) => { let m = document.head.querySelector('meta[name="' + n + '"]'); if (!m) { m = h('meta', { name: n }); document.head.append(m); } m.setAttribute('content', c); };
    meta('robots', 'index,follow');
    meta('description', 'Cardápio digital por QR Code, pedidos por mesa, delivery e retirada, tela da cozinha (KDS), caixa, garçom com alertas e pratos em 3D/AR. Sem instalar nada.');
    const inp = h('input', { id: 'go-slug', placeholder: 'seu-restaurante', autocapitalize: 'none', autocomplete: 'off', spellcheck: false, 'aria-label': 'Endereço do seu restaurante' });
    const feat = (ico, t, d) => h('div', { class: 'fcard' }, h('div', { class: 'fico' }, ico), h('h3', {}, t), h('p', {}, d));
    const step = (n, t, d) => h('div', { class: 'step' }, h('b', {}, n), h('div', {}, h('h3', {}, t), h('p', {}, d)));
    const wa = String(BRAND.whatsapp || '').replace(/\D/g, '');
    const cta = wa
      ? h('a', { class: 'btn big', href: 'https://wa.me/' + wa + '?text=' + encodeURIComponent('Olá! Quero conhecer o ' + BRAND.name + ' para o meu restaurante.'), target: '_blank', rel: 'noopener' }, 'Quero para o meu restaurante')
      : h('a', { class: 'btn big', href: 'https://igorcabral.dev.br', target: '_blank', rel: 'noopener' }, 'Quero para o meu restaurante');
    root.replaceChildren(
      h('div', { class: 'center hero' }, h('div', { class: 'stack wide' },
        h('img', { class: 'herologo', src: BRAND.logoLight, alt: BRAND.name }),
        h('span', { class: 'novo' }, '🆕 Novo: delivery e retirada direto na cozinha'),
        h('h1', {}, 'Cardápio digital, delivery, cozinha e caixa em um só lugar'),
        h('p', {}, 'O cliente pede pelo celular (na mesa, para entrega ou retirada), a cozinha recebe e imprime, o garçom é avisado e o caixa fecha a conta.'),
        h('form', { class: 'gofrm', onsubmit: e => { e.preventDefault(); const s = slugify(inp.value); if (s) location.href = '/' + s; } },
          h('span', { class: 'pre' }, location.host + '/'), inp, h('button', { class: 'btn', type: 'submit' }, 'Entrar')),
        h('small', {}, 'Já é cliente? Digite o endereço do seu restaurante para acessar o painel da equipe.')), creditEl()),
      h('section', { class: 'feat' },
        feat('📱', 'Cardápio por QR Code', 'Cada mesa tem o seu QR. O cliente abre no celular e pede, sem baixar nada.'),
        feat('🛵', 'Delivery e retirada', 'O pedido de entrega ou retirada cai direto na cozinha e no caixa, e o cliente acompanha o andamento.'),
        feat('👨‍🍳', 'Cozinha e bar (KDS)', 'Pedidos por setor, com tempo de preparo, alerta sonoro e impressão do cupom em bobina de 58 ou 80 mm.'),
        feat('🛎', 'Garçom avisado na hora', 'Chamado da mesa e pedido pronto viram alarme no celular do garçom, que insiste até ele confirmar.'),
        feat('💳', 'Caixa e contas', 'Divida a conta, registre pagamentos, imprima a conta e acompanhe o resumo do dia.'),
        feat('🧊', 'Pratos em 3D e realidade aumentada', 'O cliente gira o prato e vê na própria mesa. Você acompanha quais pratos foram mais vistos.')),
      h('section', { class: 'how' },
        h('h2', {}, 'Como começar'),
        h('div', { class: 'steps' },
          step('1', 'Monte o cardápio', 'Edite itens, preços e fotos no editor e publique com um clique.'),
          step('2', 'Imprima os QR Codes', 'Um por mesa. Para delivery basta divulgar o link do seu cardápio.'),
          step('3', 'Receba os pedidos', 'Cozinha, garçom e caixa trabalham no navegador, no celular, tablet ou computador.')),
        cta),
      footEl());
  }

  /* ---------- cardápio (mesa ou público) ---------- */
  async function menuPage(slug, codigo) {
    useCss(null); document.title = BRAND.name; const t0 = Date.now();
    // abertura: logo + "Uma experiência Menu Azul" + assinatura do desenvolvedor por 2 s (o cardápio carrega por baixo)
    root.replaceChildren(h('div', { class: 'center splash' }, h('div', { class: 'stack wide' }, h('span', { class: 'sp-kick' }, 'Uma experiência'), h('img', { class: 'herologo', src: BRAND.logoLight, alt: BRAND.name }),
      h('div', { class: 'sp-dev' }, h('span', {}, 'Desenvolvido por'), h('img', { src: '/brand/igorcabral-claro.png', alt: 'igor cabral. design & web' })), h('div', { class: 'sp-bar' }))));
    let r; const popP = rpc('publico_populares', { p_slug: slug }).catch(() => null); // mais pedidos (cache de 1 h no servidor)
    try { r = await rpc('publico_cardapio', { p_slug: slug }); } catch (e) {
      if (/restaurante_inexistente/.test(e.message)) return msgPage('Restaurante não encontrado', 'Confira o endereço ou o QR Code.');
      if (/restaurante_bloqueado/.test(e.message)) return msgPage('Cardápio indisponível', 'Este serviço está temporariamente indisponível.');
      if (/cardapio_nao_publicado/.test(e.message)) return msgPage('Cardápio em breve');
      return msgPage('Sem conexão', 'Não foi possível carregar. Tente de novo.');
    }
    const model = r.modelo, esg = new Set(r.esgotados || []);
    (model.categories || []).forEach(c => (c.items || []).forEach(i => { if (esg.has(i.id)) i.soldOut = true; }));
    if (codigo) { model.options = Object.assign({}, model.options, { cartEnabled: true }); }
    const resto = 2000 - (Date.now() - t0); if (resto > 0) await new Promise(ok => setTimeout(ok, resto));
    const populares = await popP;
    const html = MenuGen.buildSite(model, codigo ? { populares, rastreio: { url: CFG.supabaseUrl, key: CFG.supabaseKey, slug: r.slug }, mesa: { url: CFG.supabaseUrl, key: CFG.supabaseKey, slug: r.slug, codigo } } : { populares, rastreio: { url: CFG.supabaseUrl, key: CFG.supabaseKey, slug: r.slug }, entrega: { url: CFG.supabaseUrl, key: CFG.supabaseKey, slug: r.slug } });
    document.open(); document.write(html); document.close();
  }

  /* ---------- restaurante: login + painéis ---------- */
  async function restaurante(slug) {
    let info;
    try { info = await rpc('publico_restaurante', { p_slug: slug }); } catch (e) {
      return e.status ? msgPage('Restaurante não encontrado', 'Confira o endereço.') : msgPage('Sem conexão', 'Tente de novo em instantes.');
    }
    setColor(info.cor);
    if (!info.ativo) return msgPage('Acesso indisponível', info.nome + ' está temporariamente indisponível. Fale com o suporte.');
    const KEY = 'gc-sess:' + info.slug;
    const sess = lsGet(KEY);
    if (sess && new Date(sess.expira_em) > new Date()) return entrar(info, sess, KEY);
    loginView(info, KEY, '');
  }

  function loginView(info, KEY, msg) {
    useCss(null); document.title = 'Entrar — ' + info.nome;
    const user = h('input', { id: 'login', autocomplete: 'username', autocapitalize: 'none', required: true });
    const pass = h('input', { id: 'senha', type: 'password', autocomplete: 'current-password', required: true });
    const err = h('div', { class: 'err' }, msg || ''), go = h('button', { class: 'btn', type: 'submit' }, 'Entrar');
    const form = h('form', { class: 'card', onsubmit: async e => {
      e.preventDefault(); go.disabled = true; err.textContent = '';
      try {
        const r = await rpc('staff_login', { p_slug: info.slug, p_login: user.value, p_senha: pass.value });
        if (!r.ok) { err.textContent = r.erro; go.disabled = false; pass.value = ''; return; }
        const s = { token: r.token, papel: r.papel, usuario: r.usuario, expira_em: r.expira_em };
        lsSet(KEY, s); entrar(info, s, KEY);
      } catch (x) { err.textContent = x.status ? x.message : 'Sem conexão'; go.disabled = false; }
    } },
      h('div', { class: 'brand' }, info.logo && h('img', { src: info.logo, alt: '' }), info.nome),
      h('p', {}, 'Acesso da equipe'), field('Usuário', user), field('Senha', pass), err, go);
    root.replaceChildren(authWrap(form, true)); user.focus();
  }

  let current = null; // tela ativa {stop}
  let guardaEditor = () => {}; // pergunta antes de sair do editor com alterações não publicadas (definido em pEditor)
  const unmount = () => { const r = current && current.stop && current.stop(); current = null; document.querySelectorAll('.backpill').forEach(e => e.remove()); return r; }; // stop() pode devolver uma Promise (o editor grava antes de sair)

  function entrar(info, sess, KEY) {
    const sair = async (msg) => { await unmount(); try { await rpc('staff_logout', { p_token: sess.token }); } catch (e) { /* ok */ } lsSet(KEY, null); loginView(info, KEY, msg || ''); };
    const expirou = async () => { await unmount(); lsSet(KEY, null); loginView(info, KEY, 'Sessão expirada ou acesso removido. Entre de novo.'); };
    const call = (n, a) => rpc(n, Object.assign({ p_token: sess.token }, a || {})).catch(e => { if (/sessao_invalida|restaurante_bloqueado/.test(e.message)) expirou(); throw e; });
    const kcfg = { api: rpc, token: sess.token, nome: info.nome, expired: expirou, logout: () => sair() };
    const admin = sess.papel === 'admin';
    let cobr = null; // situação da mensalidade (aviso/limite por atraso), só para o administrador do restaurante
    const PREMIUM = ['garcom', 'setores', 'relatorios', 'ia'];
    const telas = () => (admin ? ['mesas', 'caixa', 'cozinha', 'garcom', 'setores', 'equipe', 'esgotados', 'relatorios', 'ia', 'editor', 'config'] : [sess.papel]).filter(x => !(cobr && cobr.situacao === 'limitado' && PREMIUM.includes(x)));

    let seq = 0;
    async function show() {
      const my = ++seq;
      await unmount();
      if (my !== seq) return; // outra navegação chegou enquanto o editor gravava
      let t = location.hash.replace('#/', '');
      if (!telas().includes(t)) t = admin ? 'mesas' : sess.papel;
      document.title = info.nome;
      if (t === 'caixa' || t === 'cozinha' || t === 'garcom') {
        let G = window.GCStaff;
        if (!G) { root.replaceChildren(h('div', { class: 'center' }, h('div', { class: 'spin' }))); try { G = await loadStaff(); } catch (e) { toast(e.message); return; } if (my !== seq) return; }
        useCss(t === 'caixa' ? G.CAIXA_CSS : t === 'garcom' ? G.GARCOM_CSS : G.KDS_CSS);
        root.replaceChildren(h('div', { id: 'app' }));
        current = { stop: (t === 'caixa' ? G.caixaRuntime : t === 'garcom' ? G.garcomRuntime : G.kdsRuntime)(document.getElementById('app'), kcfg) };
        if (admin) document.body.append(h('a', { class: 'backpill', href: '#/mesas' }, '← Painel'));
        return;
      }
      useCss(null);
      const nav = h('nav', { class: 'nav' }, [['mesas', 'Mesas e QR'], ['caixa', 'Caixa'], ['cozinha', 'Cozinha'], ['garcom', 'Garçom'], ['setores', 'Setores'], ['equipe', 'Equipe'], ['esgotados', 'Esgotados'], ['relatorios', 'Relatórios'], ['ia', 'Assistente IA'], ['editor', 'Editor de cardápio'], ['config', 'Configurações']]
        .filter(([k]) => telas().includes(k)).map(([k, l]) => h('a', { href: '#/' + k, class: k === t ? 'on' : '' }, l)));
      const body = h('div', { class: t === 'editor' ? 'edwrap' : 'main' });
      const topEl = h('div', { class: 'top' }, h('img', { class: 'sym', src: BRAND.symbol, alt: BRAND.name }), h('b', {}, info.nome), nav, h('span', { class: 'sp' }), admin && verEl(), h('span', { class: 'mut' }, sess.usuario.nome), h('button', { class: 'btn sec sm', id: 'sair', onclick: () => sair() }, 'Sair'));
      const aviso = admin && cobr && (cobr.situacao === 'aviso' || cobr.situacao === 'limitado') ? h('div', { class: 'cobr ' + cobr.situacao, role: 'alert' },
        cobr.situacao === 'aviso' ? '⚠ A mensalidade venceu há ' + cobr.dias + ' dias e ainda não consta como paga. Regularize para evitar a desativação de recursos (a partir do 15º dia). Fale com o suporte.'
          : '⛔ Mensalidade em atraso há ' + cobr.dias + ' dias: garçom, setores, relatórios e impressão automática estão desativados. Pedidos, cozinha e caixa continuam funcionando. Regularize para voltar ao normal; o acesso é suspenso no 30º dia. Fale com o suporte.') : null;
      root.replaceChildren(...[topEl, aviso, body, t !== 'editor' && footEl()].filter(Boolean)); // (o DOM transformaria false em texto)
      if (t === 'editor') topEl.addEventListener('click', e => guardaEditor(e), true); // guardaEditor é definido depois, por pEditor
      ({ mesas: pMesas, setores: pSetores, equipe: pEquipe, config: pConfig, esgotados: pEsgotados, relatorios: pRelatorios, ia: pIA, editor: pEditor }[t])(body, call, info, sess);
    }
    // o administrador precisa aceitar os termos (e a cada nova versão): a tela fica por cima até o aceite
    const termosGate = async () => {
      if (!admin) return;
      let st; try { st = await call('admin_termos_status'); } catch (e) { return; }
      if (!st || st.aceito !== false) return;
      const ck = h('input', { type: 'checkbox', id: 'termos-ck' });
      const ok = h('button', { class: 'btn', id: 'termos-ok', disabled: true, onclick: async () => { try { await call('admin_termos_aceitar', { p_versao: st.versao }); ov.remove(); } catch (e) { toast(e.message); } } }, 'Continuar');
      ck.addEventListener('change', () => { ok.disabled = !ck.checked; });
      const ov = h('div', { class: 'termos-ov', role: 'dialog', 'aria-modal': 'true' }, h('div', { class: 'tcard' },
        h('h1', {}, 'Termos de Uso e Privacidade'), h('p', {}, 'Para continuar usando o Menu Azul, leia e aceite os documentos abaixo. O aceite fica registrado com a data.'),
        h('p', {}, h('a', { href: '/termos', target: '_blank', rel: 'noopener' }, 'Termos de Uso'), ' · ', h('a', { href: '/privacidade', target: '_blank', rel: 'noopener' }, 'Política de Privacidade')),
        h('label', { class: 'tck' }, ck, ' Li e aceito os Termos de Uso e a Política de Privacidade (versão ' + st.versao + ').'),
        h('div', { class: 'row' }, ok, h('button', { class: 'btn sec', type: 'button', onclick: () => sair() }, 'Sair'))));
      document.body.append(ov);
    };
    (admin ? call('admin_cobranca').then(r => { cobr = r; }).catch(() => {}) : Promise.resolve()).then(() => { window.onhashchange = show; show(); termosGate(); });
  }

  /* ----- painel: mesas e QR ----- */
  async function pMesas(box, call, info) {
    const draw = async () => {
      let ms; try { ms = await call('admin_mesas'); } catch (e) { return toast(e.message); }
      const urlOf = m => location.origin + '/' + info.slug + '/' + m.codigo;
      const qtd = h('input', { type: 'number', min: 1, max: 100, value: 10, id: 'mesas-qtd', style: 'width:90px' });
      box.replaceChildren(h('div', { class: 'sec' }, h('h2', {}, 'Mesas e QR Codes'),
        h('p', { class: 'mut' }, 'Cada mesa tem um endereço próprio: ' + location.origin + '/' + info.slug + '/código'),
        h('div', { class: 'row' }, qtd, h('button', { class: 'btn', id: 'add-mesas', onclick: async () => { try { await call('admin_criar_mesas', { p_qtd: parseInt(qtd.value, 10) || 1 }); draw(); } catch (e) { toast(e.message); } } }, '+ Criar mesas'),
          h('button', { class: 'btn sec', id: 'print-qr', onclick: () => {
            const ativas = ms.filter(m => m.ativa); if (!ativas.length) return toast('Crie pelo menos uma mesa.');
            const html = MenuGen.buildQrSheet({ nome: info.nome, cor: info.cor }, ativas, urlOf, qrSvg);
            window.open(URL.createObjectURL(new Blob([html], { type: 'text/html' })), '_blank');
          } }, '🖨 Imprimir QR Codes')),
        ms.length ? ms.map(m => {
          const nm = h('input', { type: 'text', value: m.numero, 'aria-label': 'Nome da mesa', onchange: async () => { try { await call('admin_salvar_mesa', { p_id: m.id, p_numero: nm.value.trim(), p_ativa: m.ativa }); draw(); } catch (e) { toast(e.message); nm.value = m.numero; } } });
          const at = h('input', { type: 'checkbox', checked: m.ativa, onchange: async () => { try { await call('admin_salvar_mesa', { p_id: m.id, p_numero: m.numero, p_ativa: at.checked }); draw(); } catch (e) { toast(e.message); at.checked = !at.checked; } } });
          return h('div', { class: 'line', 'data-mesa': m.numero }, h('b', {}, 'Mesa'), nm, h('label', { class: 'row' }, at, 'ativa'), m.aberta && h('span', { class: 'tag ok' }, 'aberta'), h('span', { class: 'g mut' }, '/' + m.codigo),
            h('button', { class: 'btn sec sm', onclick: () => copy(urlOf(m)) }, 'Copiar link'),
            h('button', { class: 'btn sec sm', title: 'O QR impresso deixa de funcionar', onclick: async () => { if (confirm('Gerar um novo código para a mesa ' + m.numero + '? O QR impresso atual deixará de funcionar.')) { try { await call('admin_novo_codigo_mesa', { p_id: m.id }); draw(); } catch (e) { toast(e.message); } } } }, 'Novo código'),
            h('button', { class: 'btn dg sm', onclick: async () => { if (confirm('Apagar a mesa ' + m.numero + '?')) { try { await call('admin_apagar_mesa', { p_id: m.id }); draw(); } catch (e) { toast(e.message); } } } }, 'Apagar'));
        }) : h('p', { class: 'mut' }, 'Nenhuma mesa ainda.')));
    };
    draw();
  }

  /* ----- painel: equipe (reutilizado pelo /admin da plataforma) ----- */
  function equipeUI(listFn, saveFn, kds) { // kds (opcional): { setores(), setSetor(login, setorId) } — setor de cada usuário de KDS
    const box = h('div', { class: 'sec' });
    const draw = async () => {
      let us, sts = []; try { us = await listFn(); if (kds) sts = await kds.setores(); } catch (e) { return toast(e.message); }
      const login = h('input', { id: 'u-login', placeholder: 'login (minúsculas)', autocapitalize: 'none' }), nome = h('input', { id: 'u-nome', placeholder: 'Nome' }), senha = h('input', { id: 'u-senha', type: 'text', placeholder: 'Senha (6+)' });
      const setorNovo = h('select', { id: 'u-setor' }, [h('option', { value: '' }, 'Todos os setores')].concat(sts.map(x => h('option', { value: x.id }, x.nome))));
      const papel = h('select', { id: 'u-papel' }, [['caixa', 'Caixa'], ['cozinha', 'Cozinha / KDS'], ['garcom', 'Garçom'], ['admin', 'Administrador']].map(([v, l]) => h('option', { value: v }, l)));
      const save = async (u, patch, ok) => { try { await saveFn(Object.assign({ p_id: u.id, p_login: '', p_nome: u.nome, p_papel: u.papel, p_senha: '', p_ativo: u.ativo }, patch)); if (ok) toast(ok); draw(); } catch (e) { toast(e.message); draw(); } };
      box.replaceChildren(h('h2', {}, 'Equipe'),
        ...us.map(u => {
          const pp = h('select', { onchange: () => save(u, { p_papel: pp.value }) }, [['caixa', 'Caixa'], ['cozinha', 'Cozinha / KDS'], ['garcom', 'Garçom'], ['admin', 'Administrador']].map(([v, l]) => h('option', { value: v, selected: v === u.papel }, l)));
          const at = h('input', { type: 'checkbox', checked: u.ativo, onchange: () => save(u, { p_ativo: at.checked }) });
          const ss = kds && sts.length && u.papel === 'cozinha' ? h('select', { class: 'u-setor', title: 'Setor deste KDS', onchange: async () => { try { await kds.setSetor(u.login, ss.value || null); toast('Setor salvo'); } catch (e) { toast(e.message); } } }, [h('option', { value: '' }, 'Todos os setores')].concat(sts.map(x => h('option', { value: x.id, selected: x.id === u.setor_id }, x.nome)))) : null;
          return h('div', { class: 'line', 'data-login': u.login }, h('span', { class: 'g' }, h('b', {}, u.nome), ' ', h('span', { class: 'mut' }, '@' + u.login)), pp, ss, h('label', { class: 'row' }, at, 'ativo'),
            h('button', { class: 'btn sec sm', onclick: () => { const s = prompt('Nova senha para ' + u.nome + ' (6 a 72 caracteres):'); if (s) save(u, { p_senha: s }, 'Senha alterada'); } }, 'Nova senha'));
        }),
        h('h2', { style: 'margin-top:8px' }, 'Novo usuário'),
        h('div', { class: 'grid3' }, field('Login', login), field('Nome', nome), field('Papel', papel), field('Senha', senha), kds && sts.length ? field('Setor (só para Cozinha / KDS)', setorNovo) : null),
        h('div', {}, h('button', { class: 'btn', id: 'u-add', onclick: async () => {
          try {
            await saveFn({ p_id: null, p_login: login.value, p_nome: nome.value, p_papel: papel.value, p_senha: senha.value, p_ativo: true });
            if (kds && papel.value === 'cozinha' && setorNovo.value) await kds.setSetor(login.value, setorNovo.value);
            toast('Usuário criado'); draw();
          } catch (e) { toast(e.message); }
        } }, 'Criar usuário')));
    };
    draw(); return box;
  }
  function pEquipe(box, call) { box.replaceChildren(equipeUI(() => call('admin_usuarios'), a => call('admin_usuario_salvar', a), { setores: () => call('admin_setores').catch(() => []), setSetor: (login, setor) => call('admin_usuario_setor', { p_login: login, p_setor: setor }) })); }

  /* ----- painel: configurações ----- */
  async function pConfig(box, call, info) {
    let c; try { c = await call('admin_config_get'); } catch (e) { return toast(e.message); }
    const taxa = h('input', { id: 'cfg-taxa', value: String(c.taxa_servico).replace('.', ',') }), auto = h('input', { id: 'cfg-auto', type: 'checkbox', checked: c.abertura_automatica });
    const link = (l, p) => h('div', { class: 'line' }, h('span', { class: 'g' }, h('b', {}, l), ' ', h('span', { class: 'mut' }, location.origin + p)), h('button', { class: 'btn sec sm', onclick: () => copy(location.origin + p) }, 'Copiar'));
    box.replaceChildren(
      h('div', { class: 'sec' }, h('h2', {}, 'Configurações'),
        field('Taxa de serviço (%)', taxa),
        h('label', { class: 'row' }, auto, 'Abrir a mesa automaticamente quando o cliente escanear (sem esperar o caixa)'),
        h('div', {}, h('button', { class: 'btn', id: 'cfg-save', onclick: async () => {
          const t = parseFloat(taxa.value.replace(',', '.')); if (isNaN(t) || t < 0 || t > 30) return toast('Taxa entre 0 e 30.');
          try { await call('admin_config_set', { p_taxa: t, p_auto: auto.checked }); toast('Salvo'); } catch (e) { toast(e.message); }
        } }, 'Salvar'))),
      h('div', { class: 'sec' }, h('h2', {}, 'Endereços'), link('Entrada da equipe', '/' + info.slug), link('Cardápio público (sem pedido por mesa)', '/' + info.slug + '/menu'),
        h('p', { class: 'mut' }, 'Cardápio publicado em: ' + fmtDate(c.publicado_em) + '. Para alterar itens e preços, fale com o suporte.')));
  }

  /* ----- painel: setores de KDS (cozinha, bar...) e para onde vai cada item ----- */
  async function pSetores(box, call) {
    let sts, its, md;
    try { [sts, its, md] = await Promise.all([call('admin_setores'), call('admin_itens'), call('admin_cardapio_get')]); } catch (e) { return toast(e.message); }
    const again = () => pSetores(box, call), padrao = sts.find(x => x.padrao);
    const nome = h('input', { id: 'st-nome', placeholder: 'Nome do setor (ex.: Bar)' });
    const criar = async n => { try { await call('admin_setor_salvar', { p_id: null, p_nome: n }); } catch (e) { toast(e.message); throw e; } };
    const linhas = sts.map(x => {
      const nm = h('input', { value: x.nome, 'aria-label': 'Nome do setor' });
      return h('div', { class: 'line', 'data-setor': x.nome }, nm,
        x.padrao ? h('span', { class: 'tag' }, 'padrão') : h('button', { class: 'btn sec sm', type: 'button', onclick: async () => { try { await call('admin_setor_padrao', { p_id: x.id }); again(); } catch (e) { toast(e.message); } } }, 'Tornar padrão'),
        h('span', { class: 'mut g' }, x.itens + ' itens · ' + x.usuarios + ' usuários'),
        h('button', { class: 'btn sec sm', type: 'button', onclick: async () => { try { await call('admin_setor_salvar', { p_id: x.id, p_nome: nm.value }); toast('Salvo'); again(); } catch (e) { toast(e.message); } } }, 'Renomear'),
        h('button', { class: 'btn dg sm', type: 'button', onclick: async () => { if (!confirm('Excluir o setor "' + x.nome + '"? Os itens voltam para o setor padrão.')) return; try { await call('admin_setor_excluir', { p_id: x.id }); again(); } catch (e) { toast(e.message); } } }, 'Excluir'));
    });
    const cats = (md.cardapio && md.cardapio.categories) || [], catDe = {};
    cats.forEach(c => (c.items || []).forEach(i => { catDe[i.id] = c.name; }));
    const grupos = new Map(); cats.forEach(c => grupos.set(c.name, []));
    its.forEach(i => { const k = catDe[i.id] || 'Outros'; if (!grupos.has(k)) grupos.set(k, []); grupos.get(k).push(i); });
    const opcoes = sel => [h('option', { value: '' }, 'Padrão' + (padrao ? ' (' + padrao.nome + ')' : ''))].concat(sts.map(x => h('option', { value: x.id, selected: x.id === sel }, x.nome)));
    const atribuir = async lista => { try { await call('admin_setor_itens', { p_atribuicoes: lista }); toast('Salvo'); } catch (e) { toast(e.message); again(); } };
    const blocos = [...grupos].filter(([, l]) => l.length).map(([cat, l]) => {
      const bulk = h('select', { class: 'st-bulk', 'aria-label': 'Categoria inteira', onchange: async () => { if (bulk.value === '-') return; await atribuir(l.map(i => ({ id: i.id, setor: bulk.value || null }))); again(); } }, [h('option', { value: '-' }, 'Categoria inteira →')].concat(opcoes('-')));
      return h('div', { class: 'stcat' }, h('div', { class: 'row sb' }, h('b', {}, cat), bulk),
        l.map(i => { const sel = h('select', { class: 'st-item', 'data-item': i.id, onchange: () => atribuir([{ id: i.id, setor: sel.value || null }]) }, opcoes(i.setor_id)); return h('div', { class: 'line' }, h('span', { class: 'g' }, i.nome), sel); }));
    });
    box.replaceChildren(...[
      h('div', { class: 'sec' }, h('h2', {}, 'Setores de KDS'),
        h('p', { class: 'mut' }, 'Cada setor tem a sua tela de pedidos: a Cozinha vê só os pratos e o Bar só as bebidas, por exemplo. Um pedido com itens de setores diferentes é dividido automaticamente, e cada setor vê só a sua parte.'),
        sts.length ? linhas : h('p', { class: 'mut' }, 'Nenhum setor ainda: todos os pedidos vão para uma única tela de cozinha.'),
        h('div', { class: 'row' }, nome, h('button', { class: 'btn', id: 'st-add', type: 'button', onclick: async () => { try { await criar(nome.value); again(); } catch (e) { /* já avisou */ } } }, 'Criar setor'),
          sts.length ? null : h('button', { class: 'btn sec', id: 'st-rapido', type: 'button', onclick: async () => { try { await criar('Cozinha'); await criar('Bar'); again(); } catch (e) { /* já avisou */ } } }, 'Criar "Cozinha" e "Bar"')),
        h('p', { class: 'mut' }, 'Depois, crie os usuários de cada KDS na aba Equipe (papel "Cozinha / KDS") e escolha o setor dele.')),
      sts.length ? h('div', { class: 'sec' }, h('h2', {}, 'Para onde vai cada item'),
        its.length ? blocos : h('p', { class: 'mut' }, 'Publique o cardápio no editor para escolher o setor de cada item. Itens novos vão para o setor padrão.')) : null].filter(Boolean));
  }

  /* ----- painel: itens esgotados ----- */
  async function pEsgotados(box, call) {
    let its; try { its = await call('admin_itens'); } catch (e) { return toast(e.message); }
    box.replaceChildren(h('div', { class: 'sec' }, h('h2', {}, 'Itens esgotados'), h('p', { class: 'mut' }, 'Marque o que acabou: some do pedido na hora.'),
      its.length ? its.map(i => {
        const c = h('input', { type: 'checkbox', checked: i.esgotado, onchange: async () => { try { await call('admin_item_esgotado', { p_item: i.id, p_esgotado: c.checked }); } catch (e) { toast(e.message); c.checked = !c.checked; } } });
        return h('label', { class: 'line', 'data-item': i.id }, c, h('span', { class: 'g' }, i.nome), ' esgotado');
      }) : h('p', { class: 'mut' }, 'Cardápio ainda não publicado.')));
  }

  /* ----- painel: relatórios do dono (só administradores) ----- */
  async function pRelatorios(box, call) {
    const brl = n => Number(n || 0).toLocaleString('pt-BR', { style: 'currency', currency: 'BRL' });
    const num = n => Number(n || 0).toLocaleString('pt-BR');
    const iso = d => d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0');
    const dm = x => String(x).slice(8, 10) + '/' + String(x).slice(5, 7);
    const dia = n => { const d = new Date(); d.setDate(d.getDate() - n); return d; };
    const PRE = [['hoje', 'Hoje', () => [dia(0), dia(0)]], ['7', '7 dias', () => [dia(6), dia(0)]], ['30', '30 dias', () => [dia(29), dia(0)]], ['mes', 'Este mês', () => { const d = dia(0); return [new Date(d.getFullYear(), d.getMonth(), 1), d]; }]];
    const METODO = { dinheiro: 'Dinheiro', credito: 'Crédito', debito: 'Débito', pix: 'Pix', outro: 'Outro' };
    const out = h('div', { class: 'rel' }), de = h('input', { type: 'date' }), ate = h('input', { type: 'date' });
    const btns = PRE.map(([k, l, f]) => h('button', { class: 'btn sec sm', type: 'button', 'data-p': k, onclick: () => { const [a, b] = f(); de.value = iso(a); ate.value = iso(b); carregar(k); } }, l));
    const delta = (a, b, inv) => {
      if (b == null || Number(b) === 0) return h('small', { class: 'dl' }, a ? 'sem período anterior' : '');
      const p = (Number(a) - Number(b)) / Number(b) * 100, up = p >= 0;
      return h('small', { class: 'dl ' + ((up !== !!inv) ? 'up' : 'dn') }, (up ? '▲ ' : '▼ ') + Math.abs(p).toFixed(0) + '% vs período anterior');
    };
    const kpi = (t, v, d) => h('div', { class: 'kpi' }, h('span', { class: 'kt' }, t), h('b', {}, v), d);
    const barras = (rows, fmt) => { const mx = Math.max(1, ...rows.map(r => r.v)); return rows.map(r => h('div', { class: 'bar' }, h('span', { class: 'bl' }, r.l), h('span', { class: 'bt' }, h('i', { style: 'width:' + (r.v / mx * 100) + '%' })), h('span', { class: 'bv' }, fmt(r.v)))); };
    function desenhar(r) {
      const a = r.atual, b = r.anterior, vazio = !a.pedidos && !a.faturamento;
      const pico = r.por_hora.reduce((m, v, i) => v > r.por_hora[m] ? i : m, 0), h24 = r.por_hora.map((v, i) => ({ l: String(i).padStart(2, '0') + 'h', v }));
      const giro = r.mesas_ativas && r.dias ? a.contas / r.mesas_ativas / r.dias : 0;
      const met = Object.keys(a.por_metodo).concat(Object.keys(b.por_metodo).filter(k => !(k in a.por_metodo))).sort((x, y) => (a.por_metodo[y] || 0) - (a.por_metodo[x] || 0));
      out.replaceChildren(...[
        h('p', { class: 'mut' }, 'Período: ' + dm(r.de) + (r.dias > 1 ? ' a ' + dm(r.ate) : '') + ' · comparado com ' + dm(r.anterior_de) + (r.dias > 1 ? ' a ' + dm(r.anterior_ate) : '')),
        vazio && h('p', { class: 'mut' }, 'Ainda não há vendas neste período.'),
        h('div', { class: 'kpis' },
          kpi('Faturamento', brl(a.faturamento), delta(a.faturamento, b.faturamento)),
          kpi('Contas fechadas', num(a.contas), delta(a.contas, b.contas)),
          kpi('Ticket médio', a.ticket_medio == null ? '—' : brl(a.ticket_medio), delta(a.ticket_medio, b.ticket_medio)),
          kpi('Pedidos', num(a.pedidos), delta(a.pedidos, b.pedidos)),
          kpi('Permanência média', a.permanencia_min == null ? '—' : Math.round(a.permanencia_min) + ' min', delta(a.permanencia_min, b.permanencia_min, true)),
          kpi('Giro por mesa/dia', giro ? giro.toFixed(1).replace('.', ',') : '—', h('small', { class: 'dl' }, num(r.mesas_ativas) + ' mesas ativas')),
          kpi('Vendas por sugestão', brl(a.sug_receita), h('small', { class: 'dl' }, num(a.sug_itens) + ' itens vindos do carrinho')),
          kpi('Preparo médio', a.preparo_min == null ? '—' : Number(a.preparo_min).toFixed(0) + ' min', a.preparo_min == null ? h('small', { class: 'dl' }, 'passa a aparecer com os novos pedidos') : delta(a.preparo_min, b.preparo_min, true))),
        h('h3', {}, 'Horário de pico' + (a.pedidos ? ' · ' + String(pico).padStart(2, '0') + 'h' : '')), h('div', { class: 'hours' }, r.por_hora.map((v, i) => h('div', { class: 'hc', title: String(i).padStart(2, '0') + 'h: ' + v + ' pedidos' }, h('i', { style: 'height:' + (v / Math.max(1, ...r.por_hora) * 100) + '%' }), h('span', {}, i % 3 === 0 ? i : '')))),
        h('div', { class: 'cols' },
          h('div', {}, h('h3', {}, 'Mais vendidos'), r.mais_vendidos.length ? barras(r.mais_vendidos.map(x => ({ l: x.nome, v: x.qtd })), v => v + ' un.') : h('p', { class: 'mut' }, 'Sem vendas no período.')),
          h('div', {}, h('h3', {}, 'Menos vendidos'), r.menos_vendidos.length ? r.menos_vendidos.map(x => h('div', { class: 'bar' }, h('span', { class: 'bl' }, x.nome), h('span', { class: 'bv' }, x.qtd === 0 ? 'nenhuma venda' : x.qtd + ' un.'))) : h('p', { class: 'mut' }, 'Cardápio ainda não publicado.'))),
        h('h3', {}, 'Faturamento por forma de pagamento'), met.length ? met.map(k => h('div', { class: 'bar' }, h('span', { class: 'bl' }, METODO[k] || k), h('span', { class: 'bt' }, h('i', { style: 'width:' + ((a.por_metodo[k] || 0) / Math.max(1, a.faturamento) * 100) + '%' })), h('span', { class: 'bv' }, brl(a.por_metodo[k] || 0)), delta(a.por_metodo[k] || 0, b.por_metodo[k]))) : h('p', { class: 'mut' }, 'Sem pagamentos no período.'),
        h('h3', {}, 'Itens que mais esgotam'), r.esgotados.length ? barras(r.esgotados.map(x => ({ l: x.nome, v: x.vezes })), v => v + (v === 1 ? ' vez' : ' vezes')) : h('p', { class: 'mut' }, 'Nenhum item marcado como esgotado no período (o registro começa a valer a partir desta versão).'),
        h('h3', {}, 'Pratos mais vistos em 3D'), (r.uso_3d || []).length ? r.uso_3d.map(x => h('div', { class: 'bar' }, h('span', { class: 'bl' }, x.nome), h('span', { class: 'bv' }, x.aberturas + (x.aberturas === 1 ? ' abertura' : ' aberturas') + ' · ' + x.ar + ' AR'))) : h('p', { class: 'mut' }, 'Nenhuma abertura de prato em 3D no período. "AR" conta os toques em "Ver na sua mesa".')].flat(Infinity).filter(Boolean));
    }
    async function carregar(k) {
      btns.forEach(x => x.classList.toggle('on', x.dataset.p === k));
      out.replaceChildren(h('p', { class: 'mut' }, 'Carregando…'));
      try { desenhar(await call('admin_relatorio', { p_de: de.value || null, p_ate: ate.value || null })); } catch (e) { out.replaceChildren(h('p', { class: 'mut' }, e.status ? e.message : 'Sem conexão. Tente de novo.')); }
    }
    box.replaceChildren(h('div', { class: 'sec' }, h('h2', {}, 'Relatórios'),
      h('div', { class: 'row relbar' }, btns, h('span', { class: 'mut' }, 'ou'), de, h('span', { class: 'mut' }, 'até'), ate, h('button', { class: 'btn sm', type: 'button', id: 'rel-ok', onclick: () => { if (!de.value || !ate.value) return toast('Escolha as duas datas.'); carregar(''); } }, 'Ver')), out));
    btns[1].click();
  }

  /* ----- painel: assistente de IA (Gemini via Worker /api/ia, em streaming; a chave nunca chega ao navegador) ----- */
  function pIA(box, call, info, sess) {
    const SUG = ['Qual o melhor horário para fazer uma promoção?', 'Crie um combo com meus pratos mais vendidos', 'Quais pratos estão parados e o que fazer com eles?', 'Como aumentar o ticket médio?', 'Resuma como foram minhas vendas.'];
    const PENSA = ['Lendo suas vendas…', 'Conferindo os horários de pico…', 'Procurando combinações…', 'Pensando em promoções…', 'Calculando preços…'];
    const ONDA = '<svg viewBox="0 0 200 20" preserveAspectRatio="none" aria-hidden="true"><path d="M0 10Q25 0 50 10T100 10T150 10T200 10V20H0Z"/></svg>';
    let hist = [], busy = false, dias = 30, ultima = '', ctrl = null, parou = false;
    const log = h('div', { class: 'ia-log', 'aria-live': 'polite' });
    const cota = h('span', { class: 'mut', id: 'ia-cota' }, '');
    const ta = h('textarea', { id: 'ia-q', rows: 2, maxlength: 600, placeholder: 'Pergunte sobre suas vendas, combinações, promoções…' });
    const send = h('button', { class: 'btn', id: 'ia-send', type: 'button' }, 'Perguntar');
    const per = h('select', { id: 'ia-dias', title: 'Período dos dados' }, [[7, 'Últimos 7 dias'], [30, 'Últimos 30 dias'], [90, 'Últimos 90 dias']].map(([v, l]) => h('option', { value: v, selected: v === 30 }, l)));
    per.addEventListener('change', () => { dias = Number(per.value); });
    // ícone do MenuAzul com o mar se movendo (para quando a IA termina)
    const mar = mini => { const m = h('span', { class: 'mar on' + (mini ? ' mini' : ''), 'aria-hidden': 'true' }, h('img', { class: 'mar-s', src: BRAND.symbol, alt: '' }), h('span', { class: 'mar-w w1' }), h('span', { class: 'mar-w w2' })); m.querySelectorAll('.mar-w').forEach(x => { x.innerHTML = ONDA; }); return m; };
    // texto seguro: só **negrito** e listas com "-"; nada de HTML vindo da IA
    const inline = t => String(t).split(/(\*\*[^*]+\*\*)/).map(x => /^\*\*[^*]+\*\*$/.test(x) ? h('b', {}, x.slice(2, -2)) : x);
    const texto = t => { const out = []; let ul = null; String(t).split('\n').forEach(l => { const m = l.match(/^\s*[-*•]\s+(.*)/); if (m) { if (!ul) { ul = h('ul', {}); out.push(ul); } ul.append(h('li', {}, inline(m[1]))); } else { ul = null; if (l.trim()) out.push(h('p', {}, inline(l))); } }); return out; };
    const msg = (cls, kids) => { const m = h('div', { class: 'ia-m ' + cls }, kids); log.append(m); m.scrollIntoView({ block: 'nearest' }); return m; };
    const cotaTxt = (r, l) => { cota.textContent = r == null ? '' : 'Restam ' + r + ' de ' + l + ' perguntas esta semana'; if (!busy) send.disabled = r === 0; };
    const setBusy = b => { busy = b; box.setAttribute('aria-busy', b ? 'true' : 'false'); send.textContent = b ? 'Parar' : 'Perguntar'; send.classList.toggle('sec', b); send.disabled = false; };

    /* ----- ações propostas pela IA: só acontecem com o clique do dono, e dá para desfazer ----- */
    const histBox = h('details', { class: 'ia-hist' }, h('summary', {}, 'Ações aplicadas pela IA'), h('div', { class: 'ia-hist-l' }));
    function desfazerBtn(id, onOk) {
      const b = h('button', { class: 'btn sec sm', type: 'button' }, '↩ Desfazer');
      b.addEventListener('click', async () => { b.disabled = true; try { await call('admin_ia_desfazer', { p_acao: id }); onOk(); atualizaHist(); } catch (e) { b.disabled = false; toast(e.message); } });
      return b;
    }
    function atualizaHist() {
      call('admin_ia_acoes').then(l => {
        const alvo = histBox.querySelector('.ia-hist-l'); histBox.hidden = !l.length;
        alvo.replaceChildren(...l.map(a => h('div', { class: 'ia-hist-i' }, h('div', { class: 'g' }, h('b', {}, a.tipo === 'combo' ? '🍽️ Combo' : '🔥 Promoção'), h('p', {}, a.resumo), h('small', { class: 'mut' }, new Date(a.criado_em).toLocaleString('pt-BR', { day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit' }) + ' · ' + (a.desfeito ? 'desfeita' : a.encerrada ? 'encerrada' : 'ativa'))),
          !a.desfeito && !a.encerrada ? desfazerBtn(a.id, () => {}) : null)));
      }).catch(() => {});
    }
    function cartao(a) {
      const ok = h('button', { class: 'btn sm', type: 'button' }, a.botao || 'Aplicar'), no = h('button', { class: 'btn sec sm', type: 'button' }, 'Agora não'), st = h('div', { class: 'ia-erro-t' });
      const card = h('div', { class: 'ia-acao', 'data-tipo': a.tipo }, h('b', {}, (a.tipo === 'combo' ? '🍽️ ' : '🔥 ') + a.titulo), a.linhas.map(l => h('p', {}, l)), h('div', { class: 'row' }, ok, no), st);
      no.addEventListener('click', () => card.remove());
      ok.addEventListener('click', async () => {
        ok.disabled = no.disabled = true; st.textContent = 'Aplicando…';
        try {
          const r = await call('admin_ia_acao', { p_tipo: a.tipo, p_params: a.params });
          card.classList.add('feito');
          card.replaceChildren(h('b', {}, '✅ Aplicado'), h('p', {}, r.resumo), h('p', { class: 'mut' }, 'Já vale no cardápio dos clientes. Se o Editor de cardápio estiver aberto em outra aba, recarregue-o antes de publicar de novo.'),
            h('div', { class: 'row' }, desfazerBtn(r.id, () => card.replaceChildren(h('b', {}, '↩ Desfeito'), h('p', { class: 'mut' }, 'O cardápio voltou ao que era.')))));
          atualizaHist();
        } catch (e) { ok.disabled = no.disabled = false; st.textContent = e.message; }
      });
      return card;
    }

    /* ----- pergunta em streaming ----- */
    async function perguntar(q, refaz) {
      q = String(q || '').trim(); if (q.length < 2 || busy) return;
      ultima = q; ta.value = ''; sug.remove(); log.querySelectorAll('.ia-m.erro').forEach(x => x.remove());
      if (!refaz) msg('eu', q);
      setBusy(true);
      const fase = h('span', { class: 'pensa-t' }, PENSA[0]); let pi = 0;
      const rod = setInterval(() => { pi = (pi + 1) % PENSA.length; fase.classList.remove('in'); void fase.offsetWidth; fase.textContent = PENSA[pi]; fase.classList.add('in'); }, 2400);
      const bol = msg('ia pensa', [mar(false), fase]);
      let acc = '', txtEl = null, avatar = null, caret = null, raf = 0, fim = false, erro = null, cards = [];
      const desenha = () => { raf = 0; if (!txtEl) return; txtEl.replaceChildren(...texto(acc)); if (!fim) { caret = h('span', { class: 'caret' }); (txtEl.lastElementChild || txtEl).append(caret); } bol.scrollIntoView({ block: 'nearest' }); };
      const comecou = () => { if (txtEl) return; clearInterval(rod); bol.className = 'ia-m ia'; avatar = mar(true); txtEl = h('div', { class: 'ia-txt' }); bol.replaceChildren(avatar, txtEl); };
      ctrl = new AbortController(); let dog = 0; const arma = () => { clearTimeout(dog); dog = setTimeout(() => ctrl.abort(), 40000); }; arma();
      let exp = false; parou = false;
      try {
        const r = await fetch('/api/ia', { method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ token: sess.token, pergunta: q, dias, historico: hist }), signal: ctrl.signal });
        if (!(r.headers.get('content-type') || '').includes('event-stream')) {
          let j = {}; try { j = await r.json(); } catch (e) { /* sem corpo */ }
          if (r.status === 401) exp = true;
          erro = { erro: j.error || 'Não foi possível responder agora. Tente de novo.', detalhe: j.detalhe, restante: j.restante, limite: j.limite, semTentar: r.status === 429 || r.status === 403 };
        } else {
          const rd = r.body.getReader(), dec = new TextDecoder(); let buf = '';
          for (;;) {
            const { done, value } = await rd.read(); if (done) break; arma();
            buf += dec.decode(value, { stream: true });
            let k; while ((k = buf.indexOf('\n\n')) >= 0) {
              const bloco = buf.slice(0, k); buf = buf.slice(k + 2);
              const l = bloco.split('\n').find(x => x.startsWith('data:')); if (!l) continue;
              let e; try { e = JSON.parse(l.slice(5)); } catch (x) { continue; }
              if (e.ini) cotaTxt(e.restante, e.limite);
              else if (e.t) { comecou(); acc += e.t; if (!raf) raf = requestAnimationFrame(desenha); }
              else if (e.acao) cards.push(e.acao);
              else if (e.fim) { fim = true; cotaTxt(e.restante, e.limite); }
              else if (e.erro) erro = e;
            }
          }
          if (!fim && !erro) erro = { erro: 'A conexão caiu no meio da resposta.', parcial: !!acc };
        }
      } catch (e) {
        if (!fim && !erro) erro = { erro: ctrl.signal.aborted && parou ? 'Você interrompeu a resposta.' : ctrl.signal.aborted ? 'A IA demorou demais para responder.' : 'Sem conexão. Tente de novo.', parcial: !!acc };
      } finally { clearTimeout(dog); clearInterval(rod); if (raf) cancelAnimationFrame(raf); }
      fim = true;
      if (exp) { bol.remove(); setBusy(false); return call('admin_ia_status').catch(() => {}); } // sessão expirada: o painel volta para o login
      if (!acc && !erro) { if (cards.length) { comecou(); acc = 'Preparei esta sugestão para você:'; } else erro = { erro: 'A IA não trouxe resposta. Tente reformular a pergunta.' }; }
      if (avatar) avatar.classList.remove('on');
      if (txtEl) { txtEl.replaceChildren(...texto(acc)); }
      if (erro && !acc) bol.remove();
      if (acc && !erro) { hist.push({ role: 'user', text: q }, { role: 'model', text: acc }); hist = hist.slice(-6); cards.forEach(c => log.append(cartao(c))); }
      if (erro) {
        if (erro.restante != null) cotaTxt(erro.restante, erro.limite);
        const b = h('button', { class: 'btn sec sm', type: 'button' }, '↻ Tentar de novo'); b.addEventListener('click', () => perguntar(ultima, true));
        msg('erro', [erro.parcial || acc ? 'A resposta ficou incompleta. ' : '', erro.erro, erro.detalhe ? h('small', { class: 'mut', style: 'display:block;margin-top:6px;word-break:break-word' }, 'Detalhe técnico: ' + erro.detalhe) : null, erro.semTentar ? null : h('div', { class: 'row', style: 'margin-top:8px' }, b)]);
      }
      setBusy(false);
      call('admin_ia_status').then(st => cotaTxt(st.restante, st.limite)).catch(() => {}); ta.focus();
    }
    send.addEventListener('click', () => { if (busy) { parou = true; if (ctrl) ctrl.abort(); return; } perguntar(ta.value); });
    ta.addEventListener('keydown', e => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); if (!busy) perguntar(ta.value); } });
    const sug = h('div', { class: 'ia-sug' }, SUG.map(t => h('button', { type: 'button', class: 'btn sec sm', onclick: () => perguntar(t) }, t)));
    box.replaceChildren(h('div', { class: 'sec' }, h('h2', {}, 'Assistente IA'),
      h('p', { class: 'mut' }, 'Pergunte sobre suas vendas e peça ideias de combinações e promoções; a IA pode propor um combo ou uma promoção temporária e você aplica com um clique (e desfaz quando quiser). A IA lê apenas números do seu restaurante (vendas, horários, pratos), sem nomes, telefones ou endereços de clientes. Confira sempre com a sua margem de lucro.'),
      h('div', { class: 'row' }, per, cota), log, sug, h('div', { class: 'ia-in' }, ta, send), histBox));
    histBox.hidden = true; atualizaHist();
    call('admin_ia_status').then(st => { cotaTxt(st.restante, st.limite); if (st.limite === 0) { send.disabled = true; log.append(h('div', { class: 'ia-m erro' }, 'O assistente de IA não está ativo neste restaurante. Fale com o suporte.')); } }).catch(() => {});
  }

  /* ----- painel: editor de cardápio (editor.html existente, só administradores) ----- */
  async function pEditor(box, call, info, sess) {
    try { await call('admin_usuarios'); } catch (e) { // confirma no servidor que a sessão é de administrador
      if (/sessao_invalida|restaurante_bloqueado/.test(e.message)) return; // call() já levou ao login
      return box.replaceChildren(h('div', { class: 'main' }, h('div', { class: 'sec' }, h('p', { class: 'mut' }, 'Não foi possível verificar o acesso. Tente de novo.'))));
    }
    let html;
    try { const r = await fetch('/editor.html'); html = r.ok ? await r.text() : ''; } catch (e) { html = ''; }
    if (!box.isConnected) return; // o usuário já saiu desta aba durante o carregamento
    if (!/id="view-editor"/.test(html)) return box.replaceChildren(h('div', { class: 'main' }, h('div', { class: 'sec' }, h('p', { class: 'mut' }, 'Não foi possível carregar o editor. Tente de novo.'))));
    const host = { url: CFG.supabaseUrl, key: CFG.supabaseKey, token: sess.token, slug: info.slug, nome: info.nome, site: location.origin }; // o editor publica com a sessão do admin
    html = html.replace('<head>', () => '<head><script>window.MA_HOST=' + JSON.stringify(host).replace(/</g, '\\u003c') + '<\/script>');
    const ifr = h('iframe', { title: 'Editor de cardápio' });
    ifr.srcdoc = html; box.replaceChildren(ifr);
    const fit = () => { const t = document.querySelector('.top'); if (t) ifr.style.height = 'calc(100dvh - ' + t.offsetHeight + 'px)'; }; // a barra pode quebrar em 2 linhas
    fit(); window.addEventListener('resize', fit);
    const sujo = () => { try { return !!ifr.contentWindow.GC.hostDirty(); } catch (e) { return false; } };
    guardaEditor = e => { // alterações não publicadas: pergunta antes de sair
      const a = e.target.closest && e.target.closest('a,button'); if (!a || a.getAttribute('href') === '#/editor' || !sujo()) return;
      if (!confirm('Você tem alterações no cardápio que ainda NÃO foram publicadas.\n\nElas ficam salvas neste navegador, mas os clientes só verão depois de clicar em "Salvar e publicar".\n\nSair mesmo assim?')) { e.preventDefault(); e.stopPropagation(); }
    };
    window.onbeforeunload = () => sujo() ? 'Há alterações não publicadas.' : undefined;
    current = { stop() { window.onbeforeunload = null; guardaEditor = () => {}; window.removeEventListener('resize', fit); // grava o que estiver pendente no editor antes de removê-lo (no máximo 3 s de espera)
      const w = ifr.contentWindow, save = w && w.GC && w.GC.saveNow ? Promise.resolve(w.GC.saveNow()).catch(() => {}) : Promise.resolve();
      return Promise.race([save, new Promise(r => setTimeout(r, 3000))]);
    } };
  }

  /* ---------- /admin: dono da plataforma (Supabase Auth) ---------- */
  function plataforma() {
    useCss(null); document.title = 'Administração — ' + BRAND.name;
    const KEY = 'gc-plat';
    let P = lsGet(KEY);
    const authReq = async (grant, body) => {
      const r = await fetch(CFG.supabaseUrl.replace(/\/+$/, '') + '/auth/v1/token?grant_type=' + grant, { method: 'POST', headers: { 'Content-Type': 'application/json', apikey: CFG.supabaseKey }, body: JSON.stringify(body) });
      const j = await r.json().catch(() => ({}));
      if (!r.ok) throw new Error(j.error_description || j.msg || 'Falha no login');
      return { access: j.access_token, refresh: j.refresh_token, exp: Date.now() + (j.expires_in || 3600) * 1000 };
    };
    async function fresh() {
      if (!P) throw new Error('sem_sessao');
      if (P.exp - Date.now() < 60000) { try { P = await authReq('refresh_token', { refresh_token: P.refresh }); lsSet(KEY, P); } catch (e) { P = null; lsSet(KEY, null); throw new Error('sem_sessao'); } }
    }
    const papi = makeApi(CFG.supabaseUrl, CFG.supabaseKey, () => P && P.access);
    const call = async (n, a) => {
      try { await fresh(); return await papi(n, a || {}); } catch (e) {
        if (e.message === 'sem_sessao' || e.status === 401) { P = null; lsSet(KEY, null); loginP('Sessão expirada. Entre de novo.'); }
        throw e;
      }
    };
    function loginP(msg) {
      const em = h('input', { id: 'email', type: 'email', autocomplete: 'username', required: true }), pw = h('input', { id: 'senha', type: 'password', autocomplete: 'current-password', required: true });
      const err = h('div', { class: 'err' }, msg || ''), go = h('button', { class: 'btn', type: 'submit' }, 'Entrar');
      root.replaceChildren(authWrap(h('form', { class: 'card', onsubmit: async e => {
        e.preventDefault(); go.disabled = true; err.textContent = '';
        const falhas = (lsGet('gc-adm-falhas') || []).filter(t => Date.now() - t < 600000);
        if (falhas.length >= 5) { err.textContent = 'Muitas tentativas erradas. Tente de novo em ' + Math.max(1, Math.ceil((falhas[0] + 600000 - Date.now()) / 60000)) + ' minuto(s).'; go.disabled = false; return; }
        try { P = await authReq('password', { email: em.value.trim(), password: pw.value }); lsSet('gc-adm-falhas', null); lsSet(KEY, P); inicio(); } catch (x) {
          if (/Invalid login/i.test(x.message)) { falhas.push(Date.now()); lsSet('gc-adm-falhas', falhas); err.textContent = falhas.length >= 5 ? 'E-mail ou senha incorretos. Acesso bloqueado por 10 minutos.' : 'E-mail ou senha incorretos. Restam ' + (5 - falhas.length) + ' tentativa(s).'; } else err.textContent = x.message;
          go.disabled = false; }
      } }, brandEl(), h('p', {}, 'Administração da plataforma'), field('E-mail', em), field('Senha', pw), err, go)));
    }
    async function inicio() {
      try { await call('plataforma_eu'); } catch (e) {
        if (/sem_permissao/.test(e.message)) {
          let v = null; try { v = await call('vendedor_eu'); } catch (x) { /* não é vendedor */ }
          if (v) return vendedor(v.nome);
          P = null; lsSet(KEY, null); return loginP('Esta conta não tem acesso à plataforma.');
        }
        return toast(e.status ? e.message : 'Sem conexão');
      }
      painel();
    }
    let aba = 'restaurantes';
    const admTop = () => h('div', { class: 'top' }, topBrand(), h('b', { class: 'tag-adm' }, 'Administração'),
      h('nav', { class: 'nav' }, [['restaurantes', 'Restaurantes'], ['cobranca', 'Cobrança'], ['comissoes', 'Comissões'], ['vendedores', 'Vendedores']].map(([k, l]) => h('a', { href: '#', class: aba === k ? 'on' : '', 'data-aba': k, onclick: e => { e.preventDefault(); aba = k; painel(); } }, l))),
      h('span', { class: 'sp' }), verEl(), h('button', { class: 'btn sec sm', id: 'sair', onclick: () => { P = null; lsSet(KEY, null); loginP(''); } }, 'Sair'));
    function painel() { return aba === 'cobranca' ? pCobranca() : aba === 'comissoes' ? pComissoes() : aba === 'vendedores' ? pVendedores() : painelRestaurantes(); }
    async function painelRestaurantes() {
      let rs; try { rs = await call('plataforma_restaurantes'); } catch (e) { return toast(e.message); }
      const nome = h('input', { id: 'r-nome', placeholder: 'Pizzaria Boa' }), slug = h('input', { id: 'r-slug', placeholder: 'pizzaria-boa' }), al = h('input', { id: 'r-alogin', placeholder: 'dono' }), an = h('input', { id: 'r-anome', placeholder: 'Nome do responsável' }), as = h('input', { id: 'r-asenha', placeholder: 'Senha inicial (6+)' });
      let tocou = false; slug.addEventListener('input', () => { tocou = true; }); nome.addEventListener('input', () => { if (!tocou) slug.value = slugify(nome.value); });
      const linha = r => h('tr', { 'data-slug': r.slug },
        h('td', {}, h('b', {}, r.nome), h('br'), h('a', { href: '/' + r.slug, target: '_blank', rel: 'noopener' }, '/' + r.slug)),
        h('td', {}, r.ativo ? h('span', { class: 'tag ok' }, 'Ativo') : h('span', { class: 'tag off', title: r.motivo || '' }, 'Bloqueado')),
        h('td', {}, r.mesas + ' mesas · ' + r.usuarios + ' usuários'), h('td', {}, r.abertas + ' abertas'), h('td', {}, r.pedidos_30d + ' pedidos/30d'), h('td', {}, fmtDate(r.publicado_em)),
        h('td', {}, h('div', { class: 'row' },
          h('button', { class: 'btn sec sm', onclick: () => equipe(r) }, 'Equipe'),
          h('button', { class: 'btn sec sm', onclick: () => editar(r) }, 'Editar'),
          h('button', { class: r.ativo ? 'btn dg sm' : 'btn sm', 'data-acao': 'bloq', onclick: async () => {
            let motivo = '';
            if (r.ativo) { motivo = prompt('Bloquear ' + r.nome + '? Todos perdem o acesso na hora.\nMotivo (opcional):'); if (motivo === null) return; }
            try { await call('plataforma_salvar_restaurante', { p_id: r.id, p_nome: r.nome, p_slug: r.slug, p_ativo: !r.ativo, p_motivo: motivo }); toast(r.ativo ? 'Bloqueado' : 'Desbloqueado'); painel(); } catch (e) { toast(e.message); }
          } }, r.ativo ? 'Bloquear' : 'Desbloquear'))));
      root.replaceChildren(
        admTop(),
        h('div', { class: 'main' },
          h('div', { class: 'sec' }, h('h2', {}, 'Novo restaurante'),
            h('div', { class: 'grid3' }, field('Nome', nome), field('Endereço (slug)', slug), field('Login do responsável', al), field('Nome do responsável', an), field('Senha inicial', as)),
            h('p', { class: 'mut' }, 'Ficará em ' + location.origin + '/' + (slug.value || 'endereço')), 
            h('div', {}, h('button', { class: 'btn', id: 'r-criar', onclick: async () => {
              try { await call('plataforma_criar_restaurante', { p_slug: slug.value, p_nome: nome.value, p_admin_login: al.value, p_admin_nome: an.value, p_admin_senha: as.value }); toast('Restaurante criado'); painel(); } catch (e) { toast(e.message); }
            } }, 'Criar restaurante'))),
          h('div', { class: 'sec' }, h('h2', {}, 'Restaurantes (' + rs.length + ')'),
            rs.length ? h('div', { class: 'tscroll' }, h('table', {}, h('thead', {}, h('tr', {}, ['Restaurante', 'Status', 'Estrutura', 'Agora', 'Uso', 'Cardápio publicado', ''].map(x => h('th', {}, x)))), h('tbody', {}, rs.map(linha)))) : h('p', { class: 'mut' }, 'Nenhum restaurante ainda.'))));
      root.append(footEl());
    }
    /* ----- cobrança: resultados, mensalidade, pagamentos ----- */
    const brl = n => Number(n || 0).toLocaleString('pt-BR', { style: 'currency', currency: 'BRL' });
    const fmtD = x => x ? String(x).slice(8, 10) + '/' + String(x).slice(5, 7) + '/' + String(x).slice(0, 4) : '—';
    const hojeISO = () => { const d = new Date(); return d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0'); };
    const num = v => Number(String(v).replace(',', '.'));
    const SIT = { em_dia: ['Em dia', 'ok'], tolerancia: ['Vencida (tolerância)', 'warn'], aviso: ['Aviso ao cliente', 'warn'], limitado: ['Recursos limitados', 'off'], suspenso: ['Suspenso', 'off'], cancelado: ['Cancelado', 'off'], bloqueado: ['Bloqueado', 'off'], sem_cobranca: ['Sem cobrança', 'mut'] };
    async function pCobranca() {
      let d, cm; try { [d, cm] = await Promise.all([call('plataforma_cobranca'), call('plataforma_comissoes', { p_mes: null })]); } catch (e) { return toast(e.message); }
      const rs = d.restaurantes, ativos = rs.filter(r => !['cancelado', 'bloqueado', 'suspenso'].includes(r.situacao));
      const mrr = ativos.filter(r => r.situacao !== 'sem_cobranca').reduce((t, r) => t + Number(r.mensalidade), 0);
      const atraso = rs.filter(r => r.dias > 0 && !['cancelado', 'bloqueado'].includes(r.situacao)), recebido = cm.linhas.reduce((t, l) => t + Number(l.bruto), 0);
      const aImpl = rs.filter(r => !r.implantacao_paga_em && r.situacao !== 'cancelado').reduce((t, r) => t + Number(r.implantacao), 0);
      const kpi = (t, v, sub) => h('div', { class: 'kpi' }, h('span', { class: 'kt' }, t), h('b', {}, v), h('small', { class: 'dl' }, sub || ''));
      const linha = r => { const [lb, cl] = SIT[r.situacao] || [r.situacao, 'mut'];
        return h('tr', { 'data-slug': r.slug },
          h('td', {}, h('b', {}, r.nome), h('br'), h('span', { class: 'mut' }, '/' + r.slug)),
          h('td', {}, h('span', { class: 'tag ' + cl, 'data-sit': r.situacao }, lb), r.dias > 0 ? h('small', { class: 'mut' }, ' ' + r.dias + ' d') : null),
          h('td', {}, brl(r.mensalidade), r.implantacao_paga_em ? null : h('small', { class: 'mut' }, ' · impl. ' + brl(r.implantacao) + ' a receber')),
          h('td', {}, fmtD(r.vencimento)), h('td', {}, r.pedidos_30d + ' pedidos'), h('td', {}, brl(r.vendas_30d)), h('td', {}, fmtDate(r.ultima_atividade)), h('td', {}, r.vendedor || '—'),
          h('td', {}, h('div', { class: 'row' }, h('button', { class: 'btn sm', 'data-acao': 'pagar', onclick: () => pagamento(r) }, 'Pagamento'), h('button', { class: 'btn sec sm', 'data-acao': 'cobrar', onclick: () => cobrancaEditar(r) }, 'Editar')))); };
      root.replaceChildren(admTop(), h('div', { class: 'main' },
        h('div', { class: 'kpis' }, kpi('Receita mensal (MRR)', brl(mrr), ativos.filter(r => r.situacao !== 'sem_cobranca').length + ' restaurantes cobrados'), kpi('Recebido neste mês', brl(recebido), 'mensalidades'),
          kpi('Em atraso', String(atraso.length), atraso.length ? brl(atraso.reduce((t, r) => t + Number(r.mensalidade), 0)) + ' em aberto' : 'tudo em dia'), kpi('Implantações a receber', brl(aImpl))),
        h('div', { class: 'sec' }, h('h2', {}, 'Resultados por restaurante'),
          h('p', { class: 'mut' }, 'Regras de atraso (a partir do vencimento, sem pagamento registrado): até 7 dias tolerância · do 8º dia aviso no painel do restaurante · 15 dias recursos premium desativados · 30 dias acesso suspenso (os dados ficam guardados). Registrar o pagamento regulariza na hora.'),
          rs.length ? h('div', { style: 'overflow-x:auto' }, h('table', {}, h('thead', {}, h('tr', {}, ['Restaurante', 'Situação', 'Mensalidade', 'Vencimento', 'Pedidos 30 d', 'Vendas 30 d', 'Última atividade', 'Vendedor', ''].map(x => h('th', {}, x)))), h('tbody', {}, rs.map(linha)))) : h('p', { class: 'mut' }, 'Nenhum restaurante ainda.')), manutencao()), footEl());
    }
    function manutencao() {
      const meses = h('input', { id: 'lim-meses', type: 'number', min: '3', max: '120', value: '24', style: 'width:90px' });
      return h('div', { class: 'sec' }, h('h2', {}, 'Manutenção do banco'),
        h('p', { class: 'mut' }, 'Apaga contas encerradas antigas (com os pedidos e pagamentos de salão delas), registros de esgotados com mais de 6 meses, sessões vencidas e falhas de login. Os pagamentos de mensalidade (cobrança do Menu Azul) nunca são apagados. Se a extensão pg_cron estiver ativada no Supabase, isso roda sozinho toda semana.'),
        h('div', { class: 'row' }, h('span', {}, 'Guardar contas dos últimos'), meses, h('span', {}, 'meses'),
          h('button', { class: 'btn dg', id: 'limpar', onclick: async () => {
            if (!confirm('Apagar as contas encerradas com mais de ' + meses.value + ' meses? Isso não pode ser desfeito.')) return;
            try { const r = await call('plataforma_limpeza', { p_meses_contas: num(meses.value) }); toast('Limpeza feita: ' + r.contas + ' contas, ' + r.esgotados + ' registros de esgotado, ' + r.sessoes + ' sessões, ' + r.falhas_login + ' falhas de login'); } catch (e) { toast(e.message); }
          } }, '🧹 Limpar dados antigos')));
    }
    function cobrancaEditar(r) {
      const mens = h('input', { id: 'c-mens', type: 'number', step: '0.01', min: '0', value: r.mensalidade }), impl = h('input', { id: 'c-impl', type: 'number', step: '0.01', min: '0', value: r.implantacao }),
        venc = h('input', { id: 'c-venc', type: 'date', value: r.vencimento || '' }), vend = h('input', { id: 'c-vend', placeholder: 'Nome do vendedor', value: r.vendedor || '' }),
        com = h('input', { id: 'c-com', type: 'number', step: '0.01', min: '0', max: '100', value: r.comissao_pct }), canc = h('input', { id: 'c-canc', type: 'date', value: r.cancelado_em || '' });
      modal('Cobrança — ' + r.nome, close => h('div', { class: 'main', style: 'margin:0;padding:0' },
        h('div', { class: 'grid3' }, field('Mensalidade (R$)', mens), field('Implantação (R$)', impl), field('Próximo vencimento', venc), field('Vendedor', vend), field('Comissão do vendedor (%)', com), field('Cancelado em', canc)),
        h('p', { class: 'mut' }, 'Vencimento vazio = sem cobrança configurada (o restaurante nunca é limitado). A comissão de cada pagamento fica gravada com o % da data em que foi recebido.'),
        h('div', {}, h('button', { class: 'btn', id: 'c-save', onclick: async () => {
          try { await call('plataforma_cobranca_salvar', { p_rest: r.id, p_mensalidade: num(mens.value), p_implantacao: num(impl.value), p_vencimento: venc.value || null, p_vendedor: vend.value, p_comissao: num(com.value), p_cancelado: canc.value || null }); close(); toast('Salvo'); painel(); } catch (e) { toast(e.message); }
        } }, 'Salvar'))));
    }
    async function pagamento(r) {
      let hist = []; try { hist = await call('plataforma_pagamentos', { p_rest: r.id }); } catch (e) { return toast(e.message); }
      const tipo = h('select', { id: 'p-tipo' }, [h('option', { value: 'mensalidade' }, 'Mensalidade'), h('option', { value: 'implantacao' }, 'Implantação')]);
      const valor = h('input', { id: 'p-valor', type: 'number', step: '0.01', min: '0', value: r.mensalidade }), tarifa = h('input', { id: 'p-tarifa', type: 'number', step: '0.01', min: '0', value: '0' }),
        data = h('input', { id: 'p-data', type: 'date', value: hojeISO() }), obs = h('input', { id: 'p-obs', placeholder: 'Observação (opcional)' });
      tipo.addEventListener('change', () => { valor.value = tipo.value === 'mensalidade' ? r.mensalidade : r.implantacao; });
      modal('Pagamento — ' + r.nome, close => h('div', { class: 'main', style: 'margin:0;padding:0' },
        h('div', { class: 'grid3' }, field('Tipo', tipo), field('Valor recebido (R$)', valor), field('Tarifa do meio de pagamento (R$)', tarifa), field('Data do recebimento', data), field('Observação', obs)),
        h('p', { class: 'mut' }, 'Cada mensalidade registrada adianta o vencimento em 1 mês e regulariza o restaurante na hora. A comissão do vendedor é calculada sobre valor − tarifa.'),
        h('div', {}, h('button', { class: 'btn', id: 'p-ok', onclick: async () => {
          try { const x = await call('plataforma_pagamento_registrar', { p_rest: r.id, p_tipo: tipo.value, p_valor: num(valor.value), p_tarifa: num(tarifa.value), p_recebido_em: data.value || null, p_obs: obs.value }); close(); toast('Registrado' + (tipo.value === 'mensalidade' ? ' · novo vencimento ' + fmtD(x.vencimento) : '')); painel(); } catch (e) { toast(e.message); }
        } }, 'Registrar pagamento')),
        h('h3', {}, 'Últimos pagamentos'),
        hist.length ? hist.map(g => h('div', { class: 'line', 'data-pag': g.id }, h('span', { class: 'g' }, (g.tipo === 'mensalidade' ? 'Mensalidade' : 'Implantação') + ' · ' + fmtD(g.recebido_em) + (g.obs ? ' · ' + g.obs : '')),
          h('b', {}, brl(g.valor) + (Number(g.tarifa) ? ' (tarifa ' + brl(g.tarifa) + ')' : '')), g.estornado ? h('span', { class: 'tag off' }, 'estornado') : h('button', { class: 'btn dg sm', 'data-acao': 'estornar', onclick: async () => {
            if (!confirm('Estornar este pagamento? O vencimento volta 1 mês (mensalidade).')) return;
            try { await call('plataforma_pagamento_estornar', { p_id: g.id }); close(); toast('Estornado'); painel(); } catch (e) { toast(e.message); } } }, 'Estornar'))) : h('p', { class: 'mut' }, 'Nenhum pagamento registrado.')));
    }

    /* ----- comissões do mês ----- */
    let mesCom = hojeISO().slice(0, 7);
    async function pComissoes() {
      let d; try { d = await call('plataforma_comissoes', { p_mes: mesCom + '-01' }); } catch (e) { return toast(e.message); }
      const mes = h('input', { id: 'm-mes', type: 'month', value: mesCom }), L = d.linhas;
      const grupos = new Map(); L.forEach(l => { const k = l.vendedor || '(sem vendedor)'; if (!grupos.has(k)) grupos.set(k, []); grupos.get(k).push(l); });
      const soma = (a, k) => a.reduce((t, l) => t + Number(l[k]), 0), bruto = soma(L, 'bruto'), tarifas = soma(L, 'tarifas'), base = soma(L, 'base'), comissao = soma(L, 'comissao');
      const csv = () => ['Vendedor;Restaurante;Pagamentos;Recebido;Tarifas;Base;Comissão'].concat(L.map(l => [l.vendedor || '', l.nome, l.pagamentos, l.bruto, l.tarifas, l.base, l.comissao].join(';'))).join('\n');
      const baixar = () => { const a = h('a', { href: URL.createObjectURL(new Blob(['\ufeff' + csv()], { type: 'text/csv;charset=utf-8' })), download: 'comissoes-' + mesCom + '.csv' }); document.body.append(a); a.click(); a.remove(); };
      const kpi = (t, v, sub) => h('div', { class: 'kpi' }, h('span', { class: 'kt' }, t), h('b', {}, v), h('small', { class: 'dl' }, sub || ''));
      root.replaceChildren(admTop(), h('div', { class: 'main' },
        h('div', { class: 'sec' }, h('h2', {}, 'Comissões do mês'),
          h('div', { class: 'row' }, mes, h('button', { class: 'btn sm', id: 'm-ver', onclick: () => { if (!mes.value) return; mesCom = mes.value; pComissoes(); } }, 'Ver'), h('button', { class: 'btn sec sm', id: 'm-csv', disabled: !L.length, onclick: baixar }, 'Baixar CSV')),
          h('div', { class: 'kpis' }, kpi('Recebido no mês', brl(bruto), L.reduce((t, l) => t + Number(l.pagamentos), 0) + ' mensalidades'), kpi('Base (sem tarifas)', brl(base), 'tarifas ' + brl(tarifas)), kpi('Comissão a repassar', brl(comissao), 'pagar na última semana do mês'), kpi('Sua parte', brl(base - comissao), '+ implantações ' + brl(d.implantacoes))),
          L.length ? [...grupos].map(([v, ls]) => h('div', { class: 'stcat', 'data-vendedor': v }, h('div', { class: 'row sb' }, h('b', {}, v), h('b', {}, 'Comissão: ' + brl(soma(ls, 'comissao')))),
            h('div', { style: 'overflow-x:auto' }, h('table', {}, h('thead', {}, h('tr', {}, ['Restaurante', 'Pagamentos', 'Recebido', 'Tarifas', 'Base', 'Comissão'].map(x => h('th', {}, x)))),
              h('tbody', {}, ls.map(l => h('tr', {}, h('td', {}, l.nome), h('td', {}, String(l.pagamentos)), h('td', {}, brl(l.bruto)), h('td', {}, brl(l.tarifas)), h('td', {}, brl(l.base)), h('td', {}, h('b', {}, brl(l.comissao)))))))))) : h('p', { class: 'mut' }, 'Nenhuma mensalidade recebida neste mês.'),
          h('p', { class: 'mut' }, 'A comissão é calculada por pagamento: (valor − tarifa) × % do vendedor na data do recebimento. Estornos saem do cálculo.'))), footEl());
    }

    /* ----- vendedores (acesso só de leitura) ----- */
    async function pVendedores() {
      let vs; try { vs = await call('plataforma_vendedores'); } catch (e) { return toast(e.message); }
      const em = h('input', { id: 'v-email', type: 'email', placeholder: 'vendedor@email.com' }), nm = h('input', { id: 'v-nome', placeholder: 'Nome igual ao campo Vendedor dos restaurantes' });
      root.replaceChildren(admTop(), h('div', { class: 'main' }, h('div', { class: 'sec' }, h('h2', {}, 'Vendedores (acesso só de leitura)'),
        h('p', { class: 'mut' }, 'O vendedor entra em /admin com e-mail e senha e vê apenas os restaurantes dele (situação, pedidos, vendas) e as comissões do mês. Não altera nada. Para liberar: 1) crie o usuário no Supabase em Authentication → Users (e-mail e senha); 2) informe aqui o e-mail e o nome do vendedor, exatamente como está no campo "Vendedor" dos restaurantes.'),
        vs.length ? vs.map(v => h('div', { class: 'line', 'data-vendedor-user': v.email }, h('span', { class: 'g' }, h('b', {}, v.nome), ' ', h('span', { class: 'mut' }, v.email + ' · ' + v.restaurantes + ' restaurantes')),
          h('button', { class: 'btn dg sm', 'data-acao': 'rm-vend', onclick: async () => { if (!confirm('Remover o acesso de ' + v.nome + '?')) return; try { await call('plataforma_vendedor_excluir', { p_user: v.user_id }); painel(); } catch (e) { toast(e.message); } } }, 'Remover acesso'))) : h('p', { class: 'mut' }, 'Nenhum vendedor com acesso ainda.'),
        h('div', { class: 'grid3' }, field('E-mail do usuário', em), field('Nome do vendedor', nm)),
        h('div', {}, h('button', { class: 'btn', id: 'v-add', onclick: async () => { try { await call('plataforma_vendedor_salvar', { p_email: em.value, p_nome: nm.value }); toast('Acesso liberado'); painel(); } catch (e) { toast(e.message); } } }, 'Liberar acesso')))), footEl());
    }
    /* ----- painel do vendedor (leitura) ----- */
    let vaba = 'rest', vmes = hojeISO().slice(0, 7);
    function vendedor(nome) {
      const top = () => h('div', { class: 'top' }, topBrand(), h('b', { class: 'tag-adm' }, 'Vendedor · ' + nome),
        h('nav', { class: 'nav' }, [['rest', 'Meus restaurantes'], ['com', 'Minhas comissões']].map(([k, l]) => h('a', { href: '#', class: vaba === k ? 'on' : '', 'data-vaba': k, onclick: e => { e.preventDefault(); vaba = k; vendedor(nome); } }, l))),
        h('span', { class: 'sp' }), verEl(), h('button', { class: 'btn sec sm', id: 'sair', onclick: () => { P = null; lsSet(KEY, null); loginP(''); } }, 'Sair'));
      return vaba === 'com' ? vComissoes(top, nome) : vRestaurantes(top);
    }
    async function vRestaurantes(top) {
      let d; try { d = await call('vendedor_cobranca'); } catch (e) { return toast(e.message); }
      const rs = d.restaurantes, atraso = rs.filter(r => r.dias > 0 && !['cancelado', 'bloqueado'].includes(r.situacao));
      const kpi = (t, v, sub) => h('div', { class: 'kpi' }, h('span', { class: 'kt' }, t), h('b', {}, v), h('small', { class: 'dl' }, sub || ''));
      root.replaceChildren(top(), h('div', { class: 'main' },
        h('div', { class: 'kpis' }, kpi('Restaurantes', String(rs.length)), kpi('Em atraso', String(atraso.length), atraso.length ? 'vale um contato' : 'tudo em dia'), kpi('Pedidos (30 d)', String(rs.reduce((t, r) => t + Number(r.pedidos_30d), 0)))),
        h('div', { class: 'sec' }, h('h2', {}, 'Como estão os seus restaurantes'),
          rs.length ? h('div', { style: 'overflow-x:auto' }, h('table', {}, h('thead', {}, h('tr', {}, ['Restaurante', 'Situação', 'Mensalidade', 'Vencimento', 'Pedidos 30 d', 'Vendas 30 d', 'Última atividade'].map(x => h('th', {}, x)))),
            h('tbody', {}, rs.map(r => { const [lb, cl] = SIT[r.situacao] || [r.situacao, 'mut'];
              return h('tr', { 'data-slug': r.slug }, h('td', {}, h('b', {}, r.nome)), h('td', {}, h('span', { class: 'tag ' + cl }, lb), r.dias > 0 ? h('small', { class: 'mut' }, ' ' + r.dias + ' d') : null), h('td', {}, brl(r.mensalidade)), h('td', {}, fmtD(r.vencimento)), h('td', {}, String(r.pedidos_30d)), h('td', {}, brl(r.vendas_30d)), h('td', {}, fmtDate(r.ultima_atividade))); })))) : h('p', { class: 'mut' }, 'Nenhum restaurante vinculado ao seu nome ainda.'),
          h('p', { class: 'mut' }, 'Acesso só de leitura.'))), footEl());
    }
    async function vComissoes(top, nome) {
      let d; try { d = await call('vendedor_comissoes', { p_mes: vmes + '-01' }); } catch (e) { return toast(e.message); }
      const mes = h('input', { id: 'm-mes', type: 'month', value: vmes }), L = d.linhas, soma = k => L.reduce((t, l) => t + Number(l[k]), 0);
      const kpi = (t, v, sub) => h('div', { class: 'kpi' }, h('span', { class: 'kt' }, t), h('b', {}, v), h('small', { class: 'dl' }, sub || ''));
      root.replaceChildren(top(), h('div', { class: 'main' }, h('div', { class: 'sec' }, h('h2', {}, 'Minhas comissões'),
        h('div', { class: 'row' }, mes, h('button', { class: 'btn sm', id: 'm-ver', onclick: () => { if (!mes.value) return; vmes = mes.value; vendedor(nome); } }, 'Ver')),
        h('div', { class: 'kpis' }, kpi('Recebido dos clientes', brl(soma('bruto')), L.reduce((t, l) => t + Number(l.pagamentos), 0) + ' mensalidades'), kpi('Minha comissão', brl(soma('comissao')), 'paga na última semana do mês')),
        L.length ? h('div', { style: 'overflow-x:auto' }, h('table', {}, h('thead', {}, h('tr', {}, ['Restaurante', 'Pagamentos', 'Recebido', 'Base', 'Comissão'].map(x => h('th', {}, x)))),
          h('tbody', {}, L.map(l => h('tr', {}, h('td', {}, l.nome), h('td', {}, String(l.pagamentos)), h('td', {}, brl(l.bruto)), h('td', {}, brl(l.base)), h('td', {}, h('b', {}, brl(l.comissao)))))))) : h('p', { class: 'mut' }, 'Nenhuma mensalidade recebida neste mês.'),
        h('p', { class: 'mut' }, 'Comissão = (valor recebido − tarifa) × seu percentual. Estornos saem do cálculo.'))), footEl());
    }

    function editar(r) {
      const nome = h('input', { id: 'e-nome', value: r.nome }), slug = h('input', { id: 'e-slug', value: r.slug });
      modal('Editar ' + r.nome, close => h('div', { class: 'main', style: 'margin:0;padding:0' },
        field('Nome', nome), field('Endereço (slug)', slug), h('p', { class: 'mut' }, '⚠ Mudar o endereço invalida os QR Codes já impressos.'),
        h('div', {}, h('button', { class: 'btn', id: 'e-save', onclick: async () => {
          try { await call('plataforma_salvar_restaurante', { p_id: r.id, p_nome: nome.value, p_slug: slug.value, p_ativo: r.ativo, p_motivo: r.motivo || '' }); close(); toast('Salvo'); painel(); } catch (e) { toast(e.message); }
        } }, 'Salvar'))));
    }
    function equipe(r) {
      modal('Equipe — ' + r.nome, () => equipeUI(() => call('plataforma_usuarios', { p_rest: r.id }), a => call('plataforma_usuario_salvar', Object.assign({ p_rest: r.id }, a))));
    }
    if (P) inicio(); else loginP('');
  }

  route();
})();
